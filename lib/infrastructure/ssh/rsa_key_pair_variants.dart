import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';
// ignore: implementation_imports
import 'package:dartssh2/src/hostkey/hostkey_rsa.dart';
// ignore: implementation_imports
import 'package:dartssh2/src/ssh_hostkey.dart';

const _mask32 = 0xffffffff;

final BigInt _bigMask64 = (BigInt.one << 64) - BigInt.one;
final BigInt _sqrtScale = BigInt.one << 128;
final BigInt _cbrtScale = BigInt.one << 192;

final List<({int hi, int lo})> _sha512InitialHash = _buildSha512InitialHash();
final List<({int hi, int lo})> _sha512RoundConstants =
    _buildSha512RoundConstants();

List<int> _firstPrimes(int count) {
  final primes = <int>[];
  var candidate = 2;
  while (primes.length < count) {
    var prime = true;
    for (var d = 2; d * d <= candidate; d++) {
      if (candidate % d == 0) {
        prime = false;
        break;
      }
    }
    if (prime) primes.add(candidate);
    candidate++;
  }
  return primes;
}

({int hi, int lo}) _bigFractionToPair(BigInt root) {
  final frac = root & _bigMask64;
  return (
    hi: ((frac >> 32) & BigInt.from(_mask32)).toInt(),
    lo: (frac & BigInt.from(_mask32)).toInt(),
  );
}

BigInt _intNthRoot(BigInt n, int k) {
  if (n <= BigInt.one) return n;
  var low = BigInt.one;
  var high = BigInt.one << ((n.bitLength + k - 1) ~/ k);
  while (low < high) {
    final mid = (low + high + BigInt.one) >> 1;
    if (mid.pow(k) <= n) {
      low = mid;
    } else {
      high = mid - BigInt.one;
    }
  }
  return low;
}

List<({int hi, int lo})> _buildSha512InitialHash() => [
      for (final p in _firstPrimes(8))
        _bigFractionToPair(_intNthRoot(BigInt.from(p) * _sqrtScale, 2)),
    ];

List<({int hi, int lo})> _buildSha512RoundConstants() => [
      for (final p in _firstPrimes(80))
        _bigFractionToPair(_intNthRoot(BigInt.from(p) * _cbrtScale, 3)),
    ];

/// Expands RSA key pairs so `SSHClient` tries `rsa-sha2-256`, `rsa-sha2-512`,
/// and legacy `ssh-rsa` (SHA-1) when authenticating against an SSH server.
List<SSHKeyPair>? expandIdentitiesForAuth(List<SSHKeyPair>? pairs) {
  if (pairs == null) return null;
  final expanded = <SSHKeyPair>[];
  for (final pair in pairs) {
    if (pair is OpenSSHRsaKeyPair || pair is RsaPrivateKey) {
      expanded.add(pair);
      expanded.add(_RsaAlgorithmKeyPair(pair, SSHRsaSignatureType.sha512));
      expanded.add(_RsaAlgorithmKeyPair(pair, SSHRsaSignatureType.sha1));
    } else {
      expanded.add(pair);
    }
  }
  return expanded;
}

class _RsaAlgorithmKeyPair implements SSHKeyPair {
  _RsaAlgorithmKeyPair(this._inner, this.type);

  final SSHKeyPair _inner;

  @override
  final String type;

  @override
  String get name => 'ssh-rsa';

  @override
  SSHHostKey toPublicKey() => _inner.toPublicKey();

  @override
  String toPem() => _inner.toPem();

  @override
  SSHSignature sign(Uint8List data) {
    final digestInfoPrefix = switch (type) {
      SSHRsaSignatureType.sha512 => _sha512DigestInfoPrefix,
      SSHRsaSignatureType.sha1 => _sha1DigestInfoPrefix,
      _ => throw UnsupportedError('Unsupported RSA signature algorithm: $type'),
    };
    final digest = switch (type) {
      SSHRsaSignatureType.sha512 => sha512Digest(data),
      SSHRsaSignatureType.sha1 => sha1Digest(data),
      _ => throw UnsupportedError('Unsupported RSA signature algorithm: $type'),
    };
    final key = _inner;
    final Uint8List signature;
    if (key is OpenSSHRsaKeyPair) {
      signature = _rsaSignPkcs1v15(
        n: key.n,
        d: key.d,
        p: key.p,
        q: key.q,
        digestInfoPrefix: digestInfoPrefix,
        digest: digest,
      );
    } else if (key is RsaPrivateKey) {
      signature = _rsaSignPkcs1v15(
        n: key.n,
        d: key.d,
        p: key.p,
        q: key.q,
        digestInfoPrefix: digestInfoPrefix,
        digest: digest,
      );
    } else {
      throw StateError('Expected an RSA key pair, got ${key.runtimeType}');
    }
    return SSHRsaSignature(type, signature);
  }
}

const _sha512DigestInfoPrefix = <int>[
  0x30,
  0x51,
  0x30,
  0x0d,
  0x06,
  0x09,
  0x60,
  0x86,
  0x48,
  0x01,
  0x65,
  0x03,
  0x04,
  0x02,
  0x03,
  0x05,
  0x00,
  0x04,
  0x40,
];

const _sha1DigestInfoPrefix = <int>[
  0x30,
  0x21,
  0x30,
  0x09,
  0x06,
  0x05,
  0x2b,
  0x0e,
  0x03,
  0x02,
  0x1a,
  0x05,
  0x00,
  0x04,
  0x14,
];

Uint8List _rsaSignPkcs1v15({
  required BigInt n,
  required BigInt d,
  required BigInt p,
  required BigInt q,
  required List<int> digestInfoPrefix,
  required Uint8List digest,
}) {
  final modulusBytes = (n.bitLength + 7) ~/ 8;
  final digestInfoLen = digestInfoPrefix.length + digest.length;
  final psLen = modulusBytes - digestInfoLen - 3;
  if (psLen < 8) {
    throw ArgumentError('RSA key modulus too short for PKCS#1 v1.5 signature');
  }
  final em = Uint8List(modulusBytes);
  em[0] = 0x00;
  em[1] = 0x01;
  em.fillRange(2, 2 + psLen, 0xff);
  em[2 + psLen] = 0x00;
  var cursor = 3 + psLen;
  em.setRange(cursor, cursor + digestInfoPrefix.length, digestInfoPrefix);
  cursor += digestInfoPrefix.length;
  em.setRange(cursor, cursor + digest.length, digest);

  final m = _bytesToBigInt(em);
  final BigInt s;
  if (p > BigInt.one && q > BigInt.one && p * q == n) {
    final dP = d % (p - BigInt.one);
    final dQ = d % (q - BigInt.one);
    final qInv = q.modInverse(p);
    final m1 = m.modPow(dP, p);
    final m2 = m.modPow(dQ, q);
    final h = ((m1 - m2) * qInv) % p;
    final positiveH = h.isNegative ? h + p : h;
    s = (m2 + q * positiveH) % n;
  } else {
    s = m.modPow(d, n);
  }
  return _bigIntToFixedBytes(s, modulusBytes);
}

BigInt _bytesToBigInt(Uint8List bytes) {
  var value = BigInt.zero;
  for (final byte in bytes) {
    value = (value << 8) | BigInt.from(byte);
  }
  return value;
}

Uint8List _bigIntToFixedBytes(BigInt value, int length) {
  final out = Uint8List(length);
  var remaining = value;
  final mask = BigInt.from(0xff);
  for (var i = length - 1; i >= 0 && remaining > BigInt.zero; i--) {
    out[i] = (remaining & mask).toInt();
    remaining = remaining >> 8;
  }
  return out;
}

int _rotl32(int value, int shift) {
  final v = value & _mask32;
  return ((v << shift) | (v >>> (32 - shift))) & _mask32;
}

/// Computes the synchronous FIPS 180-4 SHA-1 digest of [data].
Uint8List sha1Digest(Uint8List data) {
  final bitLength = data.length * 8;
  final paddedLength = ((data.length + 9 + 63) ~/ 64) * 64;
  final padded = Uint8List(paddedLength)..setAll(0, data);
  padded[data.length] = 0x80;
  final bd = ByteData.sublistView(padded);
  bd.setUint32(paddedLength - 8, (bitLength >>> 32) & _mask32, Endian.big);
  bd.setUint32(paddedLength - 4, bitLength & _mask32, Endian.big);

  var h0 = 0x67452301;
  var h1 = 0xefcdab89;
  var h2 = 0x98badcfe;
  var h3 = 0x10325476;
  var h4 = 0xc3d2e1f0;

  final w = Uint32List(80);
  for (var offset = 0; offset < paddedLength; offset += 64) {
    for (var t = 0; t < 16; t++) {
      w[t] = bd.getUint32(offset + t * 4, Endian.big);
    }
    for (var t = 16; t < 80; t++) {
      w[t] = _rotl32(w[t - 3] ^ w[t - 8] ^ w[t - 14] ^ w[t - 16], 1);
    }
    var a = h0;
    var b = h1;
    var c = h2;
    var d = h3;
    var e = h4;
    for (var t = 0; t < 80; t++) {
      final int f;
      final int k;
      if (t < 20) {
        f = (b & c) | ((~b & _mask32) & d);
        k = 0x5a827999;
      } else if (t < 40) {
        f = b ^ c ^ d;
        k = 0x6ed9eba1;
      } else if (t < 60) {
        f = (b & c) | (b & d) | (c & d);
        k = 0x8f1bbcdc;
      } else {
        f = b ^ c ^ d;
        k = 0xca62c1d6;
      }
      final temp = (_rotl32(a, 5) + f + e + k + w[t]) & _mask32;
      e = d;
      d = c;
      c = _rotl32(b, 30);
      b = a;
      a = temp;
    }
    h0 = (h0 + a) & _mask32;
    h1 = (h1 + b) & _mask32;
    h2 = (h2 + c) & _mask32;
    h3 = (h3 + d) & _mask32;
    h4 = (h4 + e) & _mask32;
  }

  final out = Uint8List(20);
  final outBd = ByteData.sublistView(out);
  outBd
    ..setUint32(0, h0, Endian.big)
    ..setUint32(4, h1, Endian.big)
    ..setUint32(8, h2, Endian.big)
    ..setUint32(12, h3, Endian.big)
    ..setUint32(16, h4, Endian.big);
  return out;
}

({int hi, int lo}) _add64(({int hi, int lo}) a, ({int hi, int lo}) b) {
  final loSum = (a.lo & _mask32) + (b.lo & _mask32);
  final carry = (loSum >>> 32) & 1;
  final hiSum = ((a.hi & _mask32) + (b.hi & _mask32) + carry) & _mask32;
  return (hi: hiSum, lo: loSum & _mask32);
}

({int hi, int lo}) _rotr64(({int hi, int lo}) v, int shift) {
  final s = shift & 63;
  if (s == 0) return v;
  final hi = v.hi & _mask32;
  final lo = v.lo & _mask32;
  if (s < 32) {
    return (
      hi: ((hi >>> s) | (lo << (32 - s))) & _mask32,
      lo: ((lo >>> s) | (hi << (32 - s))) & _mask32,
    );
  }
  final r = s - 32;
  return (
    hi: ((lo >>> r) | (hi << (32 - r))) & _mask32,
    lo: ((hi >>> r) | (lo << (32 - r))) & _mask32,
  );
}

({int hi, int lo}) _shr64(({int hi, int lo}) v, int shift) {
  final hi = v.hi & _mask32;
  final lo = v.lo & _mask32;
  if (shift < 32) {
    return (
      hi: hi >>> shift,
      lo: ((lo >>> shift) | (hi << (32 - shift))) & _mask32,
    );
  }
  return (hi: 0, lo: hi >>> (shift - 32));
}

({int hi, int lo}) _xor3_64(
  ({int hi, int lo}) a,
  ({int hi, int lo}) b,
  ({int hi, int lo}) c,
) =>
    (hi: (a.hi ^ b.hi ^ c.hi) & _mask32, lo: (a.lo ^ b.lo ^ c.lo) & _mask32);

/// Computes the synchronous FIPS 180-4 SHA-512 digest of [data] using pure
/// 32-bit half-word arithmetic so it behaves identically across all targets.
Uint8List sha512Digest(Uint8List data) {
  final bitLength = BigInt.from(data.length) * BigInt.from(8);
  final paddedLength = ((data.length + 17 + 127) ~/ 128) * 128;
  final padded = Uint8List(paddedLength)..setAll(0, data);
  padded[data.length] = 0x80;
  final highLen = ((bitLength >> 64) & _bigMask64);
  final lowLen = bitLength & _bigMask64;
  final bd = ByteData.sublistView(padded);
  bd.setUint32(paddedLength - 16,
      ((highLen >> 32) & BigInt.from(_mask32)).toInt(), Endian.big);
  bd.setUint32(
      paddedLength - 12, (highLen & BigInt.from(_mask32)).toInt(), Endian.big);
  bd.setUint32(paddedLength - 8,
      ((lowLen >> 32) & BigInt.from(_mask32)).toInt(), Endian.big);
  bd.setUint32(
      paddedLength - 4, (lowLen & BigInt.from(_mask32)).toInt(), Endian.big);

  final h = List<({int hi, int lo})>.from(_sha512InitialHash);
  final kTable = _sha512RoundConstants;
  final w = List<({int hi, int lo})>.filled(80, (hi: 0, lo: 0));

  for (var offset = 0; offset < paddedLength; offset += 128) {
    for (var t = 0; t < 16; t++) {
      w[t] = (
        hi: bd.getUint32(offset + t * 8, Endian.big),
        lo: bd.getUint32(offset + t * 8 + 4, Endian.big),
      );
    }
    for (var t = 16; t < 80; t++) {
      final s0 = _xor3_64(
        _rotr64(w[t - 15], 1),
        _rotr64(w[t - 15], 8),
        _shr64(w[t - 15], 7),
      );
      final s1 = _xor3_64(
        _rotr64(w[t - 2], 19),
        _rotr64(w[t - 2], 61),
        _shr64(w[t - 2], 6),
      );
      w[t] = _add64(_add64(w[t - 16], s0), _add64(w[t - 7], s1));
    }

    var a = h[0];
    var b = h[1];
    var c = h[2];
    var d = h[3];
    var e = h[4];
    var f = h[5];
    var g = h[6];
    var hh = h[7];

    for (var t = 0; t < 80; t++) {
      final sum1 = _xor3_64(_rotr64(e, 14), _rotr64(e, 18), _rotr64(e, 41));
      final ch = (
        hi: ((e.hi & f.hi) ^ ((~e.hi & _mask32) & g.hi)) & _mask32,
        lo: ((e.lo & f.lo) ^ ((~e.lo & _mask32) & g.lo)) & _mask32,
      );
      final temp1 = _add64(
        _add64(_add64(hh, sum1), _add64(ch, kTable[t])),
        w[t],
      );
      final sum0 = _xor3_64(_rotr64(a, 28), _rotr64(a, 34), _rotr64(a, 39));
      final maj = (
        hi: ((a.hi & b.hi) ^ (a.hi & c.hi) ^ (b.hi & c.hi)) & _mask32,
        lo: ((a.lo & b.lo) ^ (a.lo & c.lo) ^ (b.lo & c.lo)) & _mask32,
      );
      final temp2 = _add64(sum0, maj);

      hh = g;
      g = f;
      f = e;
      e = _add64(d, temp1);
      d = c;
      c = b;
      b = a;
      a = _add64(temp1, temp2);
    }

    h[0] = _add64(h[0], a);
    h[1] = _add64(h[1], b);
    h[2] = _add64(h[2], c);
    h[3] = _add64(h[3], d);
    h[4] = _add64(h[4], e);
    h[5] = _add64(h[5], f);
    h[6] = _add64(h[6], g);
    h[7] = _add64(h[7], hh);
  }

  final out = Uint8List(64);
  final outBd = ByteData.sublistView(out);
  for (var i = 0; i < 8; i++) {
    outBd.setUint32(i * 8, h[i].hi, Endian.big);
    outBd.setUint32(i * 8 + 4, h[i].lo, Endian.big);
  }
  return out;
}
