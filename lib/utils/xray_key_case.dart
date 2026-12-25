// encoding/json в ядре не различает регистр ключей, а наш код читает точные имена.
// Приводим только поля структур: ключи hosts, headers и attrs это данные автора
library;

import 'core_config_guard.dart';

class _Shape {
  const _Shape(this.leaves, [this.nested = const {}]);

  final List<String> leaves;
  final Map<String, _Shape Function()> nested;
}

const _userFields = [
  'level', 'email', 'id', 'flow', 'encryption', 'seed', 'security', //
  'experiments', 'testpre', 'testseed', 'user', 'pass', 'method', 'password',
];

_Shape _root() => const _Shape(
  ['inbounds'],
  {
    'outbounds': _outbound,
    'routing': _routing,
    'dns': _dns,
    'observatory': _observatory,
    'burstObservatory': _observatory,
  },
);

_Shape _outbound() => const _Shape(
  ['tag', 'protocol', 'sendThrough', 'targetStrategy'],
  {
    'settings': _settings,
    'streamSettings': _stream,
    'proxySettings': _tagged,
    'mux': _mux,
  },
);

_Shape _tagged() => const _Shape(['tag']);

_Shape _mux() => const _Shape([
  'enabled',
  'concurrency',
  'xudpConcurrency',
  'xudpProxyUDP443',
]);

_Shape _settings() => const _Shape(
  [
    ..._userFields,
    'address', 'port', 'inboundTag', 'domainStrategy', 'targetStrategy', //
    'nonIPQuery', 'blockTypes', 'network', 'secretKey', 'reserved', 'reverse',
  ],
  {
    'vnext': _endpoint,
    'servers': _endpoint,
    'peers': _peer,
    'multiplex': _multiplex,
    'rules': _dnsRule,
  },
);

_Shape _endpoint() =>
    const _Shape(['address', 'port', ..._userFields], {'users': _user});

_Shape _user() => const _Shape(_userFields);

_Shape _peer() => const _Shape([
  'endpoint',
  'publicKey',
  'preSharedKey',
  'keepAlive',
  'allowedIPs',
]);

_Shape _multiplex() => const _Shape(['maxInnerConns', 'xudpMaxInnerConns']);

_Shape _dnsRule() => const _Shape(['action', 'qType', 'domain', 'rCode']);

_Shape _stream() => const _Shape(
  [
    'address', 'port', 'method', 'network', 'security', 'tlsSettings', //
    'realitySettings', 'rawSettings', 'tcpSettings', 'kcpSettings',
    'grpcSettings', 'hysteriaSettings', 'masqueSettings', 'xdriveSettings',
  ],
  {
    'wsSettings': _http,
    'httpupgradeSettings': _http,
    'xhttpSettings': _http,
    'splithttpSettings': _http,
    'finalmask': _finalmask,
    'sockopt': _sockopt,
  },
);

_Shape _http() => const _Shape(
  ['host', 'path', 'mode', 'headers'],
  {'extra': _http, 'downloadSettings': _stream},
);

_Shape _finalmask() => const _Shape(['tcp', 'udp'], {'quicParams': _quic});

_Shape _quic() => const _Shape(['congestion']);

_Shape _sockopt() =>
    const _Shape(['dialerProxy', 'domainStrategy', 'happyEyeballs']);

_Shape _routing() =>
    const _Shape(['domainStrategy'], {'rules': _rule, 'balancers': _balancer});

_Shape _rule() => const _Shape([
  'type', 'ruleTag', 'outboundTag', 'balancerTag', 'domain', 'domains', //
  'ip', 'port', 'network', 'source', 'sourceIP', 'sourcePort', 'user',
  'vlessRoute', 'inboundTag', 'protocol', 'attrs', 'localIP', 'localPort',
  'process', 'localOS', 'webhook',
]);

_Shape _balancer() =>
    const _Shape(['tag', 'selector', 'fallbackTag'], {'strategy': _strategy});

_Shape _strategy() => const _Shape(['type'], {'settings': _strategySettings});

_Shape _strategySettings() => const _Shape([], {'costs': _cost});

_Shape _cost() => const _Shape(['regexp', 'match', 'value']);

_Shape _dns() =>
    const _Shape(['hosts', 'tag', 'queryStrategy'], {'servers': _dnsServer});

_Shape _dnsServer() => const _Shape([
  'address',
  'port',
  'domains',
  'tag',
  'queryStrategy',
  'skipFallback',
  'finalQuery',
]);

_Shape _observatory() => const _Shape(['subjectSelector']);

Map<String, dynamic> canonicalXrayKeys(Map<String, dynamic> config) =>
    _apply(config, _root());

Object? _applyValue(Object? value, _Shape shape) => switch (value) {
  Map() => _apply(value, shape),
  List() => [for (final item in value) _applyValue(item, shape)],
  _ => value,
};

Map<String, dynamic> _apply(Map<dynamic, dynamic> node, _Shape shape) {
  final names = {
    for (final name in [...shape.leaves, ...shape.nested.keys])
      CoreConfigGuard.foldGoAsciiKey(name): name,
  };
  final out = <String, dynamic>{};
  for (final entry in node.entries) {
    final key = names[CoreConfigGuard.foldGoAsciiKey('${entry.key}')];
    final nested = shape.nested[key];
    out[key ?? '${entry.key}'] = nested == null
        ? entry.value
        : _applyValue(entry.value, nested());
  }
  return out;
}
