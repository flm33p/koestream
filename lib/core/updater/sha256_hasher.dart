import 'dart:io';
import 'dart:typed_data';

/// Pure-Dart FIPS 180-4 SHA-256 implementation (zero external dependencies).
const List<int> _kRoundConstants = [
  0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
  0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
  0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
  0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
  0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
  0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
  0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
  0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
];

int _rotr32(int x, int n) => ((x & 0xFFFFFFFF) >> n) | ((x << (32 - n)) & 0xFFFFFFFF);

class _Sha256Sink {
  int _h0 = 0x6a09e667;
  int _h1 = 0xbb67ae85;
  int _h2 = 0x3c6ef372;
  int _h3 = 0xa54ff53a;
  int _h4 = 0x510e527f;
  int _h5 = 0x9b05688c;
  int _h6 = 0x1f83d9ab;
  int _h7 = 0x5be0cd19;

  final Uint8List _block = Uint8List(64);
  final Uint32List _w = Uint32List(64);
  int _blockPos = 0;
  int _totalBytes = 0;

  void add(List<int> bytes) {
    var offset = 0;
    final len = bytes.length;
    _totalBytes += len;

    while (offset < len) {
      final take = (64 - _blockPos).clamp(0, len - offset);
      _block.setRange(_blockPos, _blockPos + take, bytes, offset);
      _blockPos += take;
      offset += take;
      if (_blockPos == 64) {
        _processBlock();
        _blockPos = 0;
      }
    }
  }

  void _processBlock() {
    for (var i = 0; i < 16; i++) {
      final j = i * 4;
      _w[i] = (_block[j] << 24) |
          (_block[j + 1] << 16) |
          (_block[j + 2] << 8) |
          _block[j + 3];
    }
    for (var i = 16; i < 64; i++) {
      final w15 = _w[i - 15];
      final w2 = _w[i - 2];
      final s0 = _rotr32(w15, 7) ^ _rotr32(w15, 18) ^ (w15 >> 3);
      final s1 = _rotr32(w2, 17) ^ _rotr32(w2, 19) ^ (w2 >> 10);
      _w[i] = (_w[i - 16] + s0 + _w[i - 7] + s1) & 0xFFFFFFFF;
    }

    var a = _h0;
    var b = _h1;
    var c = _h2;
    var d = _h3;
    var e = _h4;
    var f = _h5;
    var g = _h6;
    var h = _h7;

    for (var i = 0; i < 64; i++) {
      final s1 = _rotr32(e, 6) ^ _rotr32(e, 11) ^ _rotr32(e, 25);
      final ch = (e & f) ^ ((~e & 0xFFFFFFFF) & g);
      final temp1 = (h + s1 + ch + _kRoundConstants[i] + _w[i]) & 0xFFFFFFFF;
      final s0 = _rotr32(a, 2) ^ _rotr32(a, 13) ^ _rotr32(a, 22);
      final maj = (a & b) ^ (a & c) ^ (b & c);
      final temp2 = (s0 + maj) & 0xFFFFFFFF;

      h = g;
      g = f;
      f = e;
      e = (d + temp1) & 0xFFFFFFFF;
      d = c;
      c = b;
      b = a;
      a = (temp1 + temp2) & 0xFFFFFFFF;
    }

    _h0 = (_h0 + a) & 0xFFFFFFFF;
    _h1 = (_h1 + b) & 0xFFFFFFFF;
    _h2 = (_h2 + c) & 0xFFFFFFFF;
    _h3 = (_h3 + d) & 0xFFFFFFFF;
    _h4 = (_h4 + e) & 0xFFFFFFFF;
    _h5 = (_h5 + f) & 0xFFFFFFFF;
    _h6 = (_h6 + g) & 0xFFFFFFFF;
    _h7 = (_h7 + h) & 0xFFFFFFFF;
  }

  String digestHex() {
    final bitLen = _totalBytes * 8;
    final padding = <int>[0x80];
    while ((_blockPos + padding.length) % 64 != 56) {
      padding.add(0);
    }
    final lenBytes = Uint8List(8);
    final bd = ByteData.sublistView(lenBytes);
    bd.setUint64(0, bitLen, Endian.big);
    padding.addAll(lenBytes);

    final savedTotal = _totalBytes;
    add(padding);
    _totalBytes = savedTotal;

    final out = StringBuffer();
    for (final v in [_h0, _h1, _h2, _h3, _h4, _h5, _h6, _h7]) {
      out.write(v.toRadixString(16).padLeft(8, '0'));
    }
    return out.toString();
  }
}

/// Computes lowercase hex SHA-256 for an in-memory byte buffer.
String computeBytesSha256(List<int> bytes) {
  final sink = _Sha256Sink()..add(bytes);
  return sink.digestHex();
}

/// Computes lowercase hex SHA-256 for a file by streaming chunks.
Future<String> computeFileSha256(File file) async {
  final sink = _Sha256Sink();
  await for (final chunk in file.openRead()) {
    sink.add(chunk);
  }
  return sink.digestHex();
}

/// Constant-time comparison for equal-length hex digest strings.
bool constantTimeHexEquals(String a, String b) {
  final left = a.trim().toLowerCase();
  final right = b.trim().toLowerCase();
  if (left.length != right.length || left.isEmpty) return false;
  var diff = 0;
  for (var i = 0; i < left.length; i++) {
    diff |= left.codeUnitAt(i) ^ right.codeUnitAt(i);
  }
  return diff == 0;
}
