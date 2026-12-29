import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';
import 'package:cryptography/cryptography.dart';
import 'models.dart';

/// Zero-Trust Security, Mutual Pairing & End-to-End Stream Encryption Service.
///
/// Implements:
/// 1. X25519 Elliptic-Curve Diffie-Hellman (ECDH) Key Exchange.
/// 2. HKDF-SHA256 Master & Ephemeral Session Key Derivation.
/// 3. QR Embedded Pairing Code (`otpToken`) verification and authorization.
/// 4. HMAC-SHA256 Challenge-Response authentication to block unauthorized peers.
/// 5. ChaCha20-Poly1305 AEAD high-speed media frame encryption (<0.3ms overhead).
class CryptoPairingService {
  final X25519 _x25519 = X25519();
  final Hkdf _hkdf = Hkdf(hmac: Hmac.sha256(), outputLength: 32);
  final Hmac _hmac = Hmac.sha256();
  final Chacha20 _cipher = Chacha20.poly1305Aead();
  final Sha256 _sha256 = Sha256();

  SimpleKeyPair? _identityKeyPair;
  final Map<String, TrustedPeer> _trustedPeers = {};
  final Map<String, SecretKey> _peerSharedSecrets = {};
  final Set<String> _authorizedQrCodes = {};
  final Set<String> _consumedChallengeNonces = {};
  final Set<String> _authorizedSessionTokens = {};
  static const int _maxTrackedNonces = 1024;

  List<TrustedPeer> get trustedPeers => _trustedPeers.values.toList();
  List<String> get authorizedQrCodes => _authorizedQrCodes.toList();

  /// Generates a cryptographically secure ephemeral session token for WebSocket authentication.
  String generateSessionToken() {
    final token = generateChallengeNonce();
    _authorizedSessionTokens.add(token);
    return token;
  }

  /// Validates if an incoming WebSocket session token was issued by this service.
  bool isSessionTokenValid(String token) {
    return token.trim().isNotEmpty && _authorizedSessionTokens.contains(token.trim());
  }

  /// Revokes an active session token.
  void revokeSessionToken(String token) {
    _authorizedSessionTokens.remove(token.trim());
  }

  /// Initializes or loads the node's X25519 identity keypair.
  Future<void> initializeIdentity({List<int>? seedBytes}) async {
    if (seedBytes != null && seedBytes.length == 32) {
      _identityKeyPair = await _x25519.newKeyPairFromSeed(seedBytes);
    } else {
      _identityKeyPair = await _x25519.newKeyPair();
    }
  }

  /// Returns our public key encoded as lowercase hexadecimal.
  Future<String> getPublicKeyHex() async {
    if (_identityKeyPair == null) await initializeIdentity();
    final pub = await _identityKeyPair!.extractPublicKey();
    return _bytesToHex(pub.bytes);
  }

  /// Computes a human-readable colon-separated SHA-256 fingerprint of a public key.
  Future<String> computeFingerprint(String publicKeyHex) async {
    final hash = await _sha256.hash(_hexToBytes(publicKeyHex));
    return hash.bytes
        .take(8)
        .map((b) => b.toRadixString(16).padLeft(2, '0').toUpperCase())
        .join(':');
  }

  /// Computes a 6-digit Short Authentication String (SAS, e.g. "849-201")
  /// from both peers' public keys for manual network pairing confirmation.
  Future<String> computeSixDigitSas(String remotePublicKeyHex) async {
    final localHex = await getPublicKeyHex();
    final sorted = [localHex.toLowerCase(), remotePublicKeyHex.toLowerCase()]
      ..sort();
    final digest = await _sha256.hash(utf8.encode(sorted.join('|')));
    final value = ((digest.bytes[0] << 16) |
            (digest.bytes[1] << 8) |
            digest.bytes[2]) %
        1000000;
    final str = value.toString().padLeft(6, '0');
    return '${str.substring(0, 3)}-${str.substring(3, 6)}';
  }

  /// Generates a 6-digit pairing code to embed inside the PC's QR code.
  String generateQrPairingCode() {
    final rng = Random.secure();
    final code = (100000 + rng.nextInt(900000)).toString();
    _authorizedQrCodes.add(code);
    return code;
  }

  void authorizeQrPairingCode(String code) {
    if (code.trim().isNotEmpty) {
      _authorizedQrCodes.add(code.trim());
    }
  }

  bool isQrPairingCodeValid(String code) {
    final clean = code.trim();
    return clean.isNotEmpty && _authorizedQrCodes.contains(clean);
  }

  /// Completes ECDH pairing with a remote peer, derives a 256-bit shared key
  /// via HKDF-SHA256, and registers the peer in the Trusted Peers store.
  Future<TrustedPeer> pairAndTrustPeer({
    required String peerId,
    required String computerName,
    required String remotePublicKeyHex,
    String pairingCode = '',
    String hostIp = '',
    int signalingPort = 8767,
  }) async {
    final cleanPub = remotePublicKeyHex.trim();
    if (cleanPub.isEmpty || cleanPub.length != 64) {
      throw ArgumentError(
        'Remote public key hex must be 64 characters (32 bytes X25519), got ${cleanPub.length}',
      );
    }
    if (_identityKeyPair == null) await initializeIdentity();
    if (pairingCode.trim().isNotEmpty) {
      _authorizedQrCodes.add(pairingCode.trim());
    }
    final remotePub = SimplePublicKey(
      _hexToBytes(cleanPub),
      type: KeyPairType.x25519,
    );
    final rawShared = await _x25519.sharedSecretKey(
      keyPair: _identityKeyPair!,
      remotePublicKey: remotePub,
    );
    final derivedKey = await _hkdf.deriveKey(
      secretKey: rawShared,
      nonce: utf8.encode('koestream-v2-e2ee-salt'),
      info: utf8.encode('koestream-peer-auth-and-media'),
    );
    final fingerprint = await computeFingerprint(remotePublicKeyHex);
    final existing = _trustedPeers[peerId];
    final peer = TrustedPeer(
      peerId: peerId,
      computerName: computerName,
      publicKeyHex: remotePublicKeyHex,
      fingerprint: fingerprint,
      pairedAtIso: DateTime.now().toUtc().toIso8601String(),
      pairingCode: pairingCode.trim().isNotEmpty
          ? pairingCode.trim()
          : (existing?.pairingCode ?? ''),
      hostIp: hostIp.trim().isNotEmpty
          ? hostIp.trim()
          : (existing?.hostIp ?? ''),
      signalingPort: signalingPort > 0
          ? signalingPort
          : (existing?.signalingPort ?? 8767),
    );
    _trustedPeers[peerId] = peer;
    _peerSharedSecrets[peerId] = derivedKey;
    if (remotePublicKeyHex.isNotEmpty) {
      _peerSharedSecrets[remotePublicKeyHex.toLowerCase()] = derivedKey;
      _peerSharedSecrets[remotePublicKeyHex] = derivedKey;
    }
    return peer;
  }

  SecretKey? _resolvePeerSecretKey(String peerId, {String? publicKeyHex}) {
    final direct = _peerSharedSecrets[peerId];
    if (direct != null) return direct;
    if (publicKeyHex != null && publicKeyHex.isNotEmpty) {
      final byPub = _peerSharedSecrets[publicKeyHex] ??
          _peerSharedSecrets[publicKeyHex.toLowerCase()];
      if (byPub != null) return byPub;
    }
    final peer = _trustedPeers[peerId];
    if (peer != null && peer.publicKeyHex.isNotEmpty) {
      final byPeerPub = _peerSharedSecrets[peer.publicKeyHex] ??
          _peerSharedSecrets[peer.publicKeyHex.toLowerCase()];
      if (byPeerPub != null) return byPeerPub;
    }
    return null;
  }

  bool isPeerTrusted(String peerId, {String? publicKeyHex}) {
    if (_trustedPeers.containsKey(peerId)) return true;
    if (publicKeyHex != null && publicKeyHex.isNotEmpty) {
      for (final p in _trustedPeers.values) {
        if (p.publicKeyHex.toLowerCase() == publicKeyHex.toLowerCase()) {
          return true;
        }
      }
    }
    return false;
  }

  bool isPeerOrCodeAuthorized(
    String peerId,
    String? pairingCode, {
    String? publicKeyHex,
  }) {
    if (isPeerTrusted(peerId, publicKeyHex: publicKeyHex)) return true;
    if (pairingCode != null && isQrPairingCodeValid(pairingCode)) return true;
    return false;
  }

  void revokeTrustedPeer(String peerId) {
    final removed = _trustedPeers.remove(peerId);
    if (removed != null && removed.pairingCode.isNotEmpty) {
      _authorizedQrCodes.remove(removed.pairingCode);
    }
    _peerSharedSecrets.remove(peerId);
  }

  /// Generates a random 32-byte cryptographic challenge for incoming connection handshakes.
  String generateChallengeNonce() {
    final rng = Random.secure();
    final bytes = List<int>.generate(32, (_) => rng.nextInt(256));
    return _bytesToHex(bytes);
  }

  /// Signs a challenge nonce using the shared secret derived with [peerId].
  Future<String> signChallenge({
    required String peerId,
    required String challengeHex,
    String? publicKeyHex,
  }) async {
    final secretKey = _resolvePeerSecretKey(peerId, publicKeyHex: publicKeyHex);
    if (secretKey == null) {
      throw StateError('Peer $peerId is not paired/trusted');
    }
    final mac = await _hmac.calculateMac(
      _hexToBytes(challengeHex),
      secretKey: secretKey,
    );
    return _bytesToHex(mac.bytes);
  }

  /// Verifies a peer's HMAC challenge signature. Returns false if the peer is
  /// unknown or the signature does not match (preventing unauthorized access).
  /// When [trackNonce] is true, replay attacks with identical challenge nonces are blocked.
  Future<bool> verifyChallengeResponse({
    required String peerId,
    required String challengeHex,
    required String signatureHex,
    String? publicKeyHex,
    bool trackNonce = false,
  }) async {
    final cleanChallenge = challengeHex.trim().toLowerCase();
    if (cleanChallenge.isEmpty || (trackNonce && _consumedChallengeNonces.contains(cleanChallenge))) {
      return false;
    }
    if (!isPeerTrusted(peerId, publicKeyHex: publicKeyHex)) return false;
    final expectedHex = await signChallenge(
      peerId: peerId,
      challengeHex: challengeHex,
      publicKeyHex: publicKeyHex,
    );
    final isValid = _constantTimeEquals(expectedHex, signatureHex.toLowerCase());
    if (isValid && trackNonce) {
      if (_consumedChallengeNonces.length >= _maxTrackedNonces) {
        _consumedChallengeNonces.remove(_consumedChallengeNonces.first);
      }
      _consumedChallengeNonces.add(cleanChallenge);
    }
    return isValid;
  }

  /// Encrypts a media frame (H.264 NAL unit or Opus audio packet) using
  /// ChaCha20-Poly1305 AEAD with a 12-byte deterministic sequence nonce.
  Future<Uint8List> encryptMediaFrame({
    required String peerId,
    required int frameType, // 1 = Video Keyframe, 2 = Video Delta, 3 = Audio
    required int sequenceNumber,
    required Uint8List payload,
    String? publicKeyHex,
  }) async {
    final secretKey = _resolvePeerSecretKey(peerId, publicKeyHex: publicKeyHex);
    if (secretKey == null) {
      throw StateError('Cannot encrypt frame: unknown peer $peerId');
    }
    final nonce = _buildNonce(frameType, sequenceNumber);
    final aad = nonce;
    final secretBox = await _cipher.encrypt(
      payload,
      secretKey: secretKey,
      nonce: nonce,
      aad: aad,
    );

    final out = BytesBuilder(copy: false);
    out.add(nonce);
    out.add(secretBox.cipherText);
    out.add(secretBox.mac.bytes);
    return out.toBytes();
  }

  /// Decrypts and authenticates an encrypted media packet.
  Future<Uint8List> decryptMediaFrame({
    required String peerId,
    required Uint8List encryptedPacket,
    String? publicKeyHex,
  }) async {
    if (encryptedPacket.length < 28) {
      throw ArgumentError('Encrypted packet too short (< 28 bytes)');
    }
    final secretKey = _resolvePeerSecretKey(peerId, publicKeyHex: publicKeyHex);
    if (secretKey == null) {
      throw StateError('Cannot decrypt frame: unknown peer $peerId');
    }
    final nonce = encryptedPacket.sublist(0, 12);
    final cipherText =
        encryptedPacket.sublist(12, encryptedPacket.length - 16);
    final macBytes = encryptedPacket.sublist(encryptedPacket.length - 16);

    final box = SecretBox(cipherText, nonce: nonce, mac: Mac(macBytes));
    final clearBytes = await _cipher.decrypt(
      box,
      secretKey: secretKey,
      aad: nonce,
    );
    return Uint8List.fromList(clearBytes);
  }

  /// Encrypts a file chunk or generic binary payload using ChaCha20-Poly1305 AEAD
  /// with a cryptographically random 12-byte nonce and HMAC/AEAD authentication tag.
  Future<Uint8List> encryptGenericPayload({
    required String peerId,
    required Uint8List payload,
    String? publicKeyHex,
  }) async {
    final secretKey = _resolvePeerSecretKey(peerId, publicKeyHex: publicKeyHex);
    if (secretKey == null) {
      throw StateError('Cannot encrypt payload: unknown peer $peerId');
    }
    final rng = Random.secure();
    final nonce = Uint8List.fromList(List<int>.generate(12, (_) => rng.nextInt(256)));
    final secretBox = await _cipher.encrypt(
      payload,
      secretKey: secretKey,
      nonce: nonce,
      aad: nonce,
    );
    final out = BytesBuilder(copy: false);
    out.add(nonce);
    out.add(secretBox.cipherText);
    out.add(secretBox.mac.bytes);
    return out.toBytes();
  }

  /// Decrypts and verifies a generic binary payload encrypted with [encryptGenericPayload].
  Future<Uint8List> decryptGenericPayload({
    required String peerId,
    required Uint8List encryptedPayload,
    String? publicKeyHex,
  }) async {
    return decryptMediaFrame(
      peerId: peerId,
      encryptedPacket: encryptedPayload,
      publicKeyHex: publicKeyHex,
    );
  }

  /// Encrypts clipboard text end-to-end using ChaCha20-Poly1305 AEAD and returns hex.
  Future<String> encryptClipboardText({
    required String peerId,
    required String text,
    String? publicKeyHex,
  }) async {
    final utf8Bytes = Uint8List.fromList(utf8.encode(text));
    final encrypted = await encryptGenericPayload(
      peerId: peerId,
      payload: utf8Bytes,
      publicKeyHex: publicKeyHex,
    );
    return _bytesToHex(encrypted);
  }

  /// Decrypts and authenticates an encrypted hex clipboard payload.
  Future<String> decryptClipboardText({
    required String peerId,
    required String cipherHex,
    String? publicKeyHex,
  }) async {
    final encryptedBytes = _hexToBytes(cipherHex);
    final decryptedBytes = await decryptGenericPayload(
      peerId: peerId,
      encryptedPayload: encryptedBytes,
      publicKeyHex: publicKeyHex,
    );
    return utf8.decode(decryptedBytes);
  }

  /// Computes lowercase SHA-256 hex digest of a byte buffer.
  Future<String> computeSha256Hex(List<int> bytes) async {
    final digest = await _sha256.hash(bytes);
    return _bytesToHex(digest.bytes);
  }

  /// Computes SHA-256 for a file by streaming chunks without loading it into memory.
  Future<String> computeFileSha256(File file) async {
    final sink = _sha256.newHashSink();
    await for (final chunk in file.openRead()) {
      sink.add(chunk);
    }
    sink.close();
    final digest = await sink.hash();
    return _bytesToHex(digest.bytes);
  }

  /// Creates a new streaming SHA-256 sink.
  HashSink newSha256Sink() => _sha256.newHashSink();

  static String bytesToHex(List<int> bytes) => _bytesToHex(bytes);

  Uint8List _buildNonce(int frameType, int sequenceNumber) {
    final bd = ByteData(12);
    bd.setUint8(0, frameType & 0xFF);
    bd.setUint8(1, 0x01);
    bd.setUint16(2, 0);
    bd.setUint64(4, sequenceNumber, Endian.big);
    return bd.buffer.asUint8List();
  }

  static String _bytesToHex(List<int> bytes) =>
      bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

  static Uint8List _hexToBytes(String hex) {
    final clean = hex.trim();
    if (clean.isEmpty || clean.length.isOdd) {
      throw FormatException('Hex string must have an even length (was ${clean.length})');
    }
    final result = Uint8List(clean.length ~/ 2);
    for (var i = 0; i < clean.length; i += 2) {
      result[i ~/ 2] = int.parse(clean.substring(i, i + 2), radix: 16);
    }
    return result;
  }

  static bool _constantTimeEquals(String a, String b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
    }
    return diff == 0;
  }
}
