import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;

import '../core/app_logger.dart';
import '../models/server_flag.dart';
import '../utils/exit_ip_probe.dart';
import '../utils/local_vpn_proxy.dart';

class ExitIp {
  const ExitIp({required this.ip, this.countryCode});

  final String ip;

  final String? countryCode;

  FlagArt? get flag {
    final code = countryCode?.toLowerCase();
    return code != null && flagArtCodes.contains(code) ? FlagArt(code) : null;
  }
}

// Трассировка Cloudflare отдаёт и ip=, и loc=, а Cloudflare приложению уже знаком по пингу. Ходим через
// локальный HTTP-инбаунд: пакет приложения исключён из туннеля, и прямой запрос показал бы адрес без VPN
abstract final class ExitIpService {
  static Future<ExitIp?> lookup({
    required int proxyPort,
    Duration timeout = const Duration(seconds: 8),
    @visibleForTesting Uri? traceUrl,
  }) async {
    final url = traceUrl ?? Uri.parse(kExitIpProbeUrl);
    final client = HttpClient()..connectionTimeout = timeout;
    configureHttpClientForLocalVpnProxy(client, () => proxyPort);
    Future<ExitIp?> probe() async {
      final request = await client.getUrl(url);
      final response = await request.close();
      if (response.statusCode != HttpStatus.ok) return null;
      const maxTraceBytes = 64 * 1024;
      final body = BytesBuilder(copy: false);
      await for (final chunk in response) {
        if (chunk.length > maxTraceBytes - body.length) return null;
        body.add(chunk);
      }
      return parseTrace(utf8.decode(body.takeBytes()));
    }

    try {
      // общий дедлайн на соединение, заголовки и всё тело ответа
      return await probe().timeout(timeout);
    } catch (e) {
      AppLogger.instance.debug('Exit IP lookup failed', error: e);
      return null;
    } finally {
      client.close(force: true);
    }
  }

  @visibleForTesting
  static ExitIp? parseTrace(String body) {
    String? ip;
    String? loc;
    for (final line in const LineSplitter().convert(body)) {
      final eq = line.indexOf('=');
      if (eq <= 0) continue;
      final value = line.substring(eq + 1).trim();
      switch (line.substring(0, eq)) {
        case 'ip':
          ip = value;
        case 'loc':
          loc = value.toUpperCase();
      }
    }
    if (ip == null || InternetAddress.tryParse(ip) == null) return null;
    final known =
        loc != null && RegExp(r'^[A-Z]{2}$').hasMatch(loc) && loc != 'XX';
    return ExitIp(ip: ip, countryCode: known ? loc : null);
  }
}
