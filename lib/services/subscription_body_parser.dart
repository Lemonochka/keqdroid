import 'dart:convert';

import 'package:flutter/foundation.dart' show visibleForTesting;

import '../utils/awg_profile.dart';
import '../utils/awg_uri.dart';
import '../utils/custom_clash_config.dart';
import '../utils/custom_xray_config.dart';
import '../utils/hysteria_uri.dart';
import '../utils/mieru_uri.dart';
import '../utils/mihomo_config_gen.dart';
import '../utils/proxy_link.dart';
import '../utils/raw_share_uri.dart';
import '../utils/singbox_outbounds.dart';
import '../utils/socks_uri.dart';
import '../utils/ssr_uri.dart';
import '../utils/vmess_json_link.dart';

abstract final class SubscriptionBodyParser {
  // регулярки ссылок и base64 на строке в мегабайты переполняют стек в AOT: 10 МБ падают, 3 МБ проходят
  static const _maxVariantLength = 1024 * 1024;

  static List<String> parseBody(
    String content, {
    bool filterMetadataNames = true,
  }) {
    final original = content.trim();
    // вариантов у такого тела нет вовсе: JSON Geodema на 1,09 МБ выпадал целиком, будто ссылок нет
    if (original.length > _maxVariantLength) {
      final large = _parseLargeStructured(
        original,
        filterMetadataNames: filterMetadataNames,
      );
      if (large.isNotEmpty) return large;
      final listed = _parseLargeLinkList(
        original,
        filterMetadataNames: filterMetadataNames,
      );
      if (listed.isNotEmpty) return listed;
    }
    final candidates = _collectTextVariants(original);

    for (final candidate in candidates) {
      final (configs: awgConfigs, :remaining) = extractInlineAwgConfigs(
        candidate,
      );
      final body = awgConfigs.isEmpty ? candidate : remaining.trim();

      final extractedLinks = <String>{
        ..._extractUriLinks(body),
        ..._extractUriLinks(_htmlUnescape(body)),
        ..._extractUriLinks(_jsUnescape(_htmlUnescape(body))),
      }
          .where(
            (c) => !_isMetadataConfig(
              c,
              filterMetadataNames: filterMetadataNames,
            ),
          )
          .toList();
      final customConfigs = _extractCustomConfigs(
        body,
        filterMetadataNames: filterMetadataNames,
      );
      if (extractedLinks.isNotEmpty || customConfigs.isNotEmpty) {
        return [...customConfigs, ...extractedLinks, ...awgConfigs];
      }

      if (body.isNotEmpty) {
        final fromBody = _extractStructuredOrDecodedConfigs(
          body,
          decodeBase64: awgConfigs.isNotEmpty,
          filterMetadataNames: filterMetadataNames,
        );
        if (fromBody.isNotEmpty) return [...fromBody, ...awgConfigs];
      }

      final lines = LineSplitter.split(
        body,
      ).map((l) => l.trim()).where((l) => l.isNotEmpty).toList();
      final hasOnlyMetadataLinks =
          lines.isNotEmpty &&
          lines.every(
            (l) =>
                !_isValidConfig(l) ||
                _isMetadataConfig(
                  l,
                  filterMetadataNames: filterMetadataNames,
                ),
          );
      final hasHwidGateMarkers = lines.any(_isHwidGateConfig);
      final providerGateMessage = _detectProviderGateMessage(lines);

      final configs = LineSplitter.split(body)
          .map((l) => l.trim())
          .where(_isValidConfig)
          .where(
            (c) => !_isMetadataConfig(
              c,
              filterMetadataNames: filterMetadataNames,
            ),
          )
          .toList();
      if (configs.isNotEmpty) return [...configs, ...awgConfigs];
      if (awgConfigs.isNotEmpty) return awgConfigs;
      if (hasOnlyMetadataLinks && providerGateMessage != null) {
        throw FormatException(providerGateMessage);
      }
      if (hasOnlyMetadataLinks && hasHwidGateMarkers) {
        throw const FormatException(
          'Subscription contains only service links. Provider asks to enable/bind HWID for this client.',
        );
      }
    }

    for (final candidate in candidates) {
      final unsupported = _detectUnsupportedFormat(candidate);
      if (unsupported != null) {
        throw FormatException(unsupported);
      }
    }
    throw const FormatException(
      'No supported proxy links found. Expected URI lines like vless://, vmess://, trojan://, ss://, ssr://, hysteria://, hysteria2://, hy2://, tuic://, anytls://, mierus:// or socks://',
    );
  }

  // порядок как в parseBody, но без регулярок по всему тексту, а YAML только у похожего на Clash
  static List<String> _parseLargeStructured(
    String body, {
    bool filterMetadataNames = true,
  }) {
    final (configs: awgConfigs, :remaining) = extractInlineAwgConfigs(body);
    final clean = awgConfigs.isEmpty ? body : remaining.trim();
    if (clean.startsWith('[') || clean.startsWith('{')) {
      final xray = CustomXrayConfig.extractConfigs(
        clean,
        where: (c) => _isUsableParsedXray(
          c,
          filterMetadataNames: filterMetadataNames,
        ),
      );
      if (xray.isNotEmpty) return [...xray, ...awgConfigs];
      final singbox = SingboxOutbounds.translate(clean).links
          .where(
            (c) => !_isMetadataConfig(
              c,
              filterMetadataNames: filterMetadataNames,
            ),
          )
          .toList();
      if (singbox.isNotEmpty) return [...singbox, ...awgConfigs];
    }
    if (!CustomClashConfig.looksLikeClash(clean)) return awgConfigs;
    final nodes = _extractConfigsFromStructuredContent(
      clean,
      filterMetadataNames: filterMetadataNames,
    );
    if (nodes.isNotEmpty) return [...nodes, ...awgConfigs];
    final clash = _extractClashConfigs(clean);
    return clash.isNotEmpty ? [...clash, ...awgConfigs] : awgConfigs;
  }

  // сборники на тысячи ссылок: регулярка идёт по каждой строке отдельно, по всему тексту она роняла стек
  static List<String> _parseLargeLinkList(
    String body, {
    bool filterMetadataNames = true,
  }) {
    var text = body;
    for (
      var i = 0;
      i < 2 && !text.contains('://') && _isBase64Text(text);
      i++
    ) {
      final decoded = tryDecodeBase64Flexible(text);
      if (decoded == null) return const [];
      text = decoded;
    }
    final (configs: awgConfigs, :remaining) = extractInlineAwgConfigs(text);
    final scanText = awgConfigs.isEmpty ? text : remaining;
    final lines = [
      for (final line in LineSplitter.split(scanText))
        if (line.isNotEmpty && line.length <= _maxVariantLength) line,
    ];
    final links = <String>{
      for (final line in lines) ..._extractUriLinks(line),
      for (final line in lines) ..._extractUriLinks(_htmlUnescape(line)),
      for (final line in lines)
        ..._extractUriLinks(_jsUnescape(_htmlUnescape(line))),
    };
    return [
      ...links.where(
        (c) => !_isMetadataConfig(c, filterMetadataNames: filterMetadataNames),
      ),
      ...awgConfigs,
    ];
  }

  static bool _isBase64Whitespace(int c) =>
      c == 0x20 ||
      (c >= 0x09 && c <= 0x0d) ||
      c == 0x85 ||
      c == 0xa0 ||
      c == 0x1680 ||
      (c >= 0x2000 && c <= 0x200a) ||
      c == 0x2028 ||
      c == 0x2029 ||
      c == 0x202f ||
      c == 0x205f ||
      c == 0x3000 ||
      c == 0xfeff;

  static bool _isBase64Text(String text) {
    for (var i = 0; i < text.length; i++) {
      final c = text.codeUnitAt(i);
      final ok =
          (c >= 0x41 && c <= 0x5a) ||
          (c >= 0x61 && c <= 0x7a) ||
          (c >= 0x30 && c <= 0x39) ||
          c == 0x2b ||
          c == 0x2f ||
          c == 0x3d ||
          c == 0x2d ||
          c == 0x5f ||
          _isBase64Whitespace(c);
      if (!ok) return false;
    }
    return text.isNotEmpty;
  }

  static List<String> _extractCustomConfigs(
    String content, {
    bool filterMetadataNames = true,
  }) {
    var sawWhole = false;
    final whole = CustomXrayConfig.extractConfigs(
      content,
      where: (c) {
        sawWhole = true;
        return _isUsableParsedXray(c, filterMetadataNames: filterMetadataNames);
      },
    );
    if (sawWhole) {
      return whole;
    }

    final out = <String>[];
    for (final raw in LineSplitter.split(content)) {
      final line = raw.trim();
      if (line.isEmpty || _isValidConfig(line)) continue;
      if (CustomXrayConfig.looksLikeJson(line) || line.startsWith('[')) {
        out.addAll(
          CustomXrayConfig.extractConfigs(
            line,
            where: (c) =>
                _isUsableParsedXray(c, filterMetadataNames: filterMetadataNames),
          ),
        );
        continue;
      }
      if (line.length < 40 || !_base64Line.hasMatch(line)) continue;
      final decoded = tryDecodeBase64Flexible(line);
      if (decoded == null) continue;
      out.addAll(
        CustomXrayConfig.extractConfigs(
          decoded,
          where: (c) =>
              _isUsableParsedXray(c, filterMetadataNames: filterMetadataNames),
        ),
      );
    }
    return out;
  }

  static List<String> _extractStructuredOrDecodedConfigs(
    String body, {
    required bool decodeBase64,
    bool filterMetadataNames = true,
  }) {
    final direct = _extractStructuredFormats(
      body,
      filterMetadataNames: filterMetadataNames,
    );
    if (direct.isNotEmpty || !decodeBase64) return direct;

    var current = body;
    for (var depth = 0; depth < 2; depth++) {
      final decoded =
          tryDecodeBase64Flexible(current) ??
          tryDecodeBase64Flexible(current.replaceAll(RegExp(r'\s+'), ''));
      if (decoded == null || decoded.trim().isEmpty) break;
      final text = decoded.trim();
      final links = <String>{
        ..._extractUriLinks(text),
        ..._extractUriLinks(_htmlUnescape(text)),
        ..._extractUriLinks(_jsUnescape(_htmlUnescape(text))),
      }
          .where(
            (c) => !_isMetadataConfig(
              c,
              filterMetadataNames: filterMetadataNames,
            ),
          )
          .toList();
      final custom = _extractCustomConfigs(
        text,
        filterMetadataNames: filterMetadataNames,
      );
      if (links.isNotEmpty || custom.isNotEmpty) {
        return [...custom, ...links];
      }
      final structured = _extractStructuredFormats(
        text,
        filterMetadataNames: filterMetadataNames,
      );
      if (structured.isNotEmpty) return structured;
      current = text;
    }
    return const [];
  }

  static List<String> _extractStructuredFormats(
    String body, {
    bool filterMetadataNames = true,
  }) {
    final singbox = SingboxOutbounds.translate(body).links
        .where(
          (c) => !_isMetadataConfig(
            c,
            filterMetadataNames: filterMetadataNames,
          ),
        )
        .toList();
    if (singbox.isNotEmpty) return singbox;

    final structured = _extractConfigsFromStructuredContent(
      body,
      filterMetadataNames: filterMetadataNames,
    );
    if (structured.isNotEmpty) return structured;

    return _extractClashConfigs(body);
  }

  static List<String> _extractClashConfigs(String content) =>
      CustomClashConfig.extractConfigs(content, where: _isUsableParsedClash);

  static bool _isNullRouteEndpoint(String host, int port) {
    final lower = ProxyLink.unbracketHost(host).trim().toLowerCase();
    return (lower == '0.0.0.0' ||
            lower == '127.0.0.1' ||
            lower == '::' ||
            lower == '::1') &&
        port <= 1;
  }

  // профиль на proxy-providers без адресов, узлы ядро скачает само
  static bool _isUsableParsedClash(CustomClashConfig clash) {
    if (clash.usesProviders) return true;
    return clash.proxies.any((p) {
      final server = CustomClashConfig.serverOf(p);
      return server.address.isNotEmpty &&
          !_isNullRouteEndpoint(server.address, server.port);
    });
  }

  // без адреса сервера перед нами заглушка панели (истёкшая подписка, непривязанный HWID)
  static bool _isUsableParsedXray(
    CustomXrayConfig custom, {
    bool filterMetadataNames = true,
  }) =>
      custom.address.isNotEmpty &&
      !_isNullRouteEndpoint(custom.address, custom.port) &&
      (!filterMetadataNames || !_isMetadataRemark(custom.remarks));

  static final _interfaceHeaderHint = RegExp(
    r'\[interface\]',
    caseSensitive: false,
  );

  static final _gluedJsonInterfaceLine = RegExp(
    r'^(.+[}\]])[ \t]*(\[interface\])[ \t]*$',
    caseSensitive: false,
  );

  static final _profileMetaComment = RegExp(
    r'^[ \t]*#[ \t]*(?:(profile-title|profile_title|announce|profile-announce|support-url|profile-support-url|profile-web-page-url|profile-webpage-url|profile-update-interval|update-interval|new-url|new-domain|fallback-url|notification-subs-expire|subscription-userinfo)(?:[ \t]*:|[ \t]+)|(?:happ|incy|keqdroid|keqdis)://routing/)',
    caseSensitive: false,
  );

  static const _awgInterfaceKeys = {
    'privatekey',
    'listenport',
    'fwmark',
    'address',
    'dns',
    'mtu',
    'table',
    'preup',
    'postup',
    'predown',
    'postdown',
    'saveconfig',
    'reserved',
    'jc',
    'jmin',
    'jmax',
    's1',
    's2',
    's3',
    's4',
    'h1',
    'h2',
    'h3',
    'h4',
    'i1',
    'i2',
    'i3',
    'i4',
    'i5',
    'j1',
    'j2',
    'j3',
    'itime',
    'headerprotectionkey',
    'contentpaddingaddition',
    'rekeyaftertime',
    'rekeytimeout',
    'rejectaftertime',
    'keepalivetimeout',
    'maxhandshakeattempts',
    'randomtrailers',
    'disablecookies',
  };

  static const _awgPeerKeys = {
    'publickey',
    'presharedkey',
    'endpoint',
    'allowedips',
    'persistentkeepalive',
    'reserved',
  };

  static bool _hasNonEmptyAwgRemark(String trimmedComment) =>
      trimmedComment.replaceFirst(RegExp(r'^[#;]+'), '').trim().isNotEmpty;

  // панели дописывают [Interface]...[Peer]#имя прямо под список ссылок или JSON-массив
  static ({List<String> configs, String remaining}) extractInlineAwgConfigs(
    String text,
  ) {
    if (!text.contains('[') || !_interfaceHeaderHint.hasMatch(text)) {
      return (configs: const [], remaining: text);
    }

    final inputLines = <String>[];
    for (final rawLine in LineSplitter.split(text)) {
      final glued = _gluedJsonInterfaceLine.firstMatch(rawLine);
      if (glued != null &&
          !rawLine.trimLeft().startsWith('#') &&
          !rawLine.trimLeft().startsWith(';')) {
        inputLines.add(glued.group(1)!);
        inputLines.add(glued.group(2)!);
      } else {
        inputLines.add(rawLine);
      }
    }

    final configs = <String>[];
    final outside = <String>[];
    final block = <String>[];
    final trailingAfterPeer = <String>[];
    var inBlock = false;
    var sawPeer = false;
    var inPeer = false;

    void attachPrecedingRemarksFromOutside() {
      var scan = outside.length;
      var sawRemark = false;
      while (scan > 0) {
        final t = outside[scan - 1].trim();
        if (t.isEmpty) {
          scan--;
          continue;
        }
        if ((t.startsWith('#') || t.startsWith(';')) &&
            !_profileMetaComment.hasMatch(t) &&
            _hasNonEmptyAwgRemark(t)) {
          sawRemark = true;
          scan--;
          continue;
        }
        break;
      }
      if (!sawRemark) return;
      while (scan < outside.length && outside[scan].trim().isEmpty) {
        scan++;
      }
      block.addAll(outside.sublist(scan));
      outside.removeRange(scan, outside.length);
    }

    void flushBlock() {
      if (!inBlock) return;
      final finalized = _tryFinalizeAwgBlock(
        block,
        sawPeer: sawPeer,
        endedInPeer: inPeer,
      );
      if (finalized != null) {
        configs.add(finalized);
      } else {
        outside.addAll(block);
      }
      if (trailingAfterPeer.isNotEmpty) {
        outside.addAll(trailingAfterPeer);
        trailingAfterPeer.clear();
      }
      block.clear();
      inBlock = false;
      sawPeer = false;
      inPeer = false;
    }

    for (final rawLine in inputLines) {
      final trimmed = rawLine.trim();
      final lower = trimmed.toLowerCase();

      if (!inBlock) {
        if (lower == '[interface]') {
          inBlock = true;
          sawPeer = false;
          inPeer = false;
          attachPrecedingRemarksFromOutside();
          block.add(rawLine);
          continue;
        }
        outside.add(rawLine);
        continue;
      }

      if (lower == '[interface]') {
        flushBlock();
        inBlock = true;
        attachPrecedingRemarksFromOutside();
        block.add(rawLine);
        continue;
      }
      if (lower == '[peer]') {
        if (trailingAfterPeer.isNotEmpty) {
          block.addAll(trailingAfterPeer);
          trailingAfterPeer.clear();
        }
        sawPeer = true;
        inPeer = true;
        block.add(rawLine);
        continue;
      }
      if (trimmed.isEmpty) {
        (inPeer ? trailingAfterPeer : block).add(rawLine);
        continue;
      }
      if ((trimmed.startsWith('#') || trimmed.startsWith(';')) &&
          !_profileMetaComment.hasMatch(trimmed)) {
        (inPeer ? trailingAfterPeer : block).add(rawLine);
        continue;
      }
      if (_isAwgKeyValueLine(trimmed, inPeer: inPeer)) {
        if (trailingAfterPeer.isNotEmpty) {
          block.addAll(trailingAfterPeer);
          trailingAfterPeer.clear();
        }
        block.add(rawLine);
        continue;
      }

      flushBlock();
      outside.add(rawLine);
    }

    flushBlock();
    if (configs.isEmpty) return (configs: const [], remaining: text);
    return (configs: configs, remaining: outside.join('\n'));
  }

  static bool _isAwgKeyValueLine(String trimmed, {required bool inPeer}) {
    final eq = trimmed.indexOf('=');
    if (eq <= 0) return false;
    final key = trimmed.substring(0, eq).trim().toLowerCase();
    if (key.isEmpty) return false;
    return inPeer
        ? _awgPeerKeys.contains(key)
        : _awgInterfaceKeys.contains(key);
  }

  static String? _tryFinalizeAwgBlock(
    List<String> rawLines, {
    required bool sawPeer,
    required bool endedInPeer,
  }) {
    if (!sawPeer || rawLines.isEmpty) return null;
    var end = rawLines.length;
    while (end > 0 && rawLines[end - 1].trim().isEmpty) {
      end--;
    }
    if (end == 0) return null;
    final lines = rawLines.sublist(0, end);

    var hasLeadingRemark = false;
    for (final line in lines) {
      final t = line.trim();
      if (t.isEmpty) continue;
      if (t.toLowerCase() == '[interface]') break;
      if ((t.startsWith('#') || t.startsWith(';')) &&
          _hasNonEmptyAwgRemark(t)) {
        hasLeadingRemark = true;
        break;
      }
    }

    if (!hasLeadingRemark && endedInPeer) {
      final lastIdx = lines.length - 1;
      final last = lines[lastIdx];
      final eq = last.indexOf('=');
      final hash = eq >= 0 ? last.indexOf('#', eq + 1) : -1;
      if (hash > eq) {
        final rawFragment = last.substring(hash + 1).trim();
        final decoded = ProxyLink.decodeFragment(
          rawFragment,
        ).replaceAll(RegExp(r'\s+'), ' ').trim();
        lines[lastIdx] = last.substring(0, hash).trimRight();
        if (decoded.isNotEmpty) {
          lines.insert(0, '# $decoded');
        }
      }
    }

    final candidate = lines.join('\n').trim();
    try {
      AwgProfile.parse(candidate);
      return candidate;
    } on Object {
      return null;
    }
  }

  static final _base64Line = RegExp(r'^[A-Za-z0-9+/_=-]+$');

  static List<String> _collectTextVariants(String input) {
    // в релизе даже итеративный обход base64 и regex съедал стек, отсюда лимиты
    const maxVariants = 12;
    const maxQueueSize = 50;

    final queue = <String>[input];
    final seen = <String>{};
    final out = <String>[];

    int iterations = 0;
    const maxIterations = 200;

    while (queue.isNotEmpty &&
        out.length < maxVariants &&
        iterations < maxIterations) {
      iterations++;

      if (queue.length > maxQueueSize) {
        queue.clear();
        break;
      }

      final current = queue.removeAt(0).trim();
      if (current.isEmpty ||
          current.length > _maxVariantLength ||
          !seen.add(current)) {
        continue;
      }
      out.add(current);

      final html = _htmlUnescape(current);
      final js = _jsUnescape(html);
      final decoded = tryDecodeBase64Flexible(current);
      final decodedCompact = tryDecodeBase64Flexible(
        current.replaceAll(RegExp(r'\s+'), ''),
      );
      final uriDecoded = _tryUriDecode(current);

      final nextCandidates = [html, js, decoded, decodedCompact, uriDecoded]
          .whereType<String>()
          .where((s) => s.trim().isNotEmpty && !seen.contains(s.trim()))
          .take(4)
          .toList();

      queue.addAll(nextCandidates);
    }

    return out;
  }

  static String? _tryUriDecode(String input) {
    try {
      final decoded = Uri.decodeFull(input);
      return decoded == input ? null : decoded;
    } on Object {
      return null;
    }
  }

  static String? tryDecodeBase64Flexible(String input) {
    if (!_isBase64Text(input)) return null;
    final compact = input
        .replaceAll(RegExp(r'\s+'), '')
        .replaceAll('-', '+')
        .replaceAll('_', '/');
    if (compact.isEmpty) return null;

    final padded = switch (compact.length % 4) {
      2 => '$compact==',
      3 => '$compact=',
      _ => compact,
    };
    try {
      return const Utf8Decoder().convert(
        base64.decode(base64.normalize(padded)),
      );
    } on Object {
      return null;
    }
  }

  static String? _detectUnsupportedFormat(String content) {
    final text = content.trimLeft();
    final lower = text.toLowerCase();

    if (lower.startsWith('proxies:') ||
        lower.contains('\nproxies:') ||
        lower.startsWith('mixed-port:') ||
        lower.startsWith('proxy-providers:') ||
        lower.contains('\nproxy-providers:')) {
      final problem = CustomClashConfig.describeProblem(text);
      if (problem != null) return 'Clash subscription: $problem';
      final parsedClash = CustomClashConfig.tryParse(text);
      if (parsedClash != null) {
        final names = <String>[
          for (final p in parsedClash.proxies)
            if ((p['name']?.toString() ?? '').trim().isNotEmpty)
              p['name'].toString().trim().toLowerCase(),
        ];
        final hasNullRoute = parsedClash.proxies.any((p) {
          final s = CustomClashConfig.serverOf(p);
          return s.address.isEmpty || _isNullRouteEndpoint(s.address, s.port);
        });
        final gate = _detectGateMessageFromNames(
          names,
          hasNullRouteEndpoint: hasNullRoute,
        );
        if (gate != null) return gate;
      }
      return 'Clash subscription returned a config without a server address. '
          'This is usually a provider stub: check subscription status and '
          'HWID binding in the provider panel.';
    }

    if (SingboxOutbounds.looksLike(text)) {
      final translated = SingboxOutbounds.translate(text).links;
      if (translated.isNotEmpty) {
        final gate = _detectProviderGateMessage(translated);
        if (gate != null) return gate;
        if (translated.any(_isHwidGateConfig)) {
          return 'Subscription contains only service links. Provider asks to enable/bind HWID for this client.';
        }
      }
      final gateFromTags = _detectSingboxStubGate(text);
      if (gateFromTags != null) return gateFromTags;
      return SingboxOutbounds.describeProblem(text) ??
          SingboxOutbounds.noServers;
    }

    if (text.startsWith('{') || text.startsWith('[')) {
      try {
        final parsed = jsonDecode(text);
        if (parsed is Map<String, dynamic>) {
          final keys = parsed.keys.map((k) => k.toLowerCase()).toSet();
          if (keys.contains('outbounds') ||
              keys.contains('inbounds') ||
              keys.contains('proxies')) {
            final xray = CustomXrayConfig.tryParse(text);
            if (xray != null) {
              final remark = xray.remarks.trim().toLowerCase();
              final gate = remark.isEmpty
                  ? null
                  : _detectGateMessageFromNames(
                      [remark],
                      hasNullRouteEndpoint:
                          xray.address.isEmpty ||
                          _isNullRouteEndpoint(xray.address, xray.port),
                    );
              if (gate != null) return gate;
              return 'Subscription returned an Xray config without a server address. '
                  'This is usually a provider stub: check subscription status and '
                  'HWID binding in the provider panel.';
            }
            return 'Unsupported subscription format: JSON config '
                '(only Xray, sing-box and Clash configs are supported)';
          }
        } else if (parsed is List && parsed.isNotEmpty) {
          final rawXrays = CustomXrayConfig.extractConfigs(text);
          if (rawXrays.isNotEmpty) {
            final parsedXrays = [
              for (final r in rawXrays) ?CustomXrayConfig.tryParse(r),
            ];
            final names = [
              for (final x in parsedXrays)
                if (x.remarks.trim().isNotEmpty) x.remarks.trim().toLowerCase(),
            ];
            final hasNullRoute = parsedXrays.any(
              (x) =>
                  x.address.isEmpty || _isNullRouteEndpoint(x.address, x.port),
            );
            final gate = _detectGateMessageFromNames(
              names,
              hasNullRouteEndpoint: hasNullRoute,
            );
            if (gate != null) return gate;
            return 'Subscription returned an Xray config without a server address. '
                'This is usually a provider stub: check subscription status and '
                'HWID binding in the provider panel.';
          }
          return 'Unsupported subscription format: JSON array config';
        }
      } on Object {
        // не json, ниже общий текст ошибки
      }
    }
    return null;
  }

  static List<String> _extractConfigsFromStructuredContent(
    String content, {
    bool filterMetadataNames = true,
  }) {
    final found = <String>{};

    final trimmed = content.trimLeft();
    if (trimmed.startsWith('{') || trimmed.startsWith('[')) {
      try {
        final parsed = jsonDecode(content);
        _walkStructured(
          parsed,
          found,
          filterMetadataNames: filterMetadataNames,
        );
      } on Object {
        // не json
      }
    }

    final (:proxies, :groups, :standalone) = _extractYamlLikeProxies(content);
    for (final proxy in proxies) {
      final config = _clashNodeConfig(
        proxy,
        proxies,
        groups: groups,
        standalone: standalone,
        filterMetadataNames: filterMetadataNames,
      );
      if (config != null) found.add(config);
    }

    return found.toList();
  }

  // файл и буфер раскладываются по узлам так же, как подписка; профиль на proxy-providers остаётся целым
  static List<String> clashNodeConfigs(String content) {
    final clash = CustomClashConfig.tryParse(content);
    if (clash == null || CustomClashConfig.usesProviderNodes(clash.map)) {
      return const [];
    }
    final proxies = clash.proxies;
    final groups = _groupsOf(clash.map);
    return {
      for (final proxy in proxies)
        ?_clashNodeConfig(proxy, proxies, groups: groups, standalone: true),
    }.toList();
  }

  // узлы профиля с группами: мимо parseBody, он обходит шаблон (JSON) как sing-box и теряет поля узла
  static List<String> clashTemplateNodes(String template) {
    final clash = CustomClashConfig.tryParse(template);
    if (clash == null) return const [];
    final proxies = clash.proxies;
    final groups = _groupsOf(clash.map);
    final standalone = !CustomClashConfig.usesProviderNodes(clash.map);
    return {
      for (final proxy in proxies)
        ?_clashNodeConfig(
          proxy,
          proxies,
          groups: groups,
          standalone: standalone,
        ),
    }.toList();
  }

  // ссылки у этих типов нет, узел исполняет mihomo; список по adapter/parser.go 1.19.32 без вырезанных сборкой
  static const _mihomoOnlyTypes = {
    'snell',
    'hysteria',
    'wireguard',
    'shadowquic',
    'gost-relay',
    'ssh',
    'sudoku',
    'masque',
    'trusttunnel',
    'openvpn',
    'socks5',
    'http',
  };

  static String? _clashNodeConfig(
    Map<String, dynamic> node,
    List<Map<String, dynamic>> all, {
    List<Map<String, dynamic>> groups = const [],
    required bool standalone,
    bool filterMetadataNames = true,
  }) {
    final uri = _proxyMapToUri(node, encodeAnytlsColon: !standalone);
    if (uri != null) {
      if (_isMetadataConfig(uri, filterMetadataNames: filterMetadataNames)) {
        return null;
      }
      return _linkKeepsNode(node, uri)
          ? uri
          : _singleNodeClash(node, all, groups) ?? uri;
    }
    if (!standalone) return null;
    final type = node['type']?.toString().trim().toLowerCase() ?? '';
    if (!_mihomoOnlyTypes.contains(type)) return null;
    final server = CustomClashConfig.serverOf(node);
    if (server.address.isEmpty ||
        _isNullRouteEndpoint(server.address, server.port) ||
        (filterMetadataNames &&
            _isMetadataRemark(node['name']?.toString()))) {
      return null;
    }
    return _singleNodeClash(node, all, groups);
  }

  static List<Map<String, dynamic>> _groupsOf(Map<String, dynamic> map) {
    final raw = map['proxy-groups'];
    return [
      if (raw is List)
        for (final group in raw)
          if (group is Map) group.cast<String, dynamic>(),
    ];
  }

  // skip-cert-verify ссылка не несёт намеренно (_applyTransport), name и udp генератор пишет свои
  static const _nodeKeysLinkMayDrop = {'name', 'skip-cert-verify', 'udp'};

  // ссылка обязана довезти до ядра всё, что нёс узел, а пин, token tuic, ss-opts и dialer-proxy терялись молча;
  // сверяем обратным ходом через генератор mihomo
  static bool _linkKeepsNode(Map<String, dynamic> node, String link) =>
      _keysLinkLoses(node, link).isEmpty;

  @visibleForTesting
  static List<String> keysLinkLoses(Map<String, dynamic> node) {
    final link = _proxyMapToUri(node);
    return link == null ? const ['<no link>'] : _keysLinkLoses(node, link);
  }

  static List<String> _keysLinkLoses(Map<String, dynamic> node, String link) {
    final Map<String, dynamic> back;
    try {
      back = MihomoConfigGen.buildProxies(link).first;
    } on Object {
      return const ['<link refused>'];
    }
    return [
      for (final MapEntry(:key, :value) in node.entries)
        if (!_nodeKeysLinkMayDrop.contains(key) && !_carried(value, back[key]))
          key,
    ];
  }

  // всё заданное в узле есть и в результате, добавленное генератором потерей не считается (флаг постквантового
  // ключа); пусто, false и 0 у mihomo читаются как не задано, а числа в YAML бывают строками
  static bool _carried(Object? want, Object? got) {
    bool unset(Object? v) =>
        v == null ||
        v == false ||
        v == '' ||
        v == 0 ||
        v == '0' ||
        (v is Iterable && v.isEmpty) ||
        (v is Map && v.isEmpty);
    if (unset(want)) return true;
    if (want is Map) {
      if (got is! Map) return false;
      return want.entries.every((e) => _carried(e.value, got[e.key]));
    }
    if (want is List) {
      if (got is! List || got.length != want.length) return false;
      for (var i = 0; i < want.length; i++) {
        if (!_carried(want[i], got[i])) return false;
      }
      return true;
    }
    return want.toString() == got?.toString();
  }

  // так узел исполняет mihomo целиком, как v2rayN, FlClash и Clash Verge исполняют Clash
  static String? _singleNodeClash(
    Map<String, dynamic> node,
    List<Map<String, dynamic>> all,
    List<Map<String, dynamic>> groups,
  ) {
    final name = node['name']?.toString().trim() ?? '';
    if (name.isEmpty) return null;
    final hops = CustomClashConfig.withHops(node, all, groups);
    if (hops == null) return null;
    return jsonEncode({
      'name': name,
      'proxies': hops.proxies,
      if (hops.groups.isNotEmpty) 'proxy-groups': hops.groups,
      'rules': ['MATCH,$name'],
    });
  }

  // итеративно: рекурсия переполняла стек на глубоких json
  static void _walkStructured(
    Object? node,
    Set<String> found, {
    bool filterMetadataNames = true,
  }) {
    const maxTotalNodes = 5000;
    const maxQueueSize = 200;
    const maxDepth = 8;

    // в очередь идут только списки и объекты: строки из сотни узлов переполняли её,
    // и обрезка выкидывала ещё не разобранные узлы, из ста доходило 25
    final queue = <(Object, int)>[];
    final seen = <Object>{};

    void readString(String value, int depth, bool isDirect) {
      if (depth > maxDepth) return;
      if (isDirect) {
        for (final uri in _extractUriLinks(value)) {
          if (!_isMetadataConfig(
            uri,
            filterMetadataNames: filterMetadataNames,
          )) {
            found.add(uri);
          }
        }
      } else if (depth <= 2) {
        for (final v in _collectTextVariants(value)) {
          for (final uri in _extractUriLinks(v)) {
            if (!_isMetadataConfig(
              uri,
              filterMetadataNames: filterMetadataNames,
            )) {
              found.add(uri);
            }
          }
        }
      }
    }

    if (node is String) {
      readString(node, 0, false);
    } else if (node is List || node is Map) {
      queue.add((node!, 0));
    }

    int iterations = 0;
    const maxIterations = 1000;

    while (queue.isNotEmpty &&
        found.length < maxTotalNodes &&
        iterations < maxIterations) {
      iterations++;

      if (queue.length > maxQueueSize) {
        queue.removeRange(
          0,
          (queue.length - maxQueueSize ~/ 2).clamp(1, queue.length),
        );
      }

      final (current, depth) = queue.removeAt(0);

      if (depth > maxDepth) continue;

      if (current is List) {
        final itemsToProcess = current.take(100);
        for (final item in itemsToProcess) {
          if (item is String) {
            if (seen.add(item)) readString(item, depth + 1, false);
          } else if ((item is List || item is Map) &&
              seen.add(item as Object)) {
            queue.add((item, depth + 1));
          }
        }
        continue;
      }

      if (current is Map) {
        final map = <String, dynamic>{};
        current.forEach((k, v) {
          map[k.toString()] = v;
        });

        final uri = _proxyMapToUri(map, encodeAnytlsColon: true);
        if (uri != null &&
            !_isMetadataConfig(
              uri,
              filterMetadataNames: filterMetadataNames,
            )) {
          found.add(uri);
        }

        var entriesAdded = 0;
        for (final entry in map.entries.take(50)) {
          final value = entry.value;
          if (value is String) {
            final isLikelyConfig =
                value.startsWith('vless://') ||
                value.startsWith('vmess://') ||
                value.startsWith('ss://') ||
                value.startsWith('trojan://') ||
                value.startsWith('http://') ||
                value.startsWith('https://');
            if (seen.add(value)) {
              readString(value, depth + 1, isLikelyConfig);
              entriesAdded++;
              if (entriesAdded >= 20) break;
            }
          } else if ((value is List || value is Map) &&
              seen.add(value as Object)) {
            queue.add((value, depth + 1));
            entriesAdded++;
            if (entriesAdded >= 20) break;
          }
        }
      }
    }
  }

  // узлы неизвестного типа молча пропадали, и подписка на 20 серверов приезжала как 12
  static Map<String, int> unsupportedClashNodes(String content) {
    final counts = <String, int>{};
    final (:proxies, :groups, :standalone) = _extractYamlLikeProxies(content);
    for (final proxy in proxies) {
      if (_proxyMapToUri(proxy) != null) continue;
      if (_clashNodeConfig(
            proxy,
            proxies,
            groups: groups,
            standalone: standalone,
          ) !=
          null) {
        continue;
      }
      final type = (proxy['type'] ?? proxy['protocol'] ?? '')
          .toString()
          .trim()
          .toLowerCase();
      final key = type.isEmpty ? 'unknown' : type;
      counts[key] = (counts[key] ?? 0) + 1;
    }
    return counts;
  }

  static String? skippedNodesSummary(Map<String, int> counts) {
    if (counts.isEmpty) return null;
    final parts = counts.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    return parts.map((e) => '${e.value} of type ${e.key}').join(', ');
  }

  // standalone: узел без ссылки можно отдать mihomo одного. Строчный разбор теряет вложенные карты (amnezia-wg-option),
  // а у профиля на proxy-providers вынутый socks5 заслонил бы узлы провайдера, и профиль целиком уже не собрался бы
  static ({
    List<Map<String, dynamic>> proxies,
    List<Map<String, dynamic>> groups,
    bool standalone,
  })
  _extractYamlLikeProxies(String content) {
    final parsed = CustomClashConfig.tryParse(content);
    if (parsed != null && parsed.proxies.isNotEmpty) {
      return (
        proxies: parsed.proxies,
        groups: _groupsOf(parsed.map),
        standalone: !CustomClashConfig.usesProviderNodes(parsed.map),
      );
    }
    return (
      proxies: _scanYamlLikeProxies(content),
      groups: const [],
      standalone: false,
    );
  }

  static List<Map<String, dynamic>> _scanYamlLikeProxies(String content) {
    final lines = LineSplitter.split(content).toList();
    final proxies = <Map<String, dynamic>>[];
    Map<String, dynamic>? current;
    var inProxiesSection = false;

    for (final raw in lines) {
      final line = raw.replaceAll('\t', '  ');
      final trimmed = line.trim();
      if (trimmed.isEmpty || trimmed.startsWith('#')) continue;

      if (trimmed.toLowerCase() == 'proxies:') {
        inProxiesSection = true;
        current = null;
        continue;
      }
      if (!inProxiesSection) continue;
      if (!line.startsWith(' ') && !trimmed.startsWith('- ')) {
        if (current != null && current.isNotEmpty) proxies.add(current);
        current = null;
        inProxiesSection = false;
        continue;
      }
      if (trimmed.startsWith('- ')) {
        if (current != null && current.isNotEmpty) proxies.add(current);
        current = <String, dynamic>{};
        final rest = trimmed.substring(2).trim();
        if (rest.contains(':')) {
          final idx = rest.indexOf(':');
          current[_cleanKey(rest.substring(0, idx))] = _cleanYamlValue(
            rest.substring(idx + 1),
          );
        }
        continue;
      }
      if (current == null || !trimmed.contains(':')) continue;
      final idx = trimmed.indexOf(':');
      final key = _cleanKey(trimmed.substring(0, idx));
      final val = _cleanYamlValue(trimmed.substring(idx + 1));
      current[key] = val;
    }
    if (current != null && current.isNotEmpty) proxies.add(current);
    return proxies;
  }

  static String _cleanKey(String input) => input.trim().toLowerCase();

  static String _cleanYamlValue(String input) {
    final v = input.trim();
    if (v.length >= 2 &&
        ((v.startsWith('"') && v.endsWith('"')) ||
            (v.startsWith("'") && v.endsWith("'")))) {
      return v.substring(1, v.length - 1).trim();
    }
    return v;
  }

  // без вложенных карт ссылка теряет ключ REALITY и имя grpc-сервиса, собирается и молча не подключается
  static Map<String, String> _flattenClashProxy(Map<String, dynamic> raw) {
    final map = <String, String>{};
    String text(Object? v) {
      if (v == null) return '';
      if (v is List) return v.map((e) => e?.toString().trim() ?? '').join(',');
      return v.toString().trim();
    }

    void put(String key, Object? value) {
      final v = text(value);
      if (v.isNotEmpty && (map[key] ?? '').isEmpty) map[key] = v;
    }

    raw.forEach((k, v) {
      if (v is Map || v is List) {
        if (v is List) put(k.toLowerCase(), v);
        return;
      }
      put(k.toLowerCase(), v);
    });

    Map<String, dynamic>? nested(String key) {
      final value = raw[key];
      return value is Map ? value.cast<String, dynamic>() : null;
    }

    final ws = nested('ws-opts');
    if (ws != null) {
      put('path', ws['path']);
      put('ed', ws['max-early-data']);
      put('eh', ws['early-data-header-name']);
      final headers = ws['headers'];
      if (headers is Map) {
        for (final entry in headers.entries) {
          if (entry.key.toString().toLowerCase() == 'host') {
            put('host', entry.value);
          }
        }
      }
    }
    final http = nested('http-opts') ?? nested('h2-opts');
    if (http != null) {
      put('method', http['method']);
      final path = http['path'];
      put('path', path is List && path.isNotEmpty ? path.first : path);
      // у h2-opts host полем, у http-opts только заголовком (HTTPOptions в adapter/outbound/vmess.go)
      var host = http['host'] ?? http['Host'];
      final headers = http['headers'];
      if (host == null && headers is Map) {
        for (final entry in headers.entries) {
          if (entry.key.toString().toLowerCase() == 'host') host = entry.value;
        }
      }
      put('host', host is List && host.isNotEmpty ? host.first : host);
    }
    final grpc = nested('grpc-opts');
    if (grpc != null) put('servicename', grpc['grpc-service-name']);
    final reality = nested('reality-opts');
    if (reality != null) {
      put('pbk', reality['public-key']);
      put('sid', reality['short-id']);
      // spx не пишем: у Clash такого поля нет, раньше сюда уезжал флаг support-x25519mlkem768
    }
    final xhttp = nested('xhttp-opts');
    if (xhttp != null) {
      put('path', xhttp['path']);
      put('host', xhttp['host']);
      put('mode', xhttp['mode']);
    }
    final ech = nested('ech-opts');
    if (ech != null) put('ech', ech['config']);
    final plugin = nested('plugin-opts');
    if (plugin != null) {
      final name = text(raw['plugin']);
      if (name.isNotEmpty) {
        final parts = <String>[
          name == 'obfs' ? 'obfs-local' : name,
          if (name == 'obfs') ...[
            if (text(plugin['mode']).isNotEmpty) 'obfs=${text(plugin['mode'])}',
            if (text(plugin['host']).isNotEmpty)
              'obfs-host=${text(plugin['host'])}',
          ] else ...[
            if (plugin['tls'] == true) 'tls',
            if (text(plugin['mode']).isNotEmpty) 'mode=${text(plugin['mode'])}',
            if (text(plugin['host']).isNotEmpty) 'host=${text(plugin['host'])}',
            if (text(plugin['path']).isNotEmpty) 'path=${text(plugin['path'])}',
          ],
        ];
        // не put: в plugin уже лежит имя, а нужна вся строка
        if (parts.length > 1) map['plugin'] = parts.join(';');
      }
    }

    put('fp', raw['client-fingerprint']);
    put('sni', raw['servername']);
    return map;
  }

  // битый узел (server: 82164024@ca.tronsg.com в публичном списке) ронял Uri, а с ним и всю подписку
  static String? _proxyMapToUri(
    Map<String, dynamic> raw, {
    bool encodeAnytlsColon = false,
  }) {
    try {
      return _proxyMapToUriOrThrow(raw, encodeAnytlsColon: encodeAnytlsColon);
    } on FormatException {
      return null;
    } on ArgumentError {
      return null;
    }
  }

  static String? _proxyMapToUriOrThrow(
    Map<String, dynamic> raw, {
    bool encodeAnytlsColon = false,
  }) {
    final map = _flattenClashProxy(raw);

    String pick(List<String> keys) {
      for (final k in keys) {
        final v = map[k];
        if (v != null && v.isNotEmpty) return v;
      }
      return '';
    }

    final type = pick(['type', 'protocol']).toLowerCase();
    final host = pick(['server', 'address', 'add', 'host']);
    final port = int.tryParse(pick(['port', 'server_port'])) ?? 0;
    final name = pick(['name', 'ps', 'remark', 'remarks']);
    final fragment = name.isNotEmpty ? '#${Uri.encodeComponent(name)}' : '';

    if (type == 'vmess' ||
        (type.isEmpty &&
            map.containsKey('uuid') &&
            map.containsKey('cipher'))) {
      final id = pick(['uuid', 'id']);
      if (host.isEmpty || port <= 0 || id.isEmpty) return null;
      final query = {
        ..._clashTransportQuery(pick),
        ..._clashSecurityQuery(pick),
      };
      if (query['security'] == 'reality') return null;
      // security у vmess бывает шифром (auto, aes-128-gcm), поэтому TLS сперва по tls
      query['security'] = _normalizeTlsValue(pick(['tls', 'security']));
      final header = pick(['header', 'header_type']);
      if (header.isNotEmpty && header != 'none') {
        query.putIfAbsent('headerType', () => header);
      }
      return vmessJsonLink(
        name: name,
        host: host,
        port: port,
        uuid: id,
        alterId: int.tryParse(pick(['alterid', 'alter_id', 'aid'])) ?? 0,
        cipher: pick(['cipher', 'scy']),
        query: query,
      );
    }

    if (type == 'vless') {
      final id = pick(['uuid', 'id']);
      if (host.isEmpty || port <= 0 || id.isEmpty) return null;
      final query = <String, String>{
        ..._clashTransportQuery(pick),
        ..._clashSecurityQuery(pick),
      };
      final uri = Uri(
        scheme: 'vless',
        userInfo: id,
        host: host,
        port: port,
        queryParameters: query.isEmpty ? null : query,
        fragment: name,
      );
      return uri.toString();
    }

    if (type == 'trojan') {
      final password = pick(['password', 'passwd', 'pass']);
      if (host.isEmpty || port <= 0 || password.isEmpty) return null;
      final query = <String, String>{
        ..._clashTransportQuery(pick),
        ..._clashSecurityQuery(pick, defaultSecurity: 'tls'),
      };
      final uri = Uri(
        scheme: 'trojan',
        userInfo: userInfoForUri(password),
        host: host,
        port: port,
        queryParameters: query.isEmpty ? null : query,
        fragment: name,
      );
      return uri.toString();
    }

    if (type == 'ss' || type == 'shadowsocks') {
      final cipher = pick(['cipher', 'method']);
      final password = pick(['password', 'passwd', 'pass']);
      if (host.isEmpty || port <= 0 || cipher.isEmpty || password.isEmpty) {
        return null;
      }
      final userInfo = base64Url
          .encode(utf8.encode('$cipher:$password'))
          .replaceAll('=', '');
      final query = <String, String>{
        if (pick(['plugin']).isNotEmpty) 'plugin': pick(['plugin']),
        if (pick(['udp-over-tcp']).toLowerCase() == 'true') 'uot': '1',
        if (pick(['udp-over-tcp-version']).isNotEmpty)
          'udp-over-tcp-version': pick(['udp-over-tcp-version']),
      };
      final tail = query.isEmpty ? '' : '?${Uri(queryParameters: query).query}';
      final bracketedHost = host.contains(':') && !host.startsWith('[')
          ? '[$host]'
          : host;
      return 'ss://$userInfo@$bracketedHost:$port$tail$fragment';
    }

    if (type == 'ssr' || type == 'shadowsocksr') {
      final cipher = pick(['cipher', 'method']);
      final password = pick(['password', 'passwd', 'pass']);
      final obfs = pick(['obfs']);
      final ssrProtocol = pick(['protocol']);
      if (host.isEmpty ||
          port <= 0 ||
          cipher.isEmpty ||
          password.isEmpty ||
          obfs.isEmpty ||
          ssrProtocol.isEmpty) {
        return null;
      }
      return SsrLink(
        host: host,
        port: port,
        protocol: ssrProtocol,
        method: cipher,
        obfs: obfs,
        password: password,
        obfsParam: pick(['obfs-param', 'obfsparam']),
        protocolParam: pick(['protocol-param', 'protoparam']),
        remarks: name,
      ).encode();
    }

    if (type == 'tuic') {
      final uuid = pick(['uuid']);
      final token = pick(['token']);
      final password = pick(['password']);
      final userInfo = uuid.isNotEmpty
          ? '${Uri.encodeComponent(uuid)}:${Uri.encodeComponent(password)}'
          : Uri.encodeComponent(token);
      if (host.isEmpty || port <= 0 || (uuid.isEmpty && token.isEmpty)) {
        return null;
      }
      final query = <String, String>{
        if (pick(['sni', 'servername']).isNotEmpty)
          'sni': pick(['sni', 'servername']),
        if (pick(['alpn']).isNotEmpty) 'alpn': pick(['alpn']),
        if (pick(['congestion-controller']).isNotEmpty)
          'congestion_control': pick(['congestion-controller']),
        if (pick(['udp-relay-mode']).isNotEmpty)
          'udp_relay_mode': pick(['udp-relay-mode']),
        if (pick(['disable-sni']).toLowerCase() == 'true') 'disable_sni': '1',
      };
      return Uri(
        scheme: 'tuic',
        userInfo: userInfo,
        host: host,
        port: port,
        queryParameters: query.isEmpty ? null : query,
        fragment: name.isEmpty ? null : name,
      ).toString();
    }

    if (type == 'anytls') {
      final password = pick(['password', 'passwd', 'pass']);
      if (host.isEmpty || port <= 0 || password.isEmpty) return null;
      final query = <String, String>{
        if (pick(['sni', 'servername']).isNotEmpty)
          'sni': pick(['sni', 'servername']),
        if (pick(['alpn']).isNotEmpty) 'alpn': pick(['alpn']),
        if (pick(['client-fingerprint']).isNotEmpty)
          'fp': pick(['client-fingerprint']),
        // у anytls пин сертификата зовётся hpkp
        if (pick(['fingerprint']).isNotEmpty) 'hpkp': pick(['fingerprint']),
      };
      return Uri(
        scheme: 'anytls',
        userInfo: encodeAnytlsColon
            ? userInfoForUri(password).replaceAll(':', '%3A')
            : userInfoForUri(password),
        host: host,
        port: port,
        queryParameters: query.isEmpty ? null : query,
        fragment: name.isEmpty ? null : name,
      ).toString();
    }

    if (type == 'mieru') {
      final username = pick(['username']);
      final password = pick(['password', 'passwd', 'pass']);
      final transport = pick(['transport']);
      final portRange = pick(['port-range']);
      if (host.isEmpty ||
          username.isEmpty ||
          transport.isEmpty ||
          (port <= 0 && portRange.isEmpty)) {
        return null;
      }
      final query = <String, String>{
        'port': portRange.isNotEmpty ? portRange : '$port',
        'protocol': transport,
        if (pick(['multiplexing']).isNotEmpty)
          'multiplexing': pick(['multiplexing']),
        if (pick(['handshake-mode']).isNotEmpty)
          'handshake-mode': pick(['handshake-mode']),
        if (pick(['traffic-pattern']).isNotEmpty)
          'traffic-pattern': pick(['traffic-pattern']),
      };
      return Uri(
        scheme: 'mierus',
        userInfo:
            '${Uri.encodeComponent(username)}:'
            '${Uri.encodeComponent(password)}',
        host: host,
        queryParameters: query,
        fragment: name.isEmpty ? null : name,
      ).toString();
    }

    // hysteria у Clash всегда первая версия, у второй свой тип
    if (type == 'hysteria') return null;
    if (type == 'hysteria2' || type == 'hy2') {
      final auth = pick(['auth', 'password', 'psk', 'auth_str', 'auth-str']);
      if (host.isEmpty || port <= 0 || auth.isEmpty) return null;
      const scheme = 'hy2';
      // hysteria-аутбаунд xray 26+ принимает только version 2
      final query = <String, String>{'auth': auth, 'version': '2'};
      final sni = pick(['sni', 'servername', 'server_name']);
      if (sni.isNotEmpty) query['sni'] = sni;
      final insecure = pick([
        'insecure',
        'skip-cert-verify',
        'allow_insecure',
      ]).toLowerCase();
      if (insecure == '1' || insecure == 'true') query['insecure'] = '1';
      final obfs = pick(['obfs']);
      if (obfs.isNotEmpty) query['obfs'] = obfs;
      final obfsPass = pick(['obfs-password', 'obfs_password', 'obfspassword']);
      if (obfsPass.isNotEmpty) query['obfs-password'] = obfsPass;
      final minPkt = pick([
        'min-packet-size',
        'obfs-min-packet-size',
        'min_packet_size',
      ]);
      if (minPkt.isNotEmpty) query['obfs-min-packet-size'] = minPkt;
      final maxPkt = pick([
        'max-packet-size',
        'obfs-max-packet-size',
        'max_packet_size',
      ]);
      if (maxPkt.isNotEmpty) query['obfs-max-packet-size'] = maxPkt;
      final alpn = pick(['alpn']);
      if (alpn.isNotEmpty) query['alpn'] = alpn;
      final up = pick(['up', 'upmbps']);
      if (up.isNotEmpty) query['up'] = up;
      final down = pick(['down', 'downmbps']);
      if (down.isNotEmpty) query['down'] = down;
      final pin = pick(['pinSHA256', 'pinsha256', 'fingerprint']);
      if (pin.isNotEmpty) query['pinSHA256'] = pin;
      final ports = pick(['ports']);
      if (ports.isNotEmpty) query['mport'] = ports;
      final hop = pick(['hop-interval']);
      if (hop.isNotEmpty) query['hop-interval'] = hop;
      final uri = Uri(
        scheme: scheme,
        host: host,
        port: port,
        queryParameters: query,
        fragment: name.isNotEmpty ? name : null,
      );
      return uri.toString();
    }

    return null;
  }

  // type у Clash называет протокол узла, в транспорт он не годится
  static Map<String, String> _clashTransportQuery(
    String Function(List<String>) pick,
  ) {
    final query = <String, String>{};
    final network = pick(['network', 'net']);
    if (network.isNotEmpty) query['type'] = network;
    final path = pick(['path']);
    if (path.isNotEmpty) query['path'] = path;
    final wsHost = pick(['host']);
    if (wsHost.isNotEmpty) query['host'] = wsHost;
    final serviceName = pick(['servicename', 'grpc-service-name']);
    if (serviceName.isNotEmpty) query['serviceName'] = serviceName;
    final mode = pick(['mode']);
    if (mode.isNotEmpty) query['mode'] = mode;
    // network: http у Clash задаёт маскировку поверх tcp, в ссылке ей соответствуют tcp и headerType=http
    if (network.toLowerCase() == 'http') {
      query['type'] = 'tcp';
      query['headerType'] = 'http';
      final method = pick(['method']);
      if (method.isNotEmpty) query['method'] = method;
    }
    final ed = pick(['ed', 'max-early-data']);
    if (ed.isNotEmpty) query['ed'] = ed;
    final eh = pick(['eh', 'early-data-header-name']);
    if (eh.isNotEmpty) query['eh'] = eh;
    return query;
  }

  static Map<String, String> _clashSecurityQuery(
    String Function(List<String>) pick, {
    String defaultSecurity = '',
  }) {
    final query = <String, String>{};
    final pbk = pick(['pbk', 'public-key']);
    final security = pick(['security', 'tls']);
    final normalized = security.isNotEmpty
        ? _normalizeTlsValue(security)
        : defaultSecurity;
    if (pbk.isNotEmpty) {
      query['security'] = 'reality';
      query['pbk'] = pbk;
      final sid = pick(['sid', 'short-id']);
      if (sid.isNotEmpty) query['sid'] = sid;
    } else if (normalized.isNotEmpty) {
      query['security'] = normalized;
    }
    final sni = pick(['sni', 'servername']);
    if (sni.isNotEmpty) query['sni'] = sni;
    final fp = pick(['fp', 'client-fingerprint']);
    if (fp.isNotEmpty) query['fp'] = fp;
    final flow = pick(['flow']);
    if (flow.isNotEmpty) query['flow'] = flow;
    final alpn = pick(['alpn']);
    if (alpn.isNotEmpty) query['alpn'] = alpn;
    // fingerprint у Clash хранит пин сертификата, а отпечаток uTLS лежит в client-fingerprint
    final pin = pick(['fingerprint']);
    if (pin.isNotEmpty) query['pcs'] = pin;
    final verify = pick(['name-cert-verify']);
    if (verify.isNotEmpty) query['vcn'] = verify;
    final ech = pick(['ech']);
    if (ech.isNotEmpty) query['ech'] = ech;
    return query;
  }

  static String _normalizeTlsValue(String raw) {
    final v = raw.toLowerCase();
    if (v == '1' || v == 'true' || v == 'tls') return 'tls';
    if (v == 'reality') return 'reality';
    return 'none';
  }

  static List<String>? extractConfigsFromHtml(
    String html, {
    bool filterMetadataNames = true,
  }) {
    final candidates = <String>[];

    final blockMatches = RegExp(
      r'<(?:pre|code|textarea)[^>]*>([\s\S]*?)</(?:pre|code|textarea)>',
      caseSensitive: false,
    ).allMatches(html);
    for (final m in blockMatches) {
      final v = m.group(1);
      if (v != null && v.trim().isNotEmpty) candidates.add(v);
    }

    final scriptMatches = RegExp(
      r'<script[^>]*>([\s\S]*?)</script>',
      caseSensitive: false,
    ).allMatches(html);
    for (final m in scriptMatches) {
      final v = m.group(1);
      if (v != null && v.trim().isNotEmpty) candidates.add(v);
    }

    final jsMatches = RegExp(
      r'''(?:payload|subscription|subdata|content|data)\s*[:=]\s*["']([\s\S]*?)["']''',
      caseSensitive: false,
    ).allMatches(html);
    for (final m in jsMatches) {
      final v = m.group(1);
      if (v != null && v.trim().isNotEmpty) candidates.add(v);
    }

    final base64Like = RegExp(
      r'[A-Za-z0-9+/_=\r\n-]{300,}',
      caseSensitive: false,
    ).allMatches(html);
    for (final m in base64Like) {
      final v = m.group(0);
      if (v != null && v.trim().isNotEmpty) candidates.add(v);
    }

    candidates.add(html);

    for (final raw in candidates) {
      final variants = <String>{
        raw,
        _htmlUnescape(raw),
        _jsUnescape(_htmlUnescape(raw)),
      };
      for (final variant in variants) {
        // CPS-теги AmneziaWG (<b 0x...>, <rc N>, <rd N>, <r N>, <t>, <c>) не HTML-разметка
        final withBreaks = variant.replaceAll(
          RegExp(
            r'<(?:br\b[^>]*|/(?:p|div|li|tr|pre|code|textarea))\s*>',
            caseSensitive: false,
          ),
          '\n',
        );
        final cleaned = withBreaks
            .replaceAll(
              RegExp(
                r'<(?!\s*(?:b\s+(?:0x)?(?:[0-9a-f]{2})+\s*>|(?:r[cd]?|dz|wt)\s+\d+\s*>|(?:[tcd]|ds|wt|wr)\s*>))[^>]+>',
                caseSensitive: false,
              ),
              ' ',
            )
            .trim();
        if (cleaned.isEmpty) continue;

        final (configs: awg, :remaining) = extractInlineAwgConfigs(cleaned);
        final scan = awg.isEmpty ? cleaned : remaining.trim();

        final directLinks = _extractUriLinks(scan)
            .where(
              (c) => !_isMetadataConfig(
                c,
                filterMetadataNames: filterMetadataNames,
              ),
            )
            .toList();
        if (directLinks.isNotEmpty) {
          return [...directLinks, ...awg];
        }

        // без рекурсивного parseBody: в релизе он давал stack overflow
        final configs = scan.isEmpty
            ? const <String>[]
            : _parseBodyNoRecursion(
                scan,
                filterMetadataNames: filterMetadataNames,
              );
        if (configs.isNotEmpty || awg.isNotEmpty) {
          return [...configs, ...awg];
        }
      }
    }
    return null;
  }

  static List<String> _parseBodyNoRecursion(
    String content, {
    bool filterMetadataNames = true,
  }) {
    final original = content.trim();

    final custom = _extractCustomConfigs(
      original,
      filterMetadataNames: filterMetadataNames,
    );
    if (custom.isNotEmpty) return custom;

    final singleDecoded = tryDecodeBase64Flexible(original);
    if (singleDecoded != null && singleDecoded.trim().isNotEmpty) {
      final configs = _extractUrisDirectly(
        singleDecoded,
        filterMetadataNames: filterMetadataNames,
      );
      if (configs.isNotEmpty) return configs;
      final customDecoded = _extractCustomConfigs(
        singleDecoded,
        filterMetadataNames: filterMetadataNames,
      );
      if (customDecoded.isNotEmpty) return customDecoded;
    }

    if (singleDecoded != null) {
      final doubleDecoded = tryDecodeBase64Flexible(singleDecoded);
      if (doubleDecoded != null && doubleDecoded.trim().isNotEmpty) {
        final configs = _extractUrisDirectly(
          doubleDecoded,
          filterMetadataNames: filterMetadataNames,
        );
        if (configs.isNotEmpty) return configs;
      }
    }

    final directConfigs = _extractUrisDirectly(
      original,
      filterMetadataNames: filterMetadataNames,
    );
    if (directConfigs.isNotEmpty) return directConfigs;

    return const [];
  }

  static List<String> _extractUrisDirectly(
    String text, {
    bool filterMetadataNames = true,
  }) {
    final lines = LineSplitter.split(text)
        .map((l) => l.trim())
        .where(
          (l) =>
              l.isNotEmpty &&
              _isValidConfig(l) &&
              !_isMetadataConfig(l, filterMetadataNames: filterMetadataNames),
        )
        .toList();
    return lines;
  }

  static List<String> extractSubscriptionUrlsFromHtml(
    String html, {
    required String baseUrl,
  }) {
    final base = Uri.tryParse(baseUrl);
    if (base == null) return const [];

    final found = <String>{};
    final patterns = <RegExp>[
      RegExp(
        r'''(?:href|src|data-url)\s*=\s*["']([^"']+)["']''',
        caseSensitive: false,
      ),
      RegExp(
        r'''(?:fetch|axios\.get|open)\s*\(\s*["']([^"']+)["']''',
        caseSensitive: false,
      ),
      RegExp(
        r'''(?:window\.)?location(?:\.href)?\s*=\s*["']([^"']+)["']''',
        caseSensitive: false,
      ),
    ];

    for (final re in patterns) {
      for (final m in re.allMatches(html)) {
        final raw = (m.group(1) ?? '').trim();
        if (raw.isEmpty) continue;
        final unescaped = _htmlUnescape(raw).replaceAll(r'\/', '/');
        final resolved = base.resolve(unescaped).toString();
        final lower = resolved.toLowerCase();
        if (lower.endsWith('.js') ||
            lower.endsWith('.css') ||
            lower.endsWith('.png') ||
            lower.endsWith('.jpg') ||
            lower.endsWith('.svg') ||
            lower.contains('/login') ||
            lower.contains('/register')) {
          continue;
        }
        if (lower.contains('/sub') ||
            lower.contains('token=') ||
            lower.contains('subscription') ||
            lower.contains('/api/')) {
          found.add(resolved);
        }
      }
    }

    return found.take(8).toList();
  }

  static String _htmlUnescape(String input) {
    var s = input
        .replaceAll('&amp;', '&')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&quot;', '"')
        .replaceAll('&#39;', "'");

    s = s.replaceAllMapped(RegExp(r'&#(x?[0-9A-Fa-f]+);'), (m) {
      final token = m.group(1)!;
      final code = token.startsWith('x') || token.startsWith('X')
          ? int.tryParse(token.substring(1), radix: 16)
          : int.tryParse(token);
      if (code == null) return m.group(0)!;
      return String.fromCharCode(code);
    });
    return s;
  }

  static String _jsUnescape(String input) {
    var s = input
        .replaceAll(r'\/', '/')
        .replaceAll(r'\"', '"')
        .replaceAll(r"\'", "'")
        .replaceAll(r'\n', '\n')
        .replaceAll(r'\r', '\r')
        .replaceAll(r'\t', '\t');

    s = s.replaceAllMapped(RegExp(r'\\u([0-9A-Fa-f]{4})'), (m) {
      final code = int.tryParse(m.group(1)!, radix: 16);
      return code == null ? m.group(0)! : String.fromCharCode(code);
    });
    return s;
  }

  static List<String> _extractUriLinks(String text) {
    // пробел внутри ссылки допустим (имя сервера во fragment), режем по переводам строк.
    // lookbehind по символам схемы: иначе wss://host из html матчился как ss://host
    final matches = RegExp(
      r'''(?<![A-Za-z0-9+.\-])(?:vless|vmess|trojan|ss|ssr|hysteria2?|hy2|tuic|anytls|mierus|socks5h|socks5|socks|wireguard|wg|awg)://(?:(?!(?:vless|vmess|trojan|ssr|ss|hysteria2?|hy2|tuic|anytls|mierus|socks5h|socks5|socks|wireguard|wg|awg)://)[^\r\n<>"'])+''',
      caseSensitive: false,
    ).allMatches(text);
    final links = <String>[];
    for (final m in matches) {
      final raw = (m.group(0) ?? '').trim();
      if (raw.isEmpty) continue;
      final normalized = raw
          .replaceAll('&amp;', '&')
          .replaceAll('&#38;', '&')
          .replaceAll('\\/', '/');
      if (AwgUri.looksLikeUri(normalized)) {
        try {
          final conf = AwgUri.toConf(normalized);
          AwgProfile.parse(conf);
          links.add(conf);
        } catch (_) {}
        continue;
      }
      if (_isValidConfig(normalized)) {
        links.addAll(MieruLink.expand(normalized));
      }
    }
    return links.toSet().toList();
  }

  static String parsableUri(String raw) {
    final lower = raw.trimLeft().toLowerCase();
    if (!lower.startsWith('hysteria2://') &&
        !lower.startsWith('hy2://') &&
        !lower.startsWith('hysteria://')) {
      return raw;
    }
    return HysteriaLinkParams.splitPorts(raw).$1;
  }

  static bool _isValidHysteriaPortList(String mport) {
    final trimmed = mport.trim();
    if (trimmed.isEmpty) return true;
    for (final raw in trimmed.split(',')) {
      final part = raw.trim();
      if (part.isEmpty) return false;
      final dash = part.indexOf('-');
      if (dash < 0) {
        final p = int.tryParse(part);
        if (p == null || p < 1 || p > 65535) return false;
      } else {
        final segments = part.split('-');
        if (segments.length != 2) return false;
        final a = int.tryParse(segments[0].trim());
        final b = int.tryParse(segments[1].trim());
        if (a == null || b == null || a < 1 || b > 65535 || a > b) {
          return false;
        }
      }
    }
    return true;
  }

  static int _countAtInAuthority(String uriText) {
    final schemeEnd = uriText.indexOf('://');
    if (schemeEnd < 0) return 0;
    final rest = uriText.substring(schemeEnd + 3);
    final cut = rest.indexOf(RegExp(r'[/?#]'));
    final authority = cut >= 0 ? rest.substring(0, cut) : rest;
    var count = 0;
    for (var i = 0; i < authority.length; i++) {
      if (authority.codeUnitAt(i) == 0x40) count++;
    }
    return count;
  }

  static bool _isValidConfig(String s) {
    final trimmed = s.trim();
    final lower = trimmed.toLowerCase();
    // hysteria v1 не собирает ни одно ядро, а под общей схемой она выглядит рабочей
    if (HysteriaLinkParams.isV1(trimmed)) return false;
    if (lower.startsWith('ssr://')) {
      final ssr = SsrLink.tryParse(trimmed);
      return ssr != null && ssr.port >= 1 && ssr.port <= 65535;
    }
    if (lower.startsWith('mierus://')) {
      if (MieruLink.tryParse(trimmed) != null) return true;
      if (_countAtInAuthority(trimmed) != 1) return false;
      final uri = Uri.tryParse(trimmed);
      if (uri == null ||
          uri.host.trim().isEmpty ||
          !uri.hasPort ||
          uri.queryParameters.containsKey('port')) {
        return false;
      }
      final split = uri.userInfo.indexOf(':');
      if (split <= 0 || split >= uri.userInfo.length - 1) return false;
      final raw = RawShareUri.parse(trimmed);
      final port = int.tryParse(raw?.port ?? '');
      return port != null && port >= 1 && port <= 65535;
    }
    if (SocksLink.isSocks(trimmed)) {
      return SocksLink.tryParse(trimmed) != null;
    }
    if (lower.startsWith('vmess://')) {
      final json = ProxyLink.tryDecodeVmessJson(trimmed);
      if (json != null) {
        final host = (json['add'] ?? json['host'] ?? '').toString().trim();
        final port = int.tryParse((json['port'] ?? '').toString().trim());
        if (host.isEmpty || port == null) return false;
        if (_isNullRouteEndpoint(host, port) && port >= 0) return true;
        return port >= 1 && port <= 65535;
      }
      final atCount = _countAtInAuthority(trimmed);
      if (atCount > 1) return false;
      final uri = Uri.tryParse(trimmed);
      if (uri == null || uri.host.trim().isEmpty || !uri.hasPort) return false;
      final raw = RawShareUri.parse(trimmed);
      final port = int.tryParse(raw?.port ?? '');
      if (port == null) return false;
      if (_isNullRouteEndpoint(uri.host, port) && port >= 0) return true;
      return atCount == 1 &&
          uri.userInfo.trim().isNotEmpty &&
          port >= 1 &&
          port <= 65535;
    }
    if (lower.startsWith('hysteria://') ||
        lower.startsWith('hysteria2://') ||
        lower.startsWith('hy2://')) {
      if (_countAtInAuthority(trimmed) > 1) return false;
      final split = HysteriaLinkParams.splitPorts(trimmed).$1;
      final raw = RawShareUri.parse(split);
      if (raw == null || raw.host.trim().isEmpty) return false;
      if (raw.port.isNotEmpty && int.tryParse(raw.port) == null) return false;
      final parsed = ProxyLink.parseStandardUri(trimmed);
      if (parsed == null || parsed.host.isEmpty) return false;
      if (_isNullRouteEndpoint(parsed.host, parsed.port) && parsed.port >= 0) {
        return true;
      }
      if (parsed.port < 1 || parsed.port > 65535) return false;
      final params = HysteriaLinkParams.fromConfig(trimmed);
      if (!_isValidHysteriaPortList(params.mport)) return false;
      if (parsed.uri.userInfo.trim().isNotEmpty) return true;
      Map<String, String> qp;
      try {
        qp = parsed.uri.queryParameters;
      } catch (_) {
        qp = const {};
      }
      final auth = (qp['auth'] ?? qp['password'] ?? '').trim();
      return auth.isNotEmpty;
    }
    if (lower.startsWith('vless://') ||
        lower.startsWith('trojan://') ||
        lower.startsWith('ss://') ||
        lower.startsWith('tuic://') ||
        lower.startsWith('anytls://')) {
      final candidate = lower.startsWith('ss://')
          ? ProxyLink.tryNormalizeShadowsocks(trimmed)
          : trimmed;
      final atCount = _countAtInAuthority(candidate);
      if (atCount > 1) return false;
      final raw = RawShareUri.parse(candidate);
      if (raw == null || raw.host.trim().isEmpty) return false;
      if (raw.port.isNotEmpty && int.tryParse(raw.port) == null) return false;
      final parsed = ProxyLink.parseStandardUri(candidate);
      if (parsed == null || parsed.host.isEmpty) return false;
      if (_isNullRouteEndpoint(parsed.host, parsed.port) && parsed.port >= 0) {
        return true;
      }
      if (atCount != 1 || parsed.uri.userInfo.trim().isEmpty) return false;
      if (lower.startsWith('ss://')) {
        final rawUser = parsed.uri.userInfo.trim();
        if (!rawUser.contains(':') &&
            tryDecodeBase64Flexible(rawUser)?.contains(':') != true) {
          return false;
        }
      }
      return parsed.port >= 1 && parsed.port <= 65535;
    }
    return false;
  }

  static String? _detectSingboxStubGate(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return null;
      final outbounds = decoded['outbounds'];
      if (outbounds is! List) return null;
      const serviceTypes = {'selector', 'urltest', 'direct', 'block', 'dns'};
      final tags = <String>[];
      var hasNullRoute = false;
      for (final item in outbounds) {
        if (item is! Map) continue;
        final type = (item['type'] ?? '').toString().trim().toLowerCase();
        if (serviceTypes.contains(type)) continue;
        final host = (item['server'] ?? '').toString().trim();
        final port = int.tryParse((item['server_port'] ?? '').toString()) ?? 0;
        if (host.isEmpty || _isNullRouteEndpoint(host, port)) {
          hasNullRoute = true;
        }
        final tag = (item['tag'] ?? '').toString().trim().toLowerCase();
        if (tag.isNotEmpty) tags.add(tag);
      }
      return _detectGateMessageFromNames(
        tags,
        hasNullRouteEndpoint: hasNullRoute,
      );
    } on Object {
      return null;
    }
  }

  static ({String host, int port})? _extractConfigEndpoint(String raw) {
    try {
      final lower = raw.trimLeft().toLowerCase();
      if (lower.startsWith('ssr://')) {
        final ssr = SsrLink.tryParse(raw);
        if (ssr != null) return (host: ssr.host, port: ssr.port);
      }
      if (lower.startsWith('vmess://')) {
        final payload = raw.trim().substring('vmess://'.length).trim();
        final decoded = tryDecodeBase64Flexible(payload);
        if (decoded != null) {
          final j = jsonDecode(decoded);
          if (j is Map<String, dynamic>) {
            final host = (j['add'] ?? j['host'] ?? '').toString().trim();
            final port =
                int.tryParse((j['port'] ?? '').toString().trim()) ?? 0;
            if (host.isNotEmpty) return (host: host, port: port);
          }
        }
      }
      final uri = Uri.parse(parsableUri(raw));
      if (uri.host.isNotEmpty) return (host: uri.host, port: uri.port);
    } on Object {
      // не разобралось
    }
    return null;
  }

  static bool _isMetadataConfig(
    String raw, {
    bool filterMetadataNames = true,
  }) {
    final endpoint = _extractConfigEndpoint(raw);
    if (endpoint != null &&
        _isNullRouteEndpoint(endpoint.host, endpoint.port)) {
      return true;
    }
    if (!filterMetadataNames) return false;

    final name = _extractConfigName(raw);
    return _isMetadataRemark(name);
  }

  static bool _isMetadataRemark(String? name) {
    if (name == null || name.isEmpty) return false;
    final n = name.toLowerCase();

    const markers = <String>[
      'пользователь',
      'осталось дней',
      'серверов доступно',
      'оплата',
      'трафик',
      'до:',
      'remaining',
      'days left',
      'expire',
      'expires',
      'traffic',
      'user:',
    ];
    for (final m in markers) {
      if (n.contains(m)) return true;
    }
    return false;
  }

  static bool _isHwidGateConfig(String raw) {
    final name = _extractConfigName(raw)?.toLowerCase() ?? '';
    if (name.isEmpty) return false;
    return name.contains('hwid') ||
        name.contains('turn on hwid') ||
        name.contains('enable hwid') ||
        name.contains('bind hwid');
  }

  static String? _detectProviderGateMessage(List<String> lines) {
    final names = <String>[];
    var hasNullRouteEndpoint = false;
    for (final line in lines) {
      if (!_isValidConfig(line)) continue;
      final endpoint = _extractConfigEndpoint(line);
      if (endpoint != null &&
          _isNullRouteEndpoint(endpoint.host, endpoint.port)) {
        hasNullRouteEndpoint = true;
      }
      final name = (_extractConfigName(line) ?? '').toLowerCase();
      if (name.isNotEmpty) names.add(name);
    }
    return _detectGateMessageFromNames(
      names,
      hasNullRouteEndpoint: hasNullRouteEndpoint,
    );
  }

  static String? _detectGateMessageFromNames(
    List<String> names, {
    required bool hasNullRouteEndpoint,
  }) {
    if (names.isEmpty) return null;
    final joined = names.join(' | ');

    const deviceLimitMarkers = <String>[
      'device limit reached',
      'device limit exceeded',
      'devices limit reached',
      'devices limit exceeded',
      'max devices reached',
      'max-devices-reached',
      'too many devices',
      'лимит устройств исчерпан',
      'исчерпан лимит устройств',
      'превышен лимит устройств',
      'лимит устройств превышен',
      'достигнут лимит устройств',
      'лимит устройств достигнут',
    ];
    for (final marker in deviceLimitMarkers) {
      if (joined.contains(marker)) {
        return 'Provider reports device limit reached for this subscription. '
            'Remove old devices in provider panel or raise limit.';
      }
    }

    const trafficMarkers = <String>[
      'traffic limit reached',
      'quota exceeded',
      'out of traffic',
      'no traffic left',
      'лимит трафика',
      'трафик исчерпан',
      'закончился трафик',
      'достигнут лимит трафика',
      'трафик закончился',
    ];
    for (final marker in trafficMarkers) {
      if (joined.contains(marker)) {
        return 'Provider reports traffic limit reached for this subscription. '
            'Renew your plan or wait until quota resets.';
      }
    }

    const expiredMarkers = <String>[
      'subscription expired',
      'expired',
      'account expired',
      'истек',
      'истёк',
      'подписка истекла',
      'подписка истек',
    ];
    for (final marker in expiredMarkers) {
      if (joined.contains(marker)) {
        return 'Provider reports this subscription has expired.';
      }
    }

    const remnawaveMarkers = <String>[
      'remnawave',
      '→ remnawave',
      'service link',
      'service links',
      'null route',
    ];
    final hasRemnawaveMarker = remnawaveMarkers.any(joined.contains);
    const noHostsMarkers = <String>[
      'did you forget to add hosts',
      'no hosts found',
      'check hosts tab',
      'hosts tab',
    ];
    final hasNoHostsMarker = noHostsMarkers.any(joined.contains);
    if (hasNullRouteEndpoint && hasNoHostsMarker) {
      return 'Provider returned service links because no hosts are configured for this subscription. '
          'Open provider panel and add/assign hosts in the Hosts tab.';
    }
    if (hasNullRouteEndpoint && hasRemnawaveMarker) {
      return 'Provider returned service links (0.0.0.0:1) instead of real nodes. '
          'This usually means HWID is required but not bound/approved yet in provider panel.';
    }
    return null;
  }

  static String? _extractConfigName(String raw) {
    try {
      if (CustomXrayConfig.looksLikeJson(raw)) {
        final remarks = CustomXrayConfig.tryParse(raw)?.remarks ?? '';
        return remarks.isEmpty ? null : remarks;
      }

      if (raw.toLowerCase().startsWith('ssr://')) {
        final remarks = SsrLink.tryParse(raw)?.remarks.trim() ?? '';
        if (remarks.isNotEmpty) return remarks;
      }

      if (raw.startsWith('vmess://')) {
        final payload = raw.substring('vmess://'.length).trim();
        final decoded = tryDecodeBase64Flexible(payload);
        if (decoded != null) {
          final j = jsonDecode(decoded);
          if (j is Map<String, dynamic>) {
            final ps = (j['ps'] ?? '').toString().trim();
            if (ps.isNotEmpty) return ps;
          }
        }
      }

      final uri = Uri.parse(parsableUri(raw));
      final fragment = uri.fragment.trim();
      if (fragment.isEmpty) return null;
      return ProxyLink.decodeFragment(fragment).trim();
    } on Object {
      return null;
    }
  }

  static final _bodyUserInfoLine = RegExp(
    r'^[ \t]*#[ \t]*(?:x-)?(?:subscription-)?userinfo[ \t]*:[ \t]*(.+)$',
    caseSensitive: false,
    multiLine: true,
  );

  static ({int? usedBytes, int? totalBytes, DateTime? expiresAt})
  parseUserInfoString(String userInfo) {
    if (userInfo.isEmpty) {
      return (usedBytes: null, totalBytes: null, expiresAt: null);
    }
    int? upload, download, totalBytes;
    DateTime? expiresAt;
    for (final part in userInfo.split(';')) {
      final eqIdx = part.indexOf('=');
      if (eqIdx == -1) continue;
      final k = part.substring(0, eqIdx).trim().toLowerCase();
      final v = int.tryParse(part.substring(eqIdx + 1).trim());
      if (v == null) continue;
      switch (k) {
        case 'upload':
          if (v >= 0) upload = v;
        case 'download':
          if (v >= 0) download = v;
        case 'total':
          if (v >= 0) totalBytes = v;
        case 'expire':
          if (v > 0) {
            final dt = DateTime.fromMillisecondsSinceEpoch(v * 1000);
            if (dt.isAfter(DateTime(2000))) expiresAt = dt;
          }
      }
    }
    final usedBytes = (upload != null || download != null)
        ? (upload ?? 0) + (download ?? 0)
        : null;
    return (usedBytes: usedBytes, totalBytes: totalBytes, expiresAt: expiresAt);
  }

  static bool hasBodyUserInfoLine(String content) {
    final original = content.trim();
    if (_bodyUserInfoLine.hasMatch(original)) return true;
    final decoded = tryDecodeBase64Flexible(original);
    return decoded != null && _bodyUserInfoLine.hasMatch(decoded);
  }

  static ({int? usedBytes, int? totalBytes, DateTime? expiresAt})
  extractMetaFromBody(String content) {
    final remarks = <String>{};
    final original = content.trim();
    final candidates = <String>{original};

    final singleDecoded = tryDecodeBase64Flexible(original);
    if (singleDecoded != null && singleDecoded.trim().isNotEmpty) {
      candidates.add(singleDecoded);
      final doubleDecoded = tryDecodeBase64Flexible(singleDecoded);
      if (doubleDecoded != null && doubleDecoded.trim().isNotEmpty) {
        candidates.add(doubleDecoded);
      }
    }

    int? usedBytes;
    int? totalBytes;
    DateTime? expiresAt;

    for (final candidate in candidates) {
      for (final m in _bodyUserInfoLine.allMatches(candidate)) {
        final parsed = parseUserInfoString(m.group(1)!.trim());
        usedBytes ??= parsed.usedBytes;
        totalBytes ??= parsed.totalBytes;
        expiresAt ??= parsed.expiresAt;
      }
    }

    for (final candidate in candidates) {
      for (final rawLine in LineSplitter.split(candidate)) {
        final line = rawLine.trim();
        if (line.isEmpty || !_isValidConfig(line)) continue;
        final name = _extractConfigName(line);
        if (name != null && name.isNotEmpty) remarks.add(name);
      }
    }

    for (final remark in remarks) {
      expiresAt ??= _expiryIn(remark);

      final trafficMatch = RegExp(
        r'(\d+(?:[.,]\d+)?)\s*(kb|mb|gb|tb|кб|мб|гб|тб)\s*[/|]\s*(\d+(?:[.,]\d+)?|∞|infinity|unlimited)\s*(kb|mb|gb|tb|кб|мб|гб|тб)?',
        caseSensitive: false,
      ).firstMatch(remark);
      if (trafficMatch != null) {
        usedBytes ??= _toBytes(trafficMatch.group(1), trafficMatch.group(2));
        final totalRaw = (trafficMatch.group(3) ?? '').toLowerCase();
        if (totalRaw == '∞' ||
            totalRaw == 'infinity' ||
            totalRaw == 'unlimited') {
          totalBytes ??= 0;
        } else {
          totalBytes ??= _toBytes(
            trafficMatch.group(3),
            trafficMatch.group(4) ?? trafficMatch.group(2),
          );
        }
      } else {
        final usedOnly = RegExp(
          r'(?:used|usage|трафик|израсходовано)\D*(\d+(?:[.,]\d+)?)\s*(kb|mb|gb|tb|кб|мб|гб|тб)',
          caseSensitive: false,
        ).firstMatch(remark);
        if (usedOnly != null) {
          usedBytes ??= _toBytes(usedOnly.group(1), usedOnly.group(2));
        }
      }
    }

    return (usedBytes: usedBytes, totalBytes: totalBytes, expiresAt: expiresAt);
  }

  // соседняя цифра или точка отсекают куски IP: в 185.12.34.56 сидит 85.12.34
  static final _yearFirstDate = RegExp(
    r'(?<![\d.])(\d{4})[./-](\d{1,2})[./-](\d{1,2})(?!\d)(?!\.\d)',
  );
  static final _dayFirstDate = RegExp(
    r'(?<![\d.])(\d{1,2})[./-](\d{1,2})[./-](\d{4}|\d{2})(?!\d)(?!\.\d)',
  );

  static DateTime? _expiryIn(String remark) {
    final yearFirst = _yearFirstDate.firstMatch(remark);
    if (yearFirst != null) {
      final date = _validDate(
        int.parse(yearFirst[1]!),
        int.parse(yearFirst[2]!),
        int.parse(yearFirst[3]!),
      );
      if (date != null) return date;
    }
    final dayFirst = _dayFirstDate.firstMatch(remark);
    if (dayFirst == null) return null;
    var year = int.parse(dayFirst[3]!);
    if (year < 100) year += 2000;
    return _validDate(year, int.parse(dayFirst[2]!), int.parse(dayFirst[1]!));
  }

  // DateTime не бросает на 19-м месяце или 31 февраля, а молча переносит дату вперёд
  static DateTime? _validDate(int year, int month, int day) {
    if (year < 2000 || year > 2100 || month < 1 || month > 12 || day < 1) {
      return null;
    }
    final date = DateTime(year, month, day, 23, 59, 59);
    return date.month == month && date.day == day ? date : null;
  }

  static int? _toBytes(String? value, String? unitRaw) {
    if (value == null || unitRaw == null) return null;
    final v = double.tryParse(value.replaceAll(',', '.'));
    if (v == null) return null;
    final unit = unitRaw.toLowerCase();
    final multiplier = switch (unit) {
      'kb' || 'кб' => 1024.0,
      'mb' || 'мб' => 1024.0 * 1024.0,
      'gb' || 'гб' => 1024.0 * 1024.0 * 1024.0,
      'tb' || 'тб' => 1024.0 * 1024.0 * 1024.0 * 1024.0,
      _ => 0.0,
    };
    if (multiplier == 0.0) return null;
    return (v * multiplier).round();
  }
}
