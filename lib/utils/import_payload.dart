import '../services/subscription_body_parser.dart';
import 'awg_profile.dart';
import 'custom_clash_config.dart';
import 'custom_xray_config.dart';
import 'provider_routing.dart';
import 'singbox_outbounds.dart';
import 'subscription_deep_link.dart';

const _proxySchemesPattern =
    r'(?:vless|vmess|trojan|ss|ssr|hysteria2?|hy2|tuic|anytls|mierus|socks5h|socks5|socks|wireguard|wg|awg|keqdroid-chain)';

final _inlineProxyUri = RegExp(
  '(?<![A-Za-z0-9+.\\-])$_proxySchemesPattern://[^\\s"\'<>#]+(?:#(?:(?!$_proxySchemesPattern://)[^\\r\\n"\'<>])*)?',
  caseSensitive: false,
);

List<String> splitServerImportPayload(String raw) {
  final text = raw.trim();
  if (text.isEmpty) return const [];
  final (configs: inlineAwg, :remaining) =
      SubscriptionBodyParser.extractInlineAwgConfigs(text);
  if (inlineAwg.isNotEmpty) {
    final rest = remaining.trim();
    if (rest.isEmpty) return inlineAwg;
    return [
      ..._splitWithoutInlineAwg(rest, dropPureComments: true),
      ...inlineAwg,
    ];
  }
  return _splitWithoutInlineAwg(text);
}

bool _looksLikeDecodedPayload(String s) {
  final t = s.trim();
  if (t.isEmpty) return false;
  return t.contains('://') ||
      t.startsWith('{') ||
      t.startsWith('[') ||
      AwgProfile.isAwgConfig(t) ||
      RegExp(r'\[interface\]', caseSensitive: false).hasMatch(t) ||
      CustomClashConfig.looksLikeClash(t) ||
      SingboxOutbounds.looksLike(t) ||
      CustomXrayConfig.looksLikeJson(t);
}

List<String> _splitWithoutInlineAwg(
  String text, {
  bool dropPureComments = false,
}) {
  if (AwgProfile.isAwgConfig(text)) return [text];

  // clash раньше xray: json clash тоже начинается с {
  if (CustomClashConfig.looksLikeClash(text)) {
    final nodes = SubscriptionBodyParser.clashNodeConfigs(text);
    if (nodes.isNotEmpty) return nodes;
    final clash = CustomClashConfig.extractConfigs(text);
    return clash.isNotEmpty ? clash : [text];
  }

  // sing-box тоже раньше xray: у его SSR-узла есть поле protocol
  if (SingboxOutbounds.looksLike(text)) {
    final links = SingboxOutbounds.translate(text).links;
    return links.isNotEmpty ? links : [text];
  }

  final custom = CustomXrayConfig.extractConfigs(text);
  if (custom.isNotEmpty) return custom;

  if (text.startsWith('{') || text.startsWith('[')) return [text];

  if (!text.contains('://')) {
    var current = text;
    for (var depth = 0; depth < 2; depth++) {
      final decoded = SubscriptionBodyParser.tryDecodeBase64Flexible(
        current,
      )?.trim();
      if (decoded == null || decoded.isEmpty || decoded == current) break;
      if (_looksLikeDecodedPayload(decoded)) {
        return splitServerImportPayload(decoded);
      }
      current = decoded;
    }
  }

  final lines = text
      .split('\n')
      .map((line) => line.trim())
      .where((line) => line.isNotEmpty)
      .toList();
  final nonComments = <String>[];
  for (final line in lines) {
    if (line.startsWith('#') || line.startsWith(';')) continue;
    if (subscriptionUrlFromPastedLine(line) != null || isRoutingLink(line)) {
      nonComments.add(line);
      continue;
    }
    final matches = _inlineProxyUri.allMatches(line).toList();
    if (matches.isNotEmpty) {
      for (final m in matches) {
        final uri = m.group(0)!.trim();
        if (uri.isNotEmpty) nonComments.add(uri);
      }
    } else {
      nonComments.add(line);
    }
  }
  if (nonComments.isNotEmpty || dropPureComments) return nonComments;
  return lines;
}

String? subscriptionUrlFromPastedLine(String line) {
  final text = line.trim();
  final fromPanelButton = subscriptionUrlFromDeepLink(text);
  if (fromPanelButton != null) return fromPanelButton;
  final uri = Uri.tryParse(text);
  if (uri == null || uri.host.isEmpty) return null;
  return uri.isScheme('http') || uri.isScheme('https') ? text : null;
}
