import '../services/subscription_body_parser.dart';
import 'awg_profile.dart';
import 'custom_clash_config.dart';
import 'custom_xray_config.dart';
import 'singbox_outbounds.dart';
import 'subscription_deep_link.dart';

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

  final lines = text
      .split('\n')
      .map((line) => line.trim())
      .where((line) => line.isNotEmpty)
      .toList();
  final nonComments = [
    for (final line in lines)
      if (!line.startsWith('#') && !line.startsWith(';')) line,
  ];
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
