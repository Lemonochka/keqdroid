import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

class LocalTlsCert {
  LocalTlsCert._({
    required this.rootCaPemBytes,
    required this.serverChainPemBytes,
    required this.serverKeyPemBytes,
  });

  final Uint8List rootCaPemBytes;
  final Uint8List serverChainPemBytes;
  final Uint8List serverKeyPemBytes;

  static final LocalTlsCert instance = _generate();

  static bool _installedInDefaultContext = false;

  void trustInDefaultContext() {
    if (_installedInDefaultContext) return;
    try {
      SecurityContext.defaultContext.setTrustedCertificatesBytes(
        rootCaPemBytes,
      );
    } on TlsException {
      // сертификат уже добавлен в defaultContext этого изолята
    }
    _installedInDefaultContext = true;
  }

  SecurityContext createServerContext() => SecurityContext()
    ..useCertificateChainBytes(serverChainPemBytes)
    ..usePrivateKeyBytes(serverKeyPemBytes);

  // macOS SecPolicyCreateSSL требует отдельный CA, лист с EKU serverAuth и срок <= 825 дней
  static LocalTlsCert _generate({DateTime? now}) {
    final clock = (now ?? DateTime.now()).toUtc();
    final notBefore = clock.subtract(const Duration(days: 1));
    final notAfter = clock.add(const Duration(days: 30));

    final caNBytes = _hexToBytes(_caModHex);
    final caN = _bytesToBigInt(caNBytes);
    final caD = _bytesToBigInt(_hexToBytes(_caDHex));
    final leafNBytes = _hexToBytes(_leafModHex);

    final caPubDer = _rsaPublicKeyDer(caNBytes);
    final leafPubDer = _rsaPublicKeyDer(leafNBytes);
    final caSki = Uint8List.fromList(sha1.convert(caPubDer).bytes);
    final leafSki = Uint8List.fromList(sha1.convert(leafPubDer).bytes);

    final caName = _cnName('keqdroid Test Root CA');
    final leafName = _cnName('localhost');
    final validity = _seq([_asn1Time(notBefore), _asn1Time(notAfter)]);

    final caTbs = _seq([
      _tlv(0xa0, const [0x02, 0x01, 0x02]),
      _derPositiveInt(const [0x01]),
      _sha256WithRsaAlgId,
      caName,
      validity,
      caName,
      _spki(caPubDer),
      _tlv(
        0xa3,
        _seq([
          _ext(
            const [0x55, 0x1d, 0x13],
            critical: true,
            value: const [0x30, 0x03, 0x01, 0x01, 0xff],
          ),
          _ext(
            const [0x55, 0x1d, 0x0f],
            critical: true,
            value: const [0x03, 0x02, 0x01, 0x06],
          ),
          _ext(const [0x55, 0x1d, 0x0e], value: _tlv(0x04, caSki)),
          _ext(const [0x55, 0x1d, 0x23], value: _seq([_tlv(0x80, caSki)])),
        ]),
      ),
    ]);

    final leafTbs = _seq([
      _tlv(0xa0, const [0x02, 0x01, 0x02]),
      _derPositiveInt(const [0x02]),
      _sha256WithRsaAlgId,
      caName,
      validity,
      leafName,
      _spki(leafPubDer),
      _tlv(
        0xa3,
        _seq([
          _ext(
            const [0x55, 0x1d, 0x13],
            critical: true,
            value: const [0x30, 0x00],
          ),
          _ext(
            const [0x55, 0x1d, 0x0f],
            critical: true,
            value: const [0x03, 0x02, 0x05, 0xa0],
          ),
          _ext(
            const [0x55, 0x1d, 0x25],
            value: _seq([
              _tlv(0x06, const [
                0x2b,
                0x06,
                0x01,
                0x05,
                0x05,
                0x07,
                0x03,
                0x01,
              ]),
            ]),
          ),
          _ext(
            const [0x55, 0x1d, 0x11],
            value: _seq([
              _tlv(0x82, ascii.encode('localhost')),
              _tlv(0x87, const [127, 0, 0, 1]),
            ]),
          ),
          _ext(const [0x55, 0x1d, 0x0e], value: _tlv(0x04, leafSki)),
          _ext(const [0x55, 0x1d, 0x23], value: _seq([_tlv(0x80, caSki)])),
        ]),
      ),
    ]);

    final caCertDer = _signCert(caTbs, caD, caN);
    final leafCertDer = _signCert(leafTbs, caD, caN);

    final rootPem = _toPem('CERTIFICATE', caCertDer);
    final leafPem = _toPem('CERTIFICATE', leafCertDer);
    final keyPem = _toPem('RSA PRIVATE KEY', base64.decode(_leafPkcs1Base64));

    return LocalTlsCert._(
      rootCaPemBytes: Uint8List.fromList(utf8.encode(rootPem)),
      serverChainPemBytes: Uint8List.fromList(
        utf8.encode('$leafPem\n$rootPem'),
      ),
      serverKeyPemBytes: Uint8List.fromList(utf8.encode(keyPem)),
    );
  }

  static const _sha256WithRsaAlgId = <int>[
    0x30,
    0x0d,
    0x06,
    0x09,
    0x2a,
    0x86,
    0x48,
    0x86,
    0xf7,
    0x0d,
    0x01,
    0x01,
    0x0b,
    0x05,
    0x00,
  ];

  static const _rsaEncryptionAlgId = <int>[
    0x30,
    0x0d,
    0x06,
    0x09,
    0x2a,
    0x86,
    0x48,
    0x86,
    0xf7,
    0x0d,
    0x01,
    0x01,
    0x01,
    0x05,
    0x00,
  ];

  static const _sha256DigestInfoPrefix = <int>[
    0x30,
    0x31,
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
    0x01,
    0x05,
    0x00,
    0x04,
    0x20,
  ];

  static Uint8List _signCert(Uint8List tbs, BigInt d, BigInt n) {
    final digest = sha256.convert(tbs).bytes;
    final tLen = _sha256DigestInfoPrefix.length + digest.length;
    final em = Uint8List(256);
    em[0] = 0x00;
    em[1] = 0x01;
    final psEnd = 256 - tLen - 1;
    em.fillRange(2, psEnd, 0xff);
    em[psEnd] = 0x00;
    em.setRange(
      psEnd + 1,
      psEnd + 1 + _sha256DigestInfoPrefix.length,
      _sha256DigestInfoPrefix,
    );
    em.setRange(256 - digest.length, 256, digest);

    final sig = _bytesToBigInt(em).modPow(d, n);
    final sigBytes = _bigIntToFixedBytes(sig, 256);
    return _seq([
      tbs,
      _sha256WithRsaAlgId,
      _tlv(0x03, [0x00, ...sigBytes]),
    ]);
  }

  static Uint8List _rsaPublicKeyDer(Uint8List modulus) => _seq([
    _derPositiveInt(modulus),
    _derPositiveInt(const [0x01, 0x00, 0x01]),
  ]);

  static Uint8List _spki(Uint8List rsaPubKeyDer) => _seq([
    _rsaEncryptionAlgId,
    _tlv(0x03, [0x00, ...rsaPubKeyDer]),
  ]);

  static Uint8List _cnName(String cn) => _seq([
    _tlv(
      0x31,
      _seq([
        _tlv(0x06, const [0x55, 0x04, 0x03]),
        _tlv(0x0c, utf8.encode(cn)),
      ]),
    ),
  ]);

  static Uint8List _ext(
    List<int> oid, {
    bool critical = false,
    required List<int> value,
  }) => _seq([
    _tlv(0x06, oid),
    if (critical) const [0x01, 0x01, 0xff],
    _tlv(0x04, value),
  ]);

  static Uint8List _asn1Time(DateTime utc) {
    String two(int v) => v.toString().padLeft(2, '0');
    final tail =
        '${two(utc.month)}${two(utc.day)}'
        '${two(utc.hour)}${two(utc.minute)}${two(utc.second)}Z';
    if (utc.year < 2050) {
      return _tlv(0x17, ascii.encode('${two(utc.year % 100)}$tail'));
    }
    return _tlv(0x18, ascii.encode('${utc.year}$tail'));
  }

  static Uint8List _derPositiveInt(List<int> raw) {
    var i = 0;
    while (i < raw.length - 1 && raw[i] == 0) {
      i++;
    }
    final slice = raw.sublist(i);
    if ((slice[0] & 0x80) != 0) {
      return _tlv(0x02, [0x00, ...slice]);
    }
    return _tlv(0x02, slice);
  }

  static Uint8List _seq(List<List<int>> parts) {
    final builder = BytesBuilder(copy: false);
    for (final p in parts) {
      builder.add(p);
    }
    return _tlv(0x30, builder.takeBytes());
  }

  static Uint8List _tlv(int tag, List<int> body) {
    final len = body.length;
    final builder = BytesBuilder(copy: false)..addByte(tag);
    if (len < 128) {
      builder.addByte(len);
    } else {
      final stack = <int>[];
      var v = len;
      while (v > 0) {
        stack.add(v & 0xff);
        v >>= 8;
      }
      builder.addByte(0x80 | stack.length);
      for (var i = stack.length - 1; i >= 0; i--) {
        builder.addByte(stack[i]);
      }
    }
    builder.add(body);
    return builder.takeBytes();
  }

  static String _toPem(String label, List<int> der) {
    final b64 = base64.encode(der);
    final buf = StringBuffer('-----BEGIN $label-----\n');
    for (var i = 0; i < b64.length; i += 64) {
      final end = (i + 64 < b64.length) ? i + 64 : b64.length;
      buf.writeln(b64.substring(i, end));
    }
    buf.write('-----END $label-----');
    return buf.toString();
  }

  static Uint8List _hexToBytes(String hex) {
    final out = Uint8List(hex.length ~/ 2);
    for (var i = 0; i < out.length; i++) {
      out[i] = int.parse(hex.substring(i * 2, i * 2 + 2), radix: 16);
    }
    return out;
  }

  static BigInt _bytesToBigInt(Uint8List bytes) {
    var acc = BigInt.zero;
    for (final b in bytes) {
      acc = (acc << 8) | BigInt.from(b);
    }
    return acc;
  }

  static Uint8List _bigIntToFixedBytes(BigInt value, int length) {
    final out = Uint8List(length);
    var v = value;
    final mask = BigInt.from(0xff);
    for (var i = length - 1; i >= 0; i--) {
      out[i] = (v & mask).toInt();
      v >>= 8;
    }
    return out;
  }

  static const _caModHex =
      'b6c3e4f1393ea55fbbcb1ddce828d19f318099a453479e19a850786203ff1099'
      'ef4d17607876f6769d8782164f3c4819f57623a4125b447f16c649ee75732437'
      '92d1e830aa391c8e55721f6e4769f8c73a51787cf1e0653c1ceb8a24e865011e'
      '2a1bc33a665694763dfc013a3f9932397c299a09dfe5e7d0dd7c38bdcc9755fc'
      'a13cb778886beb778652bcbbb973ff2eed29aa401afa731b04c965d15f8d08dd'
      '0b3fd131e1a9f29429572c8a043091b013878322158514f7775d3d42eb499000'
      '85fe9ef10b5051ee312fe653c0f0541479c1d82bbdff4ecddf5d5bee60f41cf5'
      'ce8c52048d12b3756d02027226373cc14aeef7155a096b963fd6b8d8e1d0d201';

  static const _caDHex =
      '6d8cc047434be4ae9c8f24884c746329ebef2ca90dee28bb326381b526b615ca'
      '5f613338f51c41a159cd66d15e8f409ca6c0389ed90df1e1c7d1f570c4dfce7e'
      'ad37bad8a8bff0f8f408a30464340615cd441657b6580df659536a0bb36d0f9d'
      '781a0a0c9059274634e3400d1d2003b5e751bc6e5cd19f01583164858803d25a'
      'c6dce3b5b17a70e0ef77ec04a7bd827c3713c333b0c7ded9f841b33be82579cb'
      '55d7ab3752e0537da24a82eafe1f65a30b8520a182336d78838bcbf767234a74'
      '3c0e3ef4ef18f53c9fefeb98a50fc56375e06b329aa8b291bdf4588f2fc7c92d'
      '4ecbdda41a5fd50226b0e4cea74c9b604ea86ac464f1a1bd0c298c18440770bd';

  static const _leafModHex =
      'b0cfec0e6e1eecbe6b90b41549c0480ac9b34f42378429bdcce3d96a518e1f8b'
      '3ac9c7b3961b951f843062a651a8427e6988d9b7cdf861d740278789d2b6de47'
      'ed8746c9bbcf9c5b47a0a953e73dac434587db3330d0759943f4c55b9c81ec3f'
      'ddc919b538b0a44dc0e4670c3290a0df24c7d4f16778b933dc69d5c2639b987a'
      '7bf007b2c79ddff9648fb3603aacb7f5c7b70007854316b8570b3695aa13189f'
      '986eb985480eafa02f0880b97d2abab2dc83b9d9b78c8596e61b471cd0248b2a'
      'd9868623682a388424272392dcf40c6869a31f45c467802823e0f05442ec25a3'
      'd411374b31918affef3eff4fd30cea07f87ed916fd634a836c16215a666c12cd';

  static const _leafPkcs1Base64 =
      'MIIEowIBAAKCAQEAsM/sDm4e7L5rkLQVScBICsmzT0I3hCm9zOPZalGOH4s6ycezlhuV'
      'H4QwYqZRqEJ+aYjZt834YddAJ4eJ0rbeR+2HRsm7z5xbR6CpU+c9rENFh9szMNB1mUP0'
      'xVucgew/3ckZtTiwpE3A5GcMMpCg3yTH1PFneLkz3GnVwmObmHp78Aeyx53f+WSPs2A6'
      'rLf1x7cAB4VDFrhXCzaVqhMYn5huuYVIDq+gLwiAuX0qurLcg7nZt4yFluYbRxzQJIsq'
      '2YaGI2gqOIQkJyOS3PQMaGmjH0XEZ4AoI+DwVELsJaPUETdLMZGK/+8+/0/TDOoH+H7Z'
      'Fv1jSoNsFiFaZmwSzQIDAQABAoIBABlB+oStMnm7Uf5f21KnxyLTYWwHF4sns1dbjSlk'
      '8RqMdx9wCbV9xzWzWn4dKDkTFp/YztE0+TBw4VdEQ2n4eZRo2BRCqTOlMFzxFH9J30OG'
      'cJ5Rr+RfQw1b6dFvntHof88c9TEwIfu2p8F4/wMSKgj2Zh2DRra2LjRkYgbc19NWHvGd'
      'PbnH7xCIg5Hgm2vYTtDMuF4y25KE9pVZULJOr2859zwPZN802nD5SqSWdVcbJQ0yxDNL'
      'VJQQ7PzbAc+BWU3sKV57wp0/iOWuoKwzLzmtC2r0fc8ZnBxud4ndny8751/Y02ksRdaQ'
      'LASGd2Nhb7BhJu+O7wyNijGZj9S1avkCgYEA54y51P4Y3fen3JHMH8byxOKwqVCb3+De'
      'xkyPuN2CIrlq1SZJXcsXLmL+8a705q7Y4WL0IXuoyfNw5lhJXaOc8RMBw3bxnwDn3a23'
      'q/DqS+sx1VGxYP1GVIdEnxQo1HRvsXDUObTGVO8R3m0YC6xd2qYLZfO7EONoyUeCD+PQ'
      'BjMCgYEAw3uGwtonhVt+Wewkcu9LKVE2buqrNlPcDQtwLA3TzDp4dO7EOs4Fcx1CECpiz'
      'kH7AkhtTcCiDgRTb0rQM9Dau/Si294lBuWEl0WI0qoWPJwqKApJf3tOB0q5obBm2PC5A'
      '2fjOa8d0aI6cTt3tnt8nbaeWEQTfckJR3HuRxywgv8CgYEAq+Hp/LMWsIbrw68y8I/Vn'
      'NOOQlGFNB6QIHGq6pb7yF0NceZ25bohnhx8ldnDEA7RDhZPlR9ff3JH56W36FvQ35+1W'
      'mzMFbUtaYBP7MHsmqifmHOJEa9RauPyy4fCe1tnojdYQvHvnBLPl+YxyFCOZwWFRowz2'
      '+iD245KfRMmU8MCgYBsUpsOhoy33Uda1PwtpGRl9NbRB8DwTe/2WoxCHTdsSEpPoa+jV'
      'l62t1PQWWx/Fxjc3v2SxFgIpGUHmtFcpTNQS/OjGqox9CVRHfr/objIxVCm92xa9Bz89'
      'W+AJZwYQuyC8qJ7aIqBjAAOlwFzYWJgkr2T88VJQomdyYhcZ414SQKBgGesi2ihwnRTV'
      'D6vQhxewnFMirLDbABGzgBe8vcAdeolT2vTcUCiESQZ9ta4mSVG8l1aQ/vvE0zKaGfqA'
      'mt/j2yDWIhgrJaWKDDb+U/ZTDux8KUKtsiDXrlE42B33D8OHiw0wYAzk3LZkurfy2agA'
      'AA1dHDmsO7hCffLB7kHy5+t';
}
