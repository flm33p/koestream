use criterion::{black_box, criterion_group, criterion_main, Criterion, Throughput};
use koestream_crypto::*;
use rand::rngs::OsRng;
use rustls::pki_types::ServerName;
use rustls::{ClientConnection, ServerConnection};
use x25519_dalek::{EphemeralSecret, PublicKey, StaticSecret};

fn bench_handshakes(c: &mut Criterion) {
    let mut group = c.benchmark_group("handshake");

    let responder_static = StaticSecret::random_from_rng(OsRng);
    let responder_pub = PublicKey::from(&responder_static);

    group.bench_function("x25519_only", |b| {
        b.iter(|| {
            let eph = EphemeralSecret::random_from_rng(OsRng);
            let eph_pub = PublicKey::from(&eph);
            let s1 = eph.diffie_hellman(black_box(&responder_pub));
            let s2 = responder_static.diffie_hellman(black_box(&eph_pub));
            black_box((s1.as_bytes(), s2.as_bytes()));
        });
    });

    let bob = NodeIdentity::generate();
    let bob_pub = bob.public_keys();
    let ctx = b"koestream-bench";

    group.bench_function("hybrid_x25519_mlkem768", |b| {
        b.iter(|| {
            let (init, alice_keys) = initiate_hybrid_handshake(
                black_box(&bob_pub.x25519_pub),
                black_box(&bob_pub.mlkem768_ek),
                Some(black_box(&bob_pub.mlkem768_pub_hash)),
                black_box(ctx),
            )
            .unwrap();
            let bob_keys = bob.complete_hybrid_handshake(&init, ctx).unwrap();
            black_box((alice_keys.master_key, bob_keys.master_key));
        });
    });

    group.finish();
}

fn bench_aead(c: &mut Criterion) {
    let mut group = c.benchmark_group("aead");

    for (label, size) in [
        ("chacha20poly1305_720p_15kb", 15 * 1024usize),
        ("chacha20poly1305_1080p_50kb", 50 * 1024usize),
    ] {
        group.throughput(Throughput::Bytes(size as u64));
        let payload = vec![0xA5u8; size];
        let mut tx = MediaCipher::new([0x33u8; 32]);
        let rx = MediaCipher::new([0x33u8; 32]);
        let mut packet_buf = Vec::with_capacity(size + MIN_PACKET_LEN);

        group.bench_function(label, |b| {
            b.iter(|| {
                if tx.needs_rekey() {
                    tx.rekey([0x44u8; 32]);
                }
                tx.encrypt_media_frame_into(
                    FrameType::VideoDelta,
                    0,
                    black_box(&payload),
                    &mut packet_buf,
                )
                .unwrap();
                let (_, clear) = rx
                    .decrypt_media_frame_stateless(black_box(&packet_buf))
                    .unwrap();
                black_box(clear.len());
            });
        });
    }

    group.finish();
}

fn bench_auth(c: &mut Criterion) {
    let mut group = c.benchmark_group("auth");
    let key = [0x99u8; 32];
    let challenge = generate_challenge_nonce();
    let mut auth = ChallengeAuthenticator::new(MAX_TRACKED_NONCES);

    group.bench_function("hmac_sha256_challenge_sign_verify", |b| {
        b.iter(|| {
            let sig = sign_challenge(
                black_box(&key),
                black_box(&challenge),
                black_box("desktop-1"),
                black_box("/api/connect"),
            );
            auth.verify_response(
                &key,
                &challenge,
                "desktop-1",
                "/api/connect",
                black_box(&sig),
                false,
            )
            .unwrap();
        });
    });

    group.finish();
}

fn bench_tls_pqc(c: &mut Criterion) {
    let mut group = c.benchmark_group("tls");
    let cert = generate_self_signed_peer_cert("bench-peer", &["127.0.0.1".into()]).unwrap();
    let server_cfg = build_pqc_server_config(cert.cert_der.clone(), cert.key_der.to_vec()).unwrap();
    let client_cfg = build_pqc_client_config(Some(cert.cert_sha256)).unwrap();

    group.bench_function("tls13_pqc_x25519mlkem768_handshake", |b| {
        let mut wire = Vec::with_capacity(4096);
        b.iter(|| {
            let server_name = ServerName::try_from("localhost").unwrap();
            let mut client = ClientConnection::new(client_cfg.clone(), server_name).unwrap();
            let mut server = ServerConnection::new(server_cfg.clone()).unwrap();

            for _ in 0..16 {
                if client.wants_write() {
                    wire.clear();
                    let _ = client.write_tls(&mut wire);
                    if !wire.is_empty() {
                        server.read_tls(&mut &wire[..]).unwrap();
                        server.process_new_packets().unwrap();
                    }
                }
                if server.wants_write() {
                    wire.clear();
                    let _ = server.write_tls(&mut wire);
                    if !wire.is_empty() {
                        client.read_tls(&mut &wire[..]).unwrap();
                        client.process_new_packets().unwrap();
                    }
                }
                if !client.is_handshaking() && !server.is_handshaking() {
                    break;
                }
            }
            black_box(client.negotiated_key_exchange_group().unwrap().name());
        });
    });

    group.finish();
}

criterion_group!(
    benches,
    bench_handshakes,
    bench_aead,
    bench_auth,
    bench_tls_pqc
);
criterion_main!(benches);
