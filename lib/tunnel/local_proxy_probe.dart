import 'dart:async';
import 'dart:io';

import '../utils/local_vpn_proxy.dart';

final _probeUrl = Uri.parse(
  'http://connectivitycheck.gstatic.com/generate_204',
);

// в TUN у локального входа пароль сессии: без него ядро отвечало 407, и предупреждение
// «ничего не загрузится» было ложным при каждом подключении
Future<({int? status, Object? error})> probeLocalHttpProxy(
  int httpPort, {
  Uri? url,
  Duration timeout = const Duration(seconds: 10),
}) async {
  final sw = Stopwatch()..start();
  Duration remaining() {
    final left = timeout - sw.elapsed;
    if (left <= Duration.zero) {
      throw TimeoutException('Local proxy probe timed out', timeout);
    }
    return left;
  }

  Future<({int? status, Object? error})> runOnce() async {
    final client = HttpClient()..connectionTimeout = remaining();
    try {
      configureHttpClientForLocalVpnProxy(client, () => httpPort);
      final request = await client
          .getUrl(url ?? _probeUrl)
          .timeout(remaining());
      final response = await request.close().timeout(remaining());
      await response.drain<void>().timeout(remaining());
      return (status: response.statusCode, error: null);
    } catch (e) {
      return (status: null, error: e);
    } finally {
      client.close(force: true);
    }
  }

  final first = await runOnce();
  final sync = localProxyCredentialsSync;
  if (sync != null &&
      (first.status == HttpStatus.proxyAuthenticationRequired ||
          isLocalProxyAuthRefusal(first.error))) {
    try {
      await sync().timeout(remaining());
    } catch (_) {
      return first;
    }
    return runOnce();
  }
  return first;
}

bool probeWentThrough(({int? status, Object? error}) result) =>
    result.status == 204 || result.status == 200;
