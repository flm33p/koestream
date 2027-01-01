use std::sync::{Arc, Mutex};
use std::time::Duration;

use koestream_crypto::*;
use rustls::pki_types::ServerName;
use rustls::{ClientConnection, NamedGroup, ProtocolVersion, ServerConnection};

fn drive_tls_handshake(
    client: &mut ClientConnection,
    server: &mut ServerConnection,
) -> Result<(), rustls::Error> {
    let mut buf = Vec::new();
    for _ in 0..32 {
        let mut progressed = false;

        if client.wants_write() {
            buf.clear();
            let _ = client.write_tls(&mut buf);
            if !buf.is_empty() {
                server.read_tls(&mut &buf[..]).expect("server read_tls");
                server.process_new_packets()?;
                progressed = true;
            }
        }

        if server.wants_write() {
            buf.clear();
            let _ = server.write_tls(&mut buf);
            if !buf.is_empty() {
                client.read_tls(&mut &buf[..]).expect("client read_tls");
                client.process_new_packets()?;
                progressed = true;
            }
        }

        if !client.is_handshaking() && !server.is_handshaking() {
            return Ok(());
        }
        if !progressed {
            break;
        }
    }
    Ok(())
}

#[test]
fn hybrid_pqc_rejects_tampered_ek_ct_and_low_order_key() {
    let bob = NodeIdentity::generate();
    let bob_pub = bob.public_keys();
    let ctx = b"koestream-test";

    // Tampered ML-KEM-768 encapsulation key fails commitment check.
    let mut tampered_ek = bob_pub.mlkem768_ek.clone();
    tampered_ek[0] ^= 0xFF;
    let err = initiate_hybrid_handshake(
        &bob_pub.x25519_pub,
        &tampered_ek,
        Some(&bob_pub.mlkem768_pub_hash),
        ctx,
    )
    .unwrap_err();
    assert!(matches!(err, CryptoError::CommitmentMismatch));

    // Low-order all-zero X25519 public key is rejected.
    let err = initiate_hybrid_handshake(
        &[0u8; 32],
        &bob_pub.mlkem768_ek,
        Some(&bob_pub.mlkem768_pub_hash),
        ctx,
    )
    .unwrap_err();
    assert!(matches!(err, CryptoError::LowOrderPublicKey));

    // Tampered ciphertext triggers FIPS 203 implicit rejection -> keys differ.
    let (mut init, alice_keys) = initiate_hybrid_handshake(
        &bob_pub.x25519_pub,
        &bob_pub.mlkem768_ek,
        Some(&bob_pub.mlkem768_pub_hash),
        ctx,
    )
    .unwrap();
    init.mlkem768_ciphertext[10] ^= 0x55;
    let bob_keys = bob.complete_hybrid_handshake(&init, ctx).unwrap();
    assert_ne!(alice_keys.master_key, bob_keys.master_key);
    assert_ne!(alice_keys.media_key, bob_keys.media_key);
}

#[test]
fn media_cipher_round_trip_and_tamper_rejection() {
    let key = [0xABu8; 32];
    let mut tx = MediaCipher::new(key);
    let mut rx = MediaCipher::new(key);

    let payload = b"fake-h264-annex-b-keyframe-payload";
    let packet = tx
        .encrypt_media_frame(FrameType::VideoKeyframe, 0x01, payload)
        .unwrap();
    assert_eq!(packet.len(), NONCE_LEN + payload.len() + TAG_LEN);

    let (header, decoded) = rx.decrypt_media_frame(&packet, true).unwrap();
    assert_eq!(header.frame_type, FrameType::VideoKeyframe);
    assert_eq!(header.flags, 0x01);
    assert_eq!(header.key_epoch, 0);
    assert_eq!(header.sequence, 0);
    assert_eq!(decoded, payload);

    // Replay blocked.
    assert!(matches!(
        rx.decrypt_media_frame(&packet, true),
        Err(CryptoError::ReplayDetected)
    ));

    // Tampered nonce, ciphertext, and tag are rejected.
    let mut bad_nonce = packet.clone();
    bad_nonce[1] ^= 0x02;
    assert!(matches!(
        rx.decrypt_media_frame_stateless(&bad_nonce),
        Err(CryptoError::AeadDecryptFailed)
    ));

    let mut bad_ct = packet.clone();
    bad_ct[NONCE_LEN] ^= 0x01;
    assert!(matches!(
        rx.decrypt_media_frame_stateless(&bad_ct),
        Err(CryptoError::AeadDecryptFailed)
    ));

    let mut bad_tag = packet.clone();
    *bad_tag.last_mut().unwrap() ^= 0xFF;
    assert!(matches!(
        rx.decrypt_media_frame_stateless(&bad_tag),
        Err(CryptoError::AeadDecryptFailed)
    ));

    // Truncated packet rejected.
    assert!(matches!(
        rx.decrypt_media_frame_stateless(&packet[..10]),
        Err(CryptoError::InvalidPacket(_))
    ));
}

#[test]
fn generic_and_clipboard_encryption_round_trip() {
    let key = [0xCDu8; 32];
    let text = "KoeStream clipboard PQC test 🚀";
    let cipher_hex = encrypt_clipboard_text(&key, text).unwrap();
    let decoded = decrypt_clipboard_text(&key, &cipher_hex).unwrap();
    assert_eq!(decoded, text);

    let raw = b"chunk-data-64k";
    let encrypted = encrypt_generic_payload(&key, raw).unwrap();
    assert_eq!(decrypt_generic_payload(&key, &encrypted).unwrap(), raw);
    assert!(decrypt_generic_payload(&[0xEEu8; 32], &encrypted).is_err());
}

#[test]
fn challenge_authenticator_blocks_replays_and_evicts_fifo() {
    let key = [0x77u8; 32];
    let mut auth = ChallengeAuthenticator::new(MAX_TRACKED_NONCES);

    let first_nonce = generate_challenge_nonce();
    let first_sig = sign_challenge(&key, &first_nonce, "desktop-1", "connect");

    // Wrong signature rejected.
    let mut bad_sig = first_sig;
    bad_sig[0] ^= 0xFF;
    assert!(matches!(
        auth.verify_response(&key, &first_nonce, "desktop-1", "connect", &bad_sig, true),
        Err(CryptoError::AuthenticationFailed)
    ));

    // Valid signature accepted once, then replay rejected.
    assert!(auth
        .verify_response(&key, &first_nonce, "desktop-1", "connect", &first_sig, true)
        .is_ok());
    assert!(matches!(
        auth.verify_response(&key, &first_nonce, "desktop-1", "connect", &first_sig, true),
        Err(CryptoError::ReplayDetected)
    ));

    // Fill cache beyond MAX_TRACKED_NONCES to evict `first_nonce`.
    for i in 0..MAX_TRACKED_NONCES {
        let mut nonce = [0u8; 32];
        nonce[..8].copy_from_slice(&(i as u64).to_be_bytes());
        let sig = sign_challenge(&key, &nonce, "desktop-1", "connect");
        auth.verify_response(&key, &nonce, "desktop-1", "connect", &sig, true)
            .unwrap();
    }
    assert_eq!(auth.tracked_count(), MAX_TRACKED_NONCES);
    // Evicted nonce is no longer in cache.
    assert!(auth
        .verify_response(&key, &first_nonce, "desktop-1", "connect", &first_sig, true)
        .is_ok());
}

#[test]
fn qr_pairing_payload_is_compact_and_validates() {
    let mut service = CryptoService::new("pc-123");
    let payload =
        service.create_qr_pairing_payload("Workstation", vec!["192.168.1.42".into()], 8767);
    let uri = payload.to_qr_uri().unwrap();
    assert!(uri.starts_with("https://koestream.flm33p.com/pair#data="));
    assert!(
        uri.len() < 430,
        "QR URI should stay compact for camera scanning, got {} bytes",
        uri.len()
    );

    let parsed = QrPairingPayload::parse_qr_uri(&uri).unwrap();
    assert_eq!(parsed, payload);

    assert!(QrPairingPayload::parse_qr_uri("https://example.com").is_err());
    assert!(QrPairingPayload::parse_qr_uri("koestream://pair?data=!!!invalid!!!").is_err());
}

#[test]
fn rustls_tls13_negotiates_x25519mlkem768_and_enforces_pin() {
    let cert = generate_self_signed_peer_cert("android-peer-1", &["192.168.1.50".into()])
        .expect("cert generation");
    let server_cfg = build_pqc_server_config(cert.cert_der.clone(), cert.key_der.to_vec())
        .expect("server config");
    let client_cfg = build_pqc_client_config(Some(cert.cert_sha256)).expect("client config");

    let server_name = ServerName::try_from("localhost").unwrap();
    let mut client = ClientConnection::new(client_cfg, server_name).unwrap();
    let mut server = ServerConnection::new(server_cfg.clone()).unwrap();

    drive_tls_handshake(&mut client, &mut server).expect("PQC TLS 1.3 handshake must succeed");

    assert_eq!(client.protocol_version(), Some(ProtocolVersion::TLSv1_3));
    assert_eq!(server.protocol_version(), Some(ProtocolVersion::TLSv1_3));
    assert_eq!(
        client.negotiated_key_exchange_group().unwrap().name(),
        NamedGroup::X25519MLKEM768
    );

    // Exchange application data over the TLS 1.3 PQC channel.
    use std::io::{Read, Write};
    client.writer().write_all(b"ping-pqc").unwrap();
    let mut wire = Vec::new();
    client.write_tls(&mut wire).unwrap();
    server.read_tls(&mut &wire[..]).unwrap();
    server.process_new_packets().unwrap();
    let mut recv = [0u8; 8];
    server.reader().read_exact(&mut recv).unwrap();
    assert_eq!(&recv, b"ping-pqc");

    // Wrong SHA-256 pin must fail.
    let bad_pin_cfg = build_pqc_client_config(Some([0xFFu8; 32])).unwrap();
    let mut bad_client =
        ClientConnection::new(bad_pin_cfg, ServerName::try_from("localhost").unwrap()).unwrap();
    let mut fresh_server = ServerConnection::new(server_cfg).unwrap();
    assert!(drive_tls_handshake(&mut bad_client, &mut fresh_server).is_err());
}

#[test]
fn keystore_implementations_persist_identity_and_peers() {
    // 1. MemorySecretStore + IdentityStore CRUD
    let mem = IdentityStore::new(MemorySecretStore::new());
    let id1 = mem.load_or_create_identity().unwrap();
    let id2 = mem.load_or_create_identity().unwrap();
    assert_eq!(id1.fingerprint(), id2.fingerprint());

    let peer = TrustedPeer {
        peer_id: "pc-1".into(),
        computer_name: "Desk".into(),
        x25519_public_key_hex: id1.x25519_public_hex(),
        mlkem768_public_key_hash_hex: id1.mlkem768_commitment_hex(),
        fingerprint: id1.fingerprint(),
        paired_at_iso: "2026-12-25T00:00:00Z".into(),
        pairing_code: "123456".into(),
        host_ip: "127.0.0.1".into(),
        signaling_port: 8767,
    };
    mem.upsert_trusted_peer(peer.clone()).unwrap();
    assert_eq!(mem.load_trusted_peers().unwrap(), vec![peer]);
    assert!(mem.remove_trusted_peer("pc-1").unwrap());
    assert!(mem.load_trusted_peers().unwrap().is_empty());

    // 2. EncryptedFileSecretStore
    let dir = tempfile::tempdir().unwrap();
    let file_store = EncryptedFileSecretStore::new(dir.path().to_path_buf(), [0x5Au8; 32]).unwrap();
    file_store
        .store_secret("seed", b"super-secret-bytes")
        .unwrap();
    let on_disk = std::fs::read(dir.path().join("seed.ks")).unwrap();
    assert_ne!(on_disk, b"super-secret-bytes");
    assert_eq!(
        file_store.load_secret("seed").unwrap().unwrap().as_slice(),
        b"super-secret-bytes"
    );
    file_store.delete_secret("seed").unwrap();
    assert!(file_store.load_secret("seed").unwrap().is_none());

    // 3. CallbackSecretStore (Android Keystore bridge simulation)
    let map = Arc::new(Mutex::new(
        std::collections::HashMap::<String, Vec<u8>>::new(),
    ));
    let m1 = map.clone();
    let m2 = map.clone();
    let m3 = map.clone();
    let cb = CallbackSecretStore::new(
        Box::new(move |k, v| {
            m1.lock().unwrap().insert(k.to_string(), v.to_vec());
            Ok(())
        }),
        Box::new(move |k| Ok(m2.lock().unwrap().get(k).cloned())),
        Box::new(move |k| {
            m3.lock().unwrap().remove(k);
            Ok(())
        }),
    );
    cb.store_secret("android_seed", b"keystore-wrapped")
        .unwrap();
    assert_eq!(
        cb.load_secret("android_seed").unwrap().unwrap().as_slice(),
        b"keystore-wrapped"
    );
    cb.delete_secret("android_seed").unwrap();
    assert!(cb.load_secret("android_seed").unwrap().is_none());

    // 4. Windows DPAPI store
    #[cfg(target_os = "windows")]
    {
        let dpapi_dir = tempfile::tempdir().unwrap();
        let dpapi = WindowsDpapiStore::with_directory(dpapi_dir.path().to_path_buf()).unwrap();
        dpapi
            .store_secret("win_seed", b"dpapi-secret-value")
            .unwrap();
        let disk_bytes = std::fs::read(dpapi_dir.path().join("win_seed.dpapi")).unwrap();
        assert_ne!(disk_bytes, b"dpapi-secret-value");
        assert_eq!(
            dpapi.load_secret("win_seed").unwrap().unwrap().as_slice(),
            b"dpapi-secret-value"
        );
        dpapi.delete_secret("win_seed").unwrap();
        assert!(dpapi.load_secret("win_seed").unwrap().is_none());
    }
}

#[test]
fn end_to_end_crypto_service_flow() {
    let mut desktop = CryptoService::new("desktop-host");
    let mut android = CryptoService::new("android-cam");

    // Desktop generates compact QR; Android parses it.
    let qr = desktop.create_qr_pairing_payload("StudioPC", vec!["192.168.1.10".into()], 8767);
    let qr_uri = qr.to_qr_uri().unwrap();
    let scanned = QrPairingPayload::parse_qr_uri(&qr_uri).unwrap();
    assert!(desktop.is_qr_code_authorized(&scanned.otp_token));

    // Mutual pairing.
    let desktop_pub = desktop.public_keys();
    let android_pub = android.public_keys();
    android
        .pair_and_trust_peer(PeerPairingInfo {
            peer_id: "desktop-host".into(),
            computer_name: "StudioPC".into(),
            remote_x25519_pub_hex: scanned.x25519_pub_hex,
            remote_mlkem_commit_hex: scanned.mlkem768_pub_hash_hex,
            pairing_code: scanned.otp_token.clone(),
            host_ip: "192.168.1.10".into(),
            signaling_port: 8767,
        })
        .unwrap();
    desktop
        .pair_and_trust_peer(PeerPairingInfo {
            peer_id: "android-cam".into(),
            computer_name: "Pixel".into(),
            remote_x25519_pub_hex: hex::encode(android_pub.x25519_pub),
            remote_mlkem_commit_hex: hex::encode(android_pub.mlkem768_pub_hash),
            pairing_code: scanned.otp_token,
            host_ip: "192.168.1.25".into(),
            signaling_port: 8765,
        })
        .unwrap();

    assert_eq!(
        desktop.compute_sas_for_peer("android-cam").unwrap(),
        android.compute_sas_for_peer("desktop-host").unwrap()
    );

    // HMAC challenge-response with replay blocking.
    let challenge = android.generate_challenge();
    let sig = desktop
        .sign_challenge_for_peer("android-cam", &challenge, "/api/connect")
        .unwrap();
    assert!(android
        .verify_peer_challenge("desktop-host", &challenge, "/api/connect", &sig, true)
        .is_ok());
    assert!(matches!(
        android.verify_peer_challenge("desktop-host", &challenge, "/api/connect", &sig, true),
        Err(CryptoError::ReplayDetected)
    ));

    // Hybrid PQC session establishment.
    let (init, desktop_keys) = desktop
        .initiate_session("android-cam", &android_pub.mlkem768_ek, b"session-1")
        .unwrap();
    let android_keys = android
        .accept_session("desktop-host", &init, b"session-1")
        .unwrap();
    assert_eq!(desktop_keys, android_keys);

    // Session token lifecycle.
    let token = android.issue_session_token(
        "desktop-host",
        SecurityMode::ZeroTrustPqc,
        Duration::from_secs(60),
    );
    assert!(android.validate_session_token(&token));
    assert!(android.revoke_session_token(&token));
    assert!(!android.validate_session_token(&token));

    // Media frame encryption between peers.
    let mut tx = MediaCipher::new(android_keys.media_key);
    let mut rx = MediaCipher::new(desktop_keys.media_key);
    let encrypted = tx
        .encrypt_media_frame(FrameType::VideoDelta, 0, b"nalu-bytes")
        .unwrap();
    let (_, clear) = rx.decrypt_media_frame(&encrypted, true).unwrap();
    assert_eq!(clear, b"nalu-bytes");

    // Revoking peer blocks further sessions.
    assert!(android.revoke_trusted_peer("desktop-host"));
    assert!(android
        .accept_session("desktop-host", &init, b"session-1")
        .is_err());
    let _ = desktop_pub;
}

#[test]
fn persistent_crypto_service_survives_restart() {
    let dir = tempfile::tempdir().unwrap();
    let key = [0x42u8; 32];
    let peer_service = CryptoService::new("remote-phone");
    let peer_pub = peer_service.public_keys();

    let (saved_peer_id, saved_pub) = {
        let store = EncryptedFileSecretStore::new(dir.path().to_path_buf(), key).unwrap();
        let mut svc = CryptoService::open_persistent("", Box::new(store)).unwrap();
        assert!(svc.peer_id().starts_with("koe-"));
        svc.pair_and_trust_peer(PeerPairingInfo {
            peer_id: "remote-phone".into(),
            computer_name: "Pixel".into(),
            remote_x25519_pub_hex: hex::encode(peer_pub.x25519_pub),
            remote_mlkem_commit_hex: hex::encode(peer_pub.mlkem768_pub_hash),
            pairing_code: "123456".into(),
            host_ip: "192.168.1.50".into(),
            signaling_port: 8765,
        })
        .unwrap();
        (svc.peer_id().to_string(), svc.public_keys())
    };

    // Reopen from disk with a brand-new EncryptedFileSecretStore.
    let store2 = EncryptedFileSecretStore::new(dir.path().to_path_buf(), key).unwrap();
    let mut reloaded = CryptoService::open_persistent("", Box::new(store2)).unwrap();
    assert_eq!(reloaded.peer_id(), saved_peer_id);
    assert_eq!(reloaded.public_keys().x25519_pub, saved_pub.x25519_pub);
    assert_eq!(
        reloaded.public_keys().mlkem768_pub_hash,
        saved_pub.mlkem768_pub_hash
    );
    assert!(reloaded.is_peer_trusted("remote-phone"));

    // HMAC challenge + Hybrid PQC session work across restart.
    let mut remote = peer_service;
    remote
        .pair_and_trust_peer(PeerPairingInfo {
            peer_id: saved_peer_id.clone(),
            computer_name: "Workstation".into(),
            remote_x25519_pub_hex: hex::encode(saved_pub.x25519_pub),
            remote_mlkem_commit_hex: hex::encode(saved_pub.mlkem768_pub_hash),
            pairing_code: "123456".into(),
            host_ip: "192.168.1.10".into(),
            signaling_port: 8767,
        })
        .unwrap();
    let challenge = reloaded.generate_challenge();
    let sig = remote
        .sign_challenge_for_peer(&saved_peer_id, &challenge, "connect")
        .unwrap();
    reloaded
        .verify_peer_challenge("remote-phone", &challenge, "connect", &sig, true)
        .unwrap();
    let (init, k1) = reloaded
        .initiate_session("remote-phone", &peer_pub.mlkem768_ek, b"restart-ctx")
        .unwrap();
    let k2 = remote
        .accept_session(&saved_peer_id, &init, b"restart-ctx")
        .unwrap();
    assert_eq!(k1, k2);

    // Revoking persists across restart.
    assert!(reloaded.revoke_trusted_peer("remote-phone"));
    drop(reloaded);

    let store3 = EncryptedFileSecretStore::new(dir.path().to_path_buf(), key).unwrap();
    let after_revoke = CryptoService::open_persistent("", Box::new(store3)).unwrap();
    assert!(!after_revoke.is_peer_trusted("remote-phone"));
}

#[test]
fn otp_is_single_use_and_not_reauthorized_after_pairing() {
    let mut desktop = CryptoService::new("desktop-otp");
    let phone = CryptoService::new("phone-otp");
    let phone_pub = phone.public_keys();

    let qr = desktop.create_qr_pairing_payload("PC", vec!["127.0.0.1".into()], 8767);
    assert!(desktop.is_qr_code_authorized(&qr.otp_token));
    assert!(desktop.consume_qr_code(&qr.otp_token));
    assert!(!desktop.consume_qr_code(&qr.otp_token));
    assert!(!desktop.is_qr_code_authorized(&qr.otp_token));

    desktop
        .pair_and_trust_peer(PeerPairingInfo {
            peer_id: "phone-otp".into(),
            computer_name: "Phone".into(),
            remote_x25519_pub_hex: hex::encode(phone_pub.x25519_pub),
            remote_mlkem_commit_hex: hex::encode(phone_pub.mlkem768_pub_hash),
            pairing_code: qr.otp_token.clone(),
            host_ip: "127.0.0.1".into(),
            signaling_port: 8765,
        })
        .unwrap();
    assert!(
        !desktop.is_qr_code_authorized(&qr.otp_token),
        "pairing must not re-authorize a consumed OTP"
    );
}
