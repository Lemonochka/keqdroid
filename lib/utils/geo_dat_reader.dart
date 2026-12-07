import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import '../core/app_logger.dart';
import 'off_ui_isolate.dart';

class GeoDatReader {
  GeoDatReader._();

  static const _headerWindow = 96;
  static const _entryTag = 0x0a;
  static const _maxCodeLength = 64;

  static Future<void> validate(File file, GeoDatKind kind) => OffUiIsolate.run(
    _validateSync,
    (path: file.path, kind: kind),
    debugName: 'validateGeoDat',
  );

  static void _validateSync(({String path, GeoDatKind kind}) input) {
    final file = File(input.path).openSync();
    try {
      final length = file.lengthSync();
      var hasEntries = false;
      while (file.positionSync() < length) {
        if (file.readByteSync() != _entryTag) _invalid();
        final size = _strictVarint(file.readByteSync);
        if (size <= 0 || size > length - file.positionSync()) _invalid();
        final bytes = file.readSync(size);
        if (bytes.length != size) _invalid();
        var hasCode = false;
        for (final field in _fields(bytes, strict: true)) {
          if (field.number == 1) {
            hasCode = _text(field).isNotEmpty;
          } else if (field.number == 2) {
            final item = field.bytes ?? _invalid();
            if (input.kind == GeoDatKind.geoip) {
              _validateCidr(item);
            } else {
              _validateDomain(item);
            }
            hasEntries = true;
          }
        }
        if (!hasCode) _invalid();
      }
      if (!hasEntries) _invalid();
    } finally {
      file.closeSync();
    }
  }

  static void _validateCidr(Uint8List bytes) {
    var ipLength = 0;
    var prefix = 0;
    for (final field in _fields(bytes, strict: true)) {
      if (field.number == 1) ipLength = (field.bytes ?? _invalid()).length;
      if (field.number == 2) prefix = field.varint ?? _invalid();
    }
    if ((ipLength != 4 && ipLength != 16) ||
        prefix < 0 ||
        prefix > ipLength * 8) {
      _invalid();
    }
  }

  static void _validateDomain(Uint8List bytes) {
    var value = '';
    for (final field in _fields(bytes, strict: true)) {
      switch (field.number) {
        case 1:
          final type = field.varint ?? _invalid();
          if (type < 0 || type >= GeoDomainType.values.length) _invalid();
        case 2:
          value = _text(field);
        case 3:
          for (final attribute in _fields(
            field.bytes ?? _invalid(),
            strict: true,
          )) {
            if (attribute.number == 1) _text(attribute);
            if ((attribute.number == 2 || attribute.number == 3) &&
                attribute.varint == null) {
              _invalid();
            }
          }
      }
    }
    if (value.isEmpty) _invalid();
  }

  static String _text(_ProtoField field) =>
      utf8.decode(field.bytes ?? _invalid());

  static Never _invalid() => throw const FormatException('Invalid geo .dat');

  static int _strictVarint(int Function() nextByte) {
    var value = 0;
    for (var shift = 0; shift <= 63; shift += 7) {
      final byte = nextByte();
      if (byte < 0 || (shift == 63 && byte > 1)) _invalid();
      value |= (byte & 0x7f) << shift;
      if (byte & 0x80 == 0) return value;
    }
    _invalid();
  }

  static Future<List<GeoDatRecord>> records(File file) async {
    try {
      return await OffUiIsolate.run(
        _recordsAtPathSync,
        file.path,
        debugName: 'readGeoDatIndex',
      );
    } catch (e) {
      AppLogger.instance.warn('Geo file index not read', error: e);
      return const [];
    }
  }

  static List<GeoDatRecord> _recordsAtPathSync(String path) {
    final file = File(path);
    if (!file.existsSync()) return const [];
    final raf = file.openSync();
    try {
      return recordsFromOpenSync(raf);
    } finally {
      raf.closeSync();
    }
  }

  static List<GeoDatRecord> recordsFromOpenSync(RandomAccessFile raf) {
    final out = <GeoDatRecord>[];
    final length = raf.lengthSync();
    final header = Uint8List(_headerWindow);
    var pos = 0;
    while (pos < length) {
      final window = math.min(_headerWindow, length - pos);
      raf.setPositionSync(pos);
      final read = raf.readIntoSync(header, 0, window);
      if (read < 2 || header[0] != _entryTag) break;
      final view = read == header.length
          ? header
          : Uint8List.sublistView(header, 0, read);

      final entryLen = readVarint(view, 1);
      if (entryLen == null || entryLen.value <= 0) break;
      final bodyStart = pos + 1 + entryLen.size;
      final nextPos = bodyStart + entryLen.value;
      if (nextPos <= pos) break; // защита от зацикливания на битом файле

      final code = _readCountryCode(view, 1 + entryLen.size);
      if (code != null) {
        out.add(
          GeoDatRecord(
            code: code,
            bodyStart: bodyStart,
            bodyLength: entryLen.value,
          ),
        );
      }
      pos = nextPos;
    }
    return out;
  }

  static Future<Set<String>> codes(File file) async => {
    for (final r in await records(file)) r.code,
  };

  static Future<Uint8List?> entryBody(File file, String code) async {
    final wanted = code.trim().toLowerCase();
    if (wanted.isEmpty) return null;
    final record = (await records(file)).cast<GeoDatRecord?>().firstWhere(
      (r) => r!.code == wanted,
      orElse: () => null,
    );
    if (record == null) return null;
    return bodyAt(file, record);
  }

  static Future<Uint8List?> bodyAt(File file, GeoDatRecord record) async {
    RandomAccessFile? raf;
    try {
      raf = await file.open();
      await raf.setPosition(record.bodyStart);
      final body = await raf.read(record.bodyLength);
      return body.length == record.bodyLength ? body : null;
    } catch (_) {
      return null;
    } finally {
      await raf?.close();
    }
  }

  static Future<List<GeoDomain>> domains(File file, String code) async {
    final body = await entryBody(file, code);
    if (body == null) return const [];
    return parseDomains(body);
  }

  static Future<List<String>> cidrs(File file, String code) async {
    final body = await entryBody(file, code);
    if (body == null) return const [];
    return parseCidrs(body);
  }

  static List<GeoDomain> parseDomains(Uint8List body) {
    final out = <GeoDomain>[];
    for (final field in _fields(body)) {
      if (field.number != 2 || field.bytes == null) continue;
      final domain = _parseDomain(field.bytes!);
      if (domain != null) out.add(domain);
    }
    return out;
  }

  static List<String> parseCidrs(Uint8List body) {
    final out = <String>[];
    for (final field in _fields(body)) {
      if (field.number != 2 || field.bytes == null) continue;
      final cidr = _parseCidr(field.bytes!);
      if (cidr != null) out.add(cidr);
    }
    return out;
  }

  static GeoDomain? _parseDomain(Uint8List bytes) {
    var type = GeoDomainType.plain;
    String? value;
    for (final field in _fields(bytes)) {
      if (field.number == 1 && field.varint != null) {
        type = GeoDomainType.fromWire(field.varint!);
      } else if (field.number == 2 && field.bytes != null) {
        value = _utf8(field.bytes!);
      }
    }
    if (value == null || value.isEmpty) return null;
    return GeoDomain(type: type, value: value);
  }

  static String? _parseCidr(Uint8List bytes) {
    Uint8List? ip;
    var prefix = -1;
    for (final field in _fields(bytes)) {
      if (field.number == 1 && field.bytes != null) {
        ip = field.bytes;
      } else if (field.number == 2 && field.varint != null) {
        prefix = field.varint!;
      }
    }
    if (ip == null || (ip.length != 4 && ip.length != 16)) return null;
    // prefix = 0 законный (0.0.0.0/0), поэтому не пришло это -1
    final bits = prefix < 0 ? ip.length * 8 : prefix;
    if (bits > ip.length * 8) return null;
    try {
      return '${InternetAddress.fromRawAddress(ip).address}/$bits';
    } catch (_) {
      return null;
    }
  }

  static String _utf8(Uint8List bytes) {
    try {
      return String.fromCharCodes(bytes);
    } catch (_) {
      return '';
    }
  }

  static Iterable<_ProtoField> _fields(
    Uint8List bytes, {
    bool strict = false,
  }) sync* {
    var pos = 0;
    int? read() {
      if (strict) {
        return _strictVarint(() => pos < bytes.length ? bytes[pos++] : -1);
      }
      final field = readVarint(bytes, pos);
      if (field == null) return null;
      pos += field.size;
      return field.value;
    }

    while (pos < bytes.length) {
      final key = read();
      if (key == null) return;
      final number = key >> 3;
      if (strict && (number <= 0 || number > 0x1fffffff)) _invalid();
      final wire = key & 0x7;
      switch (wire) {
        case 0:
          final v = read();
          if (v == null) return;
          yield _ProtoField(number: number, varint: v);
        case 2:
          final len = read();
          if (len == null) return;
          if (len < 0 || len > bytes.length - pos) {
            if (strict) _invalid();
            return;
          }
          final end = pos + len;
          yield _ProtoField(
            number: number,
            bytes: Uint8List.sublistView(bytes, pos, end),
          );
          pos = end;
        case 1 || 5:
          if (!strict) return;
          pos += wire == 1 ? 8 : 4;
          if (pos > bytes.length) _invalid();
          yield _ProtoField(number: number);
        default:
          if (strict) _invalid();
          return;
      }
    }
  }

  static String? _readCountryCode(Uint8List header, int offset) {
    if (offset >= header.length || header[offset] != _entryTag) return null;
    final len = readVarint(header, offset + 1);
    if (len == null || len.value <= 0 || len.value > _maxCodeLength) {
      return null;
    }
    final start = offset + 1 + len.size;
    final end = start + len.value;
    if (end > header.length) return null;
    return String.fromCharCodes(header, start, end).toLowerCase();
  }

  static ({int value, int size})? readVarint(Uint8List bytes, int offset) {
    var value = 0;
    var shift = 0;
    var i = offset;
    while (i < bytes.length && shift <= 56) {
      final byte = bytes[i];
      value |= (byte & 0x7f) << shift;
      i++;
      if (byte & 0x80 == 0) return (value: value, size: i - offset);
      shift += 7;
    }
    return null;
  }
}

enum GeoDatKind {
  geoip,
  geosite;

  String get fileName => '$name.dat';
}

class GeoDatRecord {
  const GeoDatRecord({
    required this.code,
    required this.bodyStart,
    required this.bodyLength,
  });

  final String code;
  final int bodyStart;
  final int bodyLength;
}

enum GeoDomainType {
  plain,
  regex,

  domain,

  full;

  static GeoDomainType fromWire(int wire) => switch (wire) {
    1 => GeoDomainType.regex,
    2 => GeoDomainType.domain,
    3 => GeoDomainType.full,
    _ => GeoDomainType.plain,
  };
}

class GeoDomain {
  const GeoDomain({required this.type, required this.value});

  final GeoDomainType type;
  final String value;
}

class _ProtoField {
  const _ProtoField({required this.number, this.varint, this.bytes});

  final int number;
  final int? varint;
  final Uint8List? bytes;
}
