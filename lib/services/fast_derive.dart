import 'dart:typed_data';

import 'package:crypto/crypto.dart';

/// Derives many public child keys of one parent (BIP32, secp256k1) quickly.
/// The bip32 package needs a large part of a second for each one in a browser,
/// too long for a search over dozens of addresses.
///
/// Only for finding coins: works with public keys alone, and an address is
/// derived by the bip32 package as well before it is shown, paid or signed for.
class FastDerive {
  static final BigInt _p =
      BigInt.parse('fffffffffffffffffffffffffffffffffffffffffffffffffffffffefffffc2f', radix: 16);
  static final BigInt _n =
      BigInt.parse('fffffffffffffffffffffffffffffffebaaedce6af48a03bbfd25e8cd0364141', radix: 16);
  static final _Point _g = _Point(
    BigInt.parse('79be667ef9dcbbac55a06295ce870b07029bfcdb2dce28d959f2815b16f81798', radix: 16),
    BigInt.parse('483ada7726a3c4655da4fbfc0e1108a8fd17b448a68554199c47d08ffb10d4b8', radix: 16),
    BigInt.one,
  );

  final Uint8List _parent;
  final Hmac _hmac;
  final _Point _parentPoint;

  /// [publicKey] in compressed form.
  FastDerive(List<int> publicKey, List<int> chainCode)
      : _parent = Uint8List.fromList(publicKey),
        _hmac = Hmac(sha512, chainCode),
        _parentPoint = _decompress(publicKey);

  /// The compressed public key of the (not hardened) child [index].
  Uint8List child(int index) {
    final data = Uint8List(37)..setAll(0, _parent);
    ByteData.sublistView(data).setUint32(33, index);
    final digest = _hmac.convert(data).bytes;
    final tweak = _toInt(digest.sublist(0, 32));
    if (tweak >= _n) throw StateError('no such child key');
    final point = _addAffine(_timesG(tweak), _parentPoint);
    if (point == null) throw StateError('no such child key');
    final zi = point.z.modInverse(_p);
    final zi2 = zi * zi % _p;
    final x = point.x * zi2 % _p, y = point.y * zi2 % _p * zi % _p;
    return Uint8List.fromList([y.isOdd ? 3 : 2, ..._toBytes(x)]);
  }

  // table[i][j-1] = j * 16^i * G, in plain coordinates (z = 1).
  static final List<List<_Point>> _table = _makeTable();

  static List<List<_Point>> _makeTable() {
    final rows = <List<_Point>>[];
    var base = _g;
    for (var i = 0; i < 64; i++) {
      final jac = <_Point>[base];
      for (var j = 2; j <= 16; j++) {
        jac.add(j == 2 ? _double(base) : _addAffine(jac.last, base)!);
      }
      final plain = _normalize(jac);
      rows.add(plain.sublist(0, 15));
      base = plain[15];
    }
    return rows;
  }

  static _Point? _timesG(BigInt k) {
    _Point? sum;
    final bytes = _toBytes(k);
    for (var i = 0; i < 64; i++) {
      final byte = bytes[31 - (i >> 1)];
      final digit = i.isEven ? byte & 15 : byte >> 4;
      if (digit != 0) sum = _addAffine(sum, _table[i][digit - 1]);
    }
    return sum;
  }

  static _Point _double(_Point a) {
    final yy = a.y * a.y % _p;
    final s = a.x * yy * BigInt.from(4) % _p;
    final m = a.x * a.x * BigInt.from(3) % _p;
    final x = (m * m - s * BigInt.two) % _p;
    return _Point(x, (m * (s - x) - yy * yy * BigInt.from(8)) % _p, a.y * a.z * BigInt.two % _p);
  }

  /// [b] must have z = 1. Null is the point at infinity.
  static _Point? _addAffine(_Point? a, _Point b) {
    if (a == null) return b;
    final zz = a.z * a.z % _p;
    final h = (b.x * zz - a.x) % _p;
    final r = (b.y * zz % _p * a.z - a.y) % _p;
    if (h == BigInt.zero) return r == BigInt.zero ? _double(a) : null;
    final hh = h * h % _p;
    final hhh = hh * h % _p;
    final v = a.x * hh % _p;
    final x = (r * r - hhh - v * BigInt.two) % _p;
    return _Point(x, (r * (v - x) - a.y * hhh) % _p, a.z * h % _p);
  }

  /// All to z = 1 with a single inversion.
  static List<_Point> _normalize(List<_Point> points) {
    final before = <BigInt>[];
    var product = BigInt.one;
    for (final q in points) {
      before.add(product);
      product = product * q.z % _p;
    }
    var inverse = product.modInverse(_p);
    final out = List<_Point>.filled(points.length, _g);
    for (var i = points.length - 1; i >= 0; i--) {
      final zi = inverse * before[i] % _p;
      inverse = inverse * points[i].z % _p;
      final zi2 = zi * zi % _p;
      out[i] = _Point(points[i].x * zi2 % _p, points[i].y * zi2 % _p * zi % _p, BigInt.one);
    }
    return out;
  }

  static _Point _decompress(List<int> key) {
    if (key.length != 33 || (key[0] != 2 && key[0] != 3)) throw ArgumentError('not a compressed key');
    final x = _toInt(key.sublist(1));
    final yy = (x * x * x + BigInt.from(7)) % _p;
    var y = yy.modPow((_p + BigInt.one) >> 2, _p);
    if (y * y % _p != yy) throw ArgumentError('not a point of the curve');
    if (y.isOdd != (key[0] == 3)) y = _p - y;
    return _Point(x, y, BigInt.one);
  }

  static const String _hex = '0123456789abcdef';

  static BigInt _toInt(List<int> bytes) =>
      BigInt.parse([for (final b in bytes) '${_hex[b >> 4]}${_hex[b & 15]}'].join(), radix: 16);

  static Uint8List _toBytes(BigInt v) {
    final s = v.toRadixString(16).padLeft(64, '0');
    return Uint8List.fromList(
        [for (var i = 0; i < 64; i += 2) int.parse(s.substring(i, i + 2), radix: 16)]);
  }
}

class _Point {
  final BigInt x, y, z;
  const _Point(this.x, this.y, this.z);
}
