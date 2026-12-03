// одна ссылка описывает несколько серверов (пары port/protocol), на импорте раскладываем;
// разбор сверен с converter.go mihomo
class MieruLink {
  const MieruLink({
    required this.host,
    required this.username,
    required this.password,
    required this.port,
    required this.portRange,
    required this.transport,
    required this.multiplexing,
    required this.handshakeMode,
    required this.trafficPattern,
  });

  final String host;
  final String username;
  final String password;

  final int? port;

  final String portRange;

  final String transport;

  final String multiplexing;
  final String handshakeMode;
  final String trafficPattern;

  static bool looksLikeUri(String config) =>
      config.trimLeft().toLowerCase().startsWith('mierus://');

  static String _rawParam(Uri uri, String key) {
    for (final pair in uri.query.split('&')) {
      final eq = pair.indexOf('=');
      if (eq <= 0) continue;
      try {
        if (Uri.decodeComponent(pair.substring(0, eq)) != key) continue;
        final val = Uri.decodeComponent(pair.substring(eq + 1)).trim();
        if (val.isNotEmpty) return val;
      } catch (_) {}
    }
    return '';
  }

  static MieruLink? tryParse(String link) {
    if (!looksLikeUri(link)) return null;
    try {
      final uri = Uri.parse(link.trim());
      if (uri.host.isEmpty) return null;

      final ports = uri.queryParametersAll['port'] ?? const [];
      final protocols = uri.queryParametersAll['protocol'] ?? const [];
      if (ports.isEmpty || ports.length != protocols.length) return null;

      final port = ports.first.trim();
      final transport = protocols.first.trim();
      if (transport != 'TCP' && transport != 'UDP') return null;

      final int? singlePort;
      final String portRange;
      if (port.contains('-')) {
        final parts = port.split('-');
        if (parts.length != 2) return null;
        final begin = int.tryParse(parts[0]);
        final end = int.tryParse(parts[1]);
        if (begin == null ||
            end == null ||
            begin < 1 ||
            end > 65535 ||
            begin > end) {
          return null;
        }
        singlePort = null;
        portRange = port;
      } else {
        final parsedPort = int.tryParse(port);
        if (parsedPort == null || parsedPort < 1 || parsedPort > 65535) {
          return null;
        }
        singlePort = parsedPort;
        portRange = '';
      }

      final userInfo = uri.userInfo;
      final split = userInfo.indexOf(':');
      final username = Uri.decodeComponent(
        split >= 0 ? userInfo.substring(0, split) : userInfo,
      );
      final password = split >= 0
          ? Uri.decodeComponent(userInfo.substring(split + 1))
          : '';
      if (username.isEmpty || password.isEmpty) return null;
      String param(String key) => (uri.queryParameters[key] ?? '').trim();

      return MieruLink(
        host: uri.host,
        username: username,
        password: password,
        port: singlePort,
        portRange: portRange,
        transport: transport,
        multiplexing: param('multiplexing'),
        handshakeMode: param('handshake-mode'),
        trafficPattern: _rawParam(uri, 'traffic-pattern'),
      );
    } on Object {
      return null;
    }
  }

  // имя как у ядра, имя:порт/транспорт, иначе серверы не различить
  static List<String> expand(String link) {
    if (!looksLikeUri(link)) return [link];
    try {
      final uri = Uri.parse(link.trim());
      if (uri.userInfo.contains('%')) {
        final split = uri.userInfo.indexOf(':');
        if (split >= 0) {
          Uri.decodeComponent(uri.userInfo.substring(0, split));
          Uri.decodeComponent(uri.userInfo.substring(split + 1));
        } else {
          Uri.decodeComponent(uri.userInfo);
        }
      }
      final ports = uri.queryParametersAll['port'] ?? const [];
      final protocols = uri.queryParametersAll['protocol'] ?? const [];
      if (ports.length < 2 || ports.length != protocols.length) return [link];

      var baseName = uri.fragment.trim();
      if (baseName.isEmpty) {
        final profile = (uri.queryParameters['profile'] ?? '').trim();
        if (profile.isNotEmpty) baseName = Uri.encodeComponent(profile);
      }
      if (baseName.isEmpty) baseName = uri.host;

      final rest = Map<String, String>.from(uri.queryParameters)
        ..remove('port')
        ..remove('protocol');
      final rawTraffic = _rawParam(uri, 'traffic-pattern');
      if (rawTraffic.isNotEmpty) rest['traffic-pattern'] = rawTraffic;

      return [
        for (var i = 0; i < ports.length; i++)
          Uri(
            scheme: uri.scheme,
            userInfo: uri.userInfo,
            host: uri.host,
            queryParameters: {
              ...rest,
              'port': ports[i],
              'protocol': protocols[i],
            },
            fragment: '$baseName:${ports[i]}/${protocols[i]}',
          ).toString(),
      ];
    } on Object {
      return const [];
    }
  }
}
