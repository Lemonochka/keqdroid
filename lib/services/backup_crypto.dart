import 'dart:convert';
import 'dart:io' show gzip;
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as hashes;
import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;

import '../core/app_logger.dart';

class BackupKeyUnavailable implements Exception {
  const BackupKeyUnavailable();

  @override
  String toString() =>
      'This backup was made by a keqdroid release, and this build does not '
      'carry the release backup key';
}

// файл: KEQB, версия, номер ключа, соль 16 байт, в v2 длина блока 4 байта, затем nonce 12, шифротекст и тег 16
class BackupCrypto {
  BackupCrypto._();

  static Future<Uint8List> sealForRouter(
    List<int> plain,
    String password,
  ) async {
    if (password.trim().runes.length < 12) {
      throw ArgumentError('Router password is too short');
    }
    if (plain.length > 16 << 20) throw const FormatException('File too large');
    return Isolate.run(() async {
      final random = Random.secure();
      final header = Uint8List.fromList([
        ...ascii.encode('KQR1'),
        for (var i = 0; i < 16; i++) random.nextInt(256),
      ]);
      final key =
          await Pbkdf2(
            macAlgorithm: Hmac.sha256(),
            iterations: 600000,
            bits: 256,
          ).deriveKey(
            secretKey: SecretKey(utf8.encode(password)),
            nonce: header.sublist(4),
          );
      try {
        final box = await _aes.encrypt(plain, secretKey: key, aad: header);
        return (BytesBuilder(copy: false)
              ..add(header)
              ..add(box.concatenation()))
            .takeBytes();
      } finally {
        key.destroy();
      }
    });
  }

  static const keyDev = 0;
  static const keyRelease = 1;
  static const keyTransfer = 2;
  static const maxUncompressedBytes = 64 * 1024 * 1024;

  static const _magic = [0x4B, 0x45, 0x51, 0x42];
  static const _versionV1 = 1;
  static const _versionV2 = 2;
  static const _saltLength = 16;
  static const _headerLengthV1 = 4 + 1 + 1 + _saltLength;
  static const _headerLengthV2 = _headerLengthV1 + 4;
  static const _nonceLength = 12;
  static const _macLength = 16;

  static final _aes = AesGcm.with256bits();
  static final _hkdf = Hkdf(hmac: Hmac.sha256(), outputLength: 32);
  static final _info = utf8.encode('keqdroid backup v1');

  static bool isSealed(List<int> bytes) {
    if (bytes.length < _headerLengthV1 + _nonceLength + _macLength) {
      return false;
    }
    for (var i = 0; i < _magic.length; i++) {
      if (bytes[i] != _magic[i]) return false;
    }
    return true;
  }

  static Future<Uint8List> seal(
    List<int> plain, {
    required int keyId,
    required List<int> key,
  }) async {
    final random = Random.secure();
    final salt = List<int>.generate(_saltLength, (_) => random.nextInt(256));
    final compressed = gzip.encode(plain);
    final boxLen = _nonceLength + compressed.length + _macLength;
    final header = Uint8List(_headerLengthV2);
    header.setRange(0, 4, _magic);
    header[4] = _versionV2;
    header[5] = keyId;
    header.setRange(6, 22, salt);
    ByteData.sublistView(header, 22, 26).setUint32(0, boxLen, Endian.big);
    final box = await _aes.encrypt(
      compressed,
      secretKey: await _fileKey(key, salt),
      aad: header,
    );
    final boxBytes = box.concatenation();
    final out = Uint8List(_headerLengthV2 + boxBytes.length);
    out.setRange(0, _headerLengthV2, header);
    out.setRange(_headerLengthV2, out.length, boxBytes);
    return out;
  }

  @visibleForTesting
  static Future<Uint8List> sealV1ForTesting(
    List<int> plain, {
    required int keyId,
    required List<int> key,
  }) async {
    final random = Random.secure();
    final salt = List<int>.generate(_saltLength, (_) => random.nextInt(256));
    final header = [..._magic, _versionV1, keyId, ...salt];
    final box = await _aes.encrypt(
      gzip.encode(plain),
      secretKey: await _fileKey(key, salt),
      aad: header,
    );
    return Uint8List.fromList([...header, ...box.concatenation()]);
  }

  static Future<Uint8List> open(
    List<int> sealed, {
    required List<int> Function(int keyId) keyFor,
    int maxBytes = maxUncompressedBytes,
  }) async {
    if (!isSealed(sealed)) {
      throw const FormatException('Not an encrypted keqdroid backup');
    }
    final bytes = sealed is Uint8List ? sealed : Uint8List.fromList(sealed);
    final version = bytes[4];
    late final Uint8List header;
    late final Uint8List boxBytes;
    if (version == _versionV1) {
      header = Uint8List.sublistView(bytes, 0, _headerLengthV1);
      boxBytes = Uint8List.sublistView(bytes, _headerLengthV1);
    } else if (version == _versionV2) {
      if (bytes.length < _headerLengthV2 + _nonceLength + _macLength) {
        throw const FormatException('Truncated encrypted keqdroid backup');
      }
      final boxLen = ByteData.sublistView(
        bytes,
        22,
        26,
      ).getUint32(0, Endian.big);
      if (boxLen < _nonceLength + _macLength ||
          bytes.length < _headerLengthV2 + boxLen) {
        throw const FormatException('Truncated encrypted keqdroid backup');
      }
      if (bytes.length > _headerLengthV2 + boxLen) {
        AppLogger.instance.warn(
          'Encrypted backup has ${bytes.length - (_headerLengthV2 + boxLen)} '
          'bytes after the sealed payload; ignored as a leftover of an overwritten file',
        );
      }
      header = Uint8List.sublistView(bytes, 0, _headerLengthV2);
      boxBytes = Uint8List.sublistView(
        bytes,
        _headerLengthV2,
        _headerLengthV2 + boxLen,
      );
    } else {
      throw FormatException('Unsupported encrypted backup version: $version');
    }
    final key = keyFor(bytes[5]);
    final box = SecretBox.fromConcatenation(
      boxBytes,
      nonceLength: _nonceLength,
      macLength: _macLength,
    );
    final List<int> clear;
    try {
      clear = await _aes.decrypt(
        box,
        secretKey: await _fileKey(key, header.sublist(6, 22)),
        aad: header,
      );
    } on SecretBoxAuthenticationError {
      throw const FormatException(
        'The backup is damaged or encrypted with a different key',
      );
    }
    final out = _BoundedBufferSink(maxBytes);
    final sink = gzip.decoder.startChunkedConversion(out);
    const sliceSize = 64 * 1024;
    for (var offset = 0; offset < clear.length; offset += sliceSize) {
      final end = offset + sliceSize < clear.length
          ? offset + sliceSize
          : clear.length;
      sink.addSlice(clear, offset, end, false);
    }
    sink.close();
    return out.takeBytes();
  }

  // своя соль на каждый файл: nonce GCM случайный, а файлов с одним ключом у всех пользователей много
  static Future<SecretKey> _fileKey(List<int> key, List<int> salt) =>
      _hkdf.deriveKey(secretKey: SecretKey(key), nonce: salt, info: _info);
}

// ключ выпуска собирается из двух половин, которые сборка берёт из secrets/backup_key.json (вне git), ключ = A xor B
class BackupKeys {
  BackupKeys._();

  static const _a = <int>[
    int.fromEnvironment('KEQ_BK_A0'),
    int.fromEnvironment('KEQ_BK_A1'),
    int.fromEnvironment('KEQ_BK_A2'),
    int.fromEnvironment('KEQ_BK_A3'),
    int.fromEnvironment('KEQ_BK_A4'),
    int.fromEnvironment('KEQ_BK_A5'),
    int.fromEnvironment('KEQ_BK_A6'),
    int.fromEnvironment('KEQ_BK_A7'),
  ];
  static const _b = <int>[
    int.fromEnvironment('KEQ_BK_B0'),
    int.fromEnvironment('KEQ_BK_B1'),
    int.fromEnvironment('KEQ_BK_B2'),
    int.fromEnvironment('KEQ_BK_B3'),
    int.fromEnvironment('KEQ_BK_B4'),
    int.fromEnvironment('KEQ_BK_B5'),
    int.fromEnvironment('KEQ_BK_B6'),
    int.fromEnvironment('KEQ_BK_B7'),
  ];

  @visibleForTesting
  static List<int>? releaseOverride;

  @visibleForTesting
  static bool noReleaseKey = false;

  static List<int>? get release {
    if (noReleaseKey) return null;
    final override = releaseOverride;
    if (override != null) return override;
    return assemble(_a, _b);
  }

  @visibleForTesting
  static List<int>? assemble(List<int> a, List<int> b) {
    final out = <int>[];
    var nonZero = 0;
    for (var i = 0; i < a.length; i++) {
      final ai = a[i] & 0xFFFFFFFF;
      final bi = b[i] & 0xFFFFFFFF;
      final word = ((ai + bi) - 2 * (ai & bi)) & 0xFFFFFFFF;
      nonZero |= word;
      out.addAll([
        word >> 24 & 0xFF,
        word >> 16 & 0xFF,
        word >> 8 & 0xFF,
        word & 0xFF,
      ]);
    }
    return nonZero == 0 ? null : out;
  }

  // сборки без секрета (собранные самостоятельно, тесты): ключ открытый, копия из них читается любой сборкой
  static final List<int> dev = hashes.sha256
      .convert(utf8.encode('keqdroid public backup key 1'))
      .bytes;

  static int get writeKeyId =>
      release != null ? BackupCrypto.keyRelease : BackupCrypto.keyDev;

  static List<int> get writeKey => release ?? dev;

  static List<int> forReading(int keyId) => switch (keyId) {
    BackupCrypto.keyDev => dev,
    BackupCrypto.keyRelease => release ?? (throw const BackupKeyUnavailable()),
    _ => throw FormatException('Unknown backup key: $keyId'),
  };
}

class _BoundedBufferSink extends ByteConversionSink {
  _BoundedBufferSink(this.maxBytes);

  final int maxBytes;
  final BytesBuilder _builder = BytesBuilder(copy: false);

  Uint8List takeBytes() => _builder.takeBytes();

  @override
  void add(List<int> chunk) {
    if (_builder.length + chunk.length > maxBytes) {
      throw const FormatException('Backup exceeds maximum size');
    }
    _builder.add(chunk);
  }

  @override
  void close() {}
}
