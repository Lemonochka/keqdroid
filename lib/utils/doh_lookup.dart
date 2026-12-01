import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;

import 'config_gen.dart';

// домен VPN-сервера резолвим сперва по DoH мимо провайдера, а к системному DNS уходим только при глушении DoH
class DohLookup {
  DohLookup._();

  static const _endpoints = [
    'https://1.1.1.1/dns-query',
    'https://8.8.8.8/dns-query',
  ];

  static const _timeout = Duration(milliseconds: 1200);
  static const _deadCooldown = Duration(seconds: 20);

  static DateTime? _dohDeadUntil;

  @visibleForTesting
  static Future<String?> Function(String host)? debugDohQuery;

  @visibleForTesting
  static void resetCooldownForTesting() => _dohDeadUntil = null;

  static Future<String?> resolveServerAddress(
    String host, {
    Future<List<InternetAddress>> Function(String)? systemLookup,
  }) async {
    final trimmed = host.trim();
    if (trimmed.isEmpty || trimmed == '0.0.0.0' || trimmed == '::') return null;
    if (InternetAddress.tryParse(trimmed) != null) {
      return ConfigGeneratorV2.isUsableResolvedServerIp(trimmed)
          ? trimmed
          : null;
    }

    final viaDoh = await _tryDoh(trimmed);
    if (viaDoh != null) return viaDoh;

    try {
      final addresses = await (systemLookup != null
          ? systemLookup(trimmed)
          : InternetAddress.lookup(trimmed).timeout(const Duration(seconds: 3)));
      for (final item in addresses) {
        if (ConfigGeneratorV2.isUsableResolvedServerIpv4(item.address)) {
          return item.address;
        }
      }
      for (final item in addresses) {
        if (ConfigGeneratorV2.isUsableResolvedServerIp(item.address)) {
          return item.address;
        }
      }
    } catch (_) {}
    return null;
  }

  static Future<String?> _tryDoh(String host) async {
    final override = debugDohQuery;
    if (override != null) {
      final now = DateTime.now();
      if (_dohDeadUntil != null && now.isBefore(_dohDeadUntil!)) return null;
      try {
        final ip = await override(host);
        if (ip != null && ConfigGeneratorV2.isUsableResolvedServerIpv4(ip)) {
          _dohDeadUntil = null;
          return ip;
        }
        return null;
      } catch (_) {
        _dohDeadUntil = DateTime.now().add(_deadCooldown);
        return null;
      }
    }
    if (Platform.environment.containsKey('FLUTTER_TEST')) return null;

    final now = DateTime.now();
    if (_dohDeadUntil != null && now.isBefore(_dohDeadUntil!)) return null;

    final wire = encodeAQuery(host);
    if (wire == null) return null;

    var transportFailed = 0;
    for (final endpoint in _endpoints) {
      final client = HttpClient()..connectionTimeout = _timeout;
      try {
        final req = await client.postUrl(Uri.parse(endpoint)).timeout(_timeout);
        req.headers
          ..set(HttpHeaders.contentTypeHeader, 'application/dns-message')
          ..set(HttpHeaders.acceptHeader, 'application/dns-message');
        req.contentLength = wire.length;
        req.add(wire);
        final resp = await req.close().timeout(_timeout);
        if (resp.statusCode != 200) {
          await resp.drain<void>();
          transportFailed++;
          continue;
        }
        final builder = BytesBuilder(copy: false);
        await for (final chunk in resp.timeout(_timeout)) {
          builder.add(chunk);
          if (builder.length > 4096) break;
        }
        final ip = decodeAResponse(builder.takeBytes());
        _dohDeadUntil = null;
        if (ip != null) return ip;
        // NXDOMAIN или NODATA: сам DoH жив, второй резолвер скажет то же
        return null;
      } catch (_) {
        transportFailed++;
      } finally {
        client.close(force: true);
      }
    }
    if (transportFailed == _endpoints.length) {
      _dohDeadUntil = DateTime.now().add(_deadCooldown);
    }
    return null;
  }

  @visibleForTesting
  static Uint8List? encodeAQuery(String host) {
    var clean = host.trim();
    if (clean.endsWith('.')) clean = clean.substring(0, clean.length - 1);
    if (clean.isEmpty || clean.length > 253) return null;
    final labels = clean.split('.');
    final out = BytesBuilder(copy: false)
      // ID=0 (RFC 8484), RD=1, QDCOUNT=1
      ..add(const [0, 0, 1, 0, 0, 1, 0, 0, 0, 0, 0, 0]);
    for (final label in labels) {
      if (label.isEmpty || label.length > 63) return null;
      final units = label.codeUnits;
      for (final c in units) {
        if (c <= 0x20 || c >= 0x7f) return null;
      }
      out
        ..addByte(units.length)
        ..add(units);
    }
    // корень 0x00, QTYPE=A (1), QCLASS=IN (1)
    out.add(const [0, 0, 1, 0, 1]);
    return out.takeBytes();
  }

  @visibleForTesting
  static String? decodeAResponse(Uint8List b) {
    if (b.length < 12) return null;
    final rcode = b[3] & 0x0f;
    if (rcode != 0) return null;
    final qdCount = (b[4] << 8) | b[5];
    final anCount = (b[6] << 8) | b[7];
    var offset = 12;
    for (var i = 0; i < qdCount; i++) {
      offset = _skipName(b, offset);
      if (offset < 0 || offset + 4 > b.length) return null;
      offset += 4;
    }
    for (var i = 0; i < anCount; i++) {
      offset = _skipName(b, offset);
      if (offset < 0 || offset + 10 > b.length) return null;
      final type = (b[offset] << 8) | b[offset + 1];
      final cls = (b[offset + 2] << 8) | b[offset + 3];
      final rdLen = (b[offset + 8] << 8) | b[offset + 9];
      offset += 10;
      if (offset + rdLen > b.length) return null;
      if (type == 1 && cls == 1 && rdLen == 4) {
        final ip =
            '${b[offset]}.${b[offset + 1]}.${b[offset + 2]}.${b[offset + 3]}';
        if (ConfigGeneratorV2.isUsableResolvedServerIpv4(ip)) return ip;
      }
      offset += rdLen;
    }
    return null;
  }

  static int _skipName(Uint8List b, int start) {
    var o = start;
    for (var hops = 0; hops < 128; hops++) {
      if (o >= b.length) return -1;
      final len = b[o];
      if (len == 0) return o + 1;
      if ((len & 0xc0) == 0xc0) {
        return o + 2 <= b.length ? o + 2 : -1;
      }
      if ((len & 0xc0) != 0) return -1;
      o += 1 + len;
    }
    return -1;
  }
}
