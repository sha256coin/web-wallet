import 'dart:typed_data';

import 'package:pointycastle/export.dart';

final ECDomainParameters _curve = ECCurve_secp256k1();
final BigInt _halfOrder = _curve.n >> 1;

/// Signs [hash] with [privateKey]: RFC 6979, low s, 64 bytes (r, then s).
///
/// The same signature as bip32's sign(), which fails for about one in 20,000:
/// it does not pad an r or s that starts with two or more zero bytes.
Uint8List ecdsaSign(Uint8List hash, Uint8List privateKey) {
  final signer = ECDSASigner(null, HMac(SHA256Digest(), 64))
    ..init(true, PrivateKeyParameter<ECPrivateKey>(ECPrivateKey(_toBigInt(privateKey), _curve)));
  final signature = signer.generateSignature(hash) as ECSignature;
  final s = signature.s > _halfOrder ? _curve.n - signature.s : signature.s;
  return Uint8List(64)
    ..setRange(0, 32, _to32Bytes(signature.r))
    ..setRange(32, 64, _to32Bytes(s));
}

BigInt _toBigInt(Uint8List bytes) {
  var result = BigInt.zero;
  for (final b in bytes) {
    result = (result << 8) | BigInt.from(b);
  }
  return result;
}

Uint8List _to32Bytes(BigInt number) {
  final result = Uint8List(32);
  for (var i = 31; i >= 0; i--) {
    result[i] = (number & BigInt.from(0xff)).toInt();
    number >>= 8;
  }
  return result;
}
