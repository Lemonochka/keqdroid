import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:keqdroid/models/server_item.dart';
import 'package:keqdroid/services/subscription_body_parser.dart';
import 'package:keqdroid/utils/clash_template.dart';
import 'package:keqdroid/utils/custom_clash_config.dart';
import 'package:keqdroid/utils/mihomo_config_gen.dart';
import 'package:keqdroid/models/app_settings.dart';
import 'package:keqdroid/tunnel/vpn_backend.dart';
import 'package:keqdroid/utils/vpn_core_support.dart';

String _fixture(String name) =>
    File('test/fixtures/subscription_payloads/$name').readAsStringSync();

Map<String, dynamic> _group(Map<String, dynamic> config, String name) =>
    (config['proxy-groups'] as List).cast<Map<String, dynamic>>().firstWhere(
      (g) => g['name'] == name,
    );

void main() {
  final body = _fixture('clash-template-groups.txt');

  group('разбор шаблона', () {
    test('главная группа это цель MATCH, переключать можно только select', () {
      final template = ClashTemplate.fromBody(body)!;
      expect(template.mainGroup, 'Основной');
      expect(
        [for (final g in template.groups) g.name],
        ['Недоступные сайты', 'YouTube'],
        reason:
            'fallback выбирает ядро, hidden автор спрятал, главная уходит в список серверов',
      );
    });

    test('состав группы собирается как у ядра: include-all по filter', () {
      final template = ClashTemplate.fromBody(body)!;
      final youtube = template.groups.firstWhere((g) => g.name == 'YouTube');
      expect(youtube.members, ['🇩🇪 Germany', '🇫🇮 Finland']);
      expect(youtube.fromProviders, isTrue);
      final blocked = template.groups.firstWhere(
        (g) => g.name == 'Недоступные сайты',
      );
      expect(blocked.members.first, 'Любой доступный');
      expect(template.kindOf('Любой доступный'), ClashMemberKind.group);
      expect(template.kindOf('DIRECT'), ClashMemberKind.direct);
      expect(template.kindOf('🇫🇮 Finland'), ClashMemberKind.node);
    });

    test(
      'шаблон Remnawave по умолчанию, одна группа на все узлы, не хранится',
      () {
        const remnawave = '''
proxies:
  - {name: a, type: ss, server: a.example.com, port: 443, cipher: aes-128-gcm, password: p}
  - {name: b, type: ss, server: b.example.com, port: 443, cipher: aes-128-gcm, password: p}
proxy-groups:
  - name: '→ Remnawave'
    type: 'select'
    proxies: [a, b]
rules:
  - MATCH,→ Remnawave
''';
        expect(ClashTemplate.fromBody(remnawave), isNull);
      },
    );

    test(
      'с relay это не шаблон: ядро отказало бы всему конфигу, а узлами подписка работает',
      () {
        final relay = '$body\n'.replaceFirst(
          'proxy-groups:\n',
          'proxy-groups:\n  - {name: Цепочка, type: relay, proxies: [🇩🇪 Germany, 🇫🇮 Finland]}\n',
        );
        expect(relay, contains('type: relay'));
        expect(ClashTemplate.fromBody(relay), isNull);
      },
    );

    test(
      'без своих узлов это не шаблон: профиль на proxy-providers идёт как раньше',
      () {
        expect(
          ClashTemplate.fromBody(_fixture('clash-providers-direct.txt')),
          isNull,
        );
        expect(ClashTemplate.fromBody('vless://x@a.example.com:443#a'), isNull);
      },
    );

    // Moondrop 05.11.2026: Trial и Public лежали в главной, а выбрать их было негде
    test(
      'главная с группами внутри встаёт первой строкой, с одними серверами нет',
      () {
        final template = ClashTemplate.fromBody(
          _fixture('clash-template-main-groups.txt'),
        )!;
        expect(template.mainGroup, '🌙 Main');
        expect(
          [for (final g in template.groups) g.name],
          ['🌙 Main', '🌏 Public'],
        );
        expect(template.groups.first.members, [
          '💎 Trial',
          '🌏 Public',
          '🇩🇪 Germany #1',
          '🇳🇱 Netherlands #1',
        ]);
        expect(
          ClashTemplate.fromBody(body)!.groups.map((g) => g.name),
          isNot(contains('Основной')),
        );
      },
    );

    test('куда ведут правила и где группу выбирают', () {
      final template = ClashTemplate.fromBody(
        _fixture('clash-template-main-groups.txt'),
      )!;
      expect(template.isRuleTarget('🌙 Main'), isTrue);
      expect(
        template.isRuleTarget('REJECT'),
        isTrue,
        reason: 'запятые внутри скобок AND цель не сдвигают',
      );
      expect(template.isRuleTarget('🌏 Public'), isFalse);
      expect(template.parentOf('🌏 Public'), '🌙 Main');
      expect(template.parentOf('🇩🇪 Germany | 🇳🇱 Netherlands'), '🌏 Public');
      expect(template.pinnable('⚡ Auto'), isTrue);
      expect(template.pinnable('💎 Trial'), isTrue);
      expect(template.pinnable('🌏 Public'), isFalse);
      expect(template.mainChoice({'🌙 Main': '🌏 Public'}), '🌏 Public');
      expect(
        template.currentOf(template.groups.first, const {}),
        isNull,
        reason:
            'без выбора в главной стоит нажатый сервер, а не первый пункт автора',
      );
    });

    test('сохранённый шаблон читается обратно тем же', () {
      final template = ClashTemplate.fromBody(body)!;
      final again = ClashTemplate.fromBody(template.encode())!;
      expect(again.mainGroup, template.mainGroup);
      expect(
        [for (final g in again.groups) g.name],
        [for (final g in template.groups) g.name],
      );
    });

    test('главная группа с запятой в имени находится по MATCH', () {
      const commaTemplate = '''
proxies:
  - name: "DE"
    type: vless
    server: 198.51.100.1
    port: 443
    uuid: 11111111-2222-3333-4444-555555555555
  - name: "NL"
    type: vless
    server: 198.51.100.2
    port: 443
    uuid: 11111111-2222-3333-4444-555555555555
proxy-groups:
  - name: "🇷🇺 Russia"
    type: select
    proxies: ["DIRECT", "DE"]
  - name: "Main, Europe"
    type: select
    proxies: ["DE", "NL"]
rules:
  - MATCH,Main, Europe
''';
      final template = ClashTemplate.fromBody(commaTemplate)!;
      expect(template.mainGroup, 'Main, Europe');
      expect(
        [for (final g in template.groups) g.name],
        ['🇷🇺 Russia'],
      );
    });
  });

  group('узел сервера', () {
    test('сервер подписки узнаётся по имени, а правленный руками нет', () {
      final template = ClashTemplate.fromBody(body)!;
      final configs = SubscriptionBodyParser.parseBody(body);
      final servers = [for (final c in configs) ServerItem.fromRaw(c)];
      expect(
        [for (final s in servers) template.nodeFor(s)],
        ['🇩🇪 Germany', '🇫🇮 Finland', '🇱🇻 Latvia'],
      );
      expect(
        template.nodeFor(servers[1].copyWith(configOverridden: true)),
        isNull,
      );
    });

    // ссылка несёт имя обрезанным, и при общем адресе узлов по адресу сервер тоже не узнать
    test('пробел по краю имени узла не мешает узнать сервер-ссылку', () {
      const yaml = '''
proxies:
  - {name: " DE", type: trojan, server: one.example, port: 443, password: a, sni: de.example}
  - {name: "FI ", type: trojan, server: one.example, port: 443, password: b, sni: fi.example}
  - {name: NL, type: trojan, server: one.example, port: 443, password: c, sni: nl.example}
proxy-groups:
  - {name: Main, type: select, proxies: [" DE", "FI ", NL]}
  - {name: Media, type: select, proxies: [" DE", "FI ", NL]}
rules:
  - MATCH,Main
''';
      final template = ClashTemplate.fromBody(yaml)!;
      final servers = [
        for (final c in SubscriptionBodyParser.parseBody(yaml))
          ServerItem.fromRaw(c),
      ];
      expect([for (final s in servers) s.protocol], everyElement('trojan'));
      expect(
        [for (final s in servers) template.nodeFor(s)],
        [' DE', 'FI ', 'NL'],
      );
    });
  });

  group('чем подключать сервер', () {
    final template = ClashTemplate.fromBody(body)!.encode();
    final servers = [
      for (final c in SubscriptionBodyParser.parseBody(body))
        ServerItem.fromRaw(c, subscriptionId: 's1'),
    ];

    const mihomo = AppSettings(vpnCore: AppSettings.vpnCoreMihomo);

    test('сервер подписки с шаблоном идёт шаблоном', () {
      final config = templatedSessionConfig(
        server: servers[2],
        template: template,
        settings: mihomo,
      );
      expect(
        CustomClashConfig.tryParse(config!)!.proxies.first['name'],
        '🇱🇻 Latvia',
      );
    });

    test(
      'без шаблона, с «Не учитывать правила провайдера» и чужой сервер идут как раньше',
      () {
        expect(
          templatedSessionConfig(
            server: servers[0],
            template: null,
            settings: mihomo,
          ),
          isNull,
        );
        expect(
          templatedSessionConfig(
            server: servers[0],
            template: template,
            settings: mihomo.copyWith(ignoreProviderRules: true),
          ),
          isNull,
        );
        expect(
          templatedSessionConfig(
            server: ServerItem.fromRaw(
              'trojan://p@203.0.113.9:443?security=tls#Other',
              subscriptionId: 's1',
            ),
            template: template,
            settings: mihomo,
          ),
          isNull,
        );
      },
    );

    // шаблон написан для mihomo: показывать группы и не исполнять их было бы мёртвой настройкой
    test('на xray шаблон тоже включается, его исполняет mihomo', () {
      const xray = AppSettings(vpnCore: AppSettings.vpnCoreXray);
      expect(
        templatedSessionConfig(
          server: servers[0],
          template: template,
          settings: xray,
        ),
        isNotNull,
      );
      final choice = serverBackendChoice(
        servers[0],
        preference: xray.vpnCore,
        viaTemplate: true,
      );
      expect(choice.backend, VpnBackend.mihomo);
      expect(
        choice.skip,
        VpnCoreSkip.clashTemplate,
        reason: 'в настройках объясняем, почему ядро не то, что выбрано',
      );
      expect(
        serverBackendChoice(
          servers[0],
          preference: mihomo.vpnCore,
          viaTemplate: true,
        ).skip,
        isNull,
      );
    });

    test('пинг и настройки узнают серверы шаблона так же, как подключение', () {
      final other = ServerItem.fromRaw(
        'trojan://p@203.0.113.9:443?security=tls#Other',
        subscriptionId: 's2',
      );
      String? templateOf(String id) => id == 's1' ? template : null;
      expect(
        templateServerIds([...servers, other], const AppSettings(), templateOf),
        {for (final s in servers) s.id},
      );
      expect(
        templateServerIds(
          servers,
          const AppSettings(ignoreProviderRules: true),
          templateOf,
        ),
        isEmpty,
        reason: '«Не учитывать правила провайдера» возвращает ядро из настроек',
      );
      expect(
        serverBackendChoice(
          servers[0],
          preference: 'xray',
          viaTemplate: false,
        ).backend,
        VpnBackend.xray,
      );
    });
  });

  group('конфиг сессии', () {
    test(
      'выбранный сервер первым в главной группе и в узлах, выбор человека первым в своей',
      () {
        final template = ClashTemplate.fromBody(body)!;
        final session =
            (jsonDecode(
                      template.sessionConfig(
                        node: '🇫🇮 Finland',
                        choices: {
                          'Недоступные сайты': 'DIRECT',
                          'YouTube': '🇩🇪 Germany',
                        },
                      ),
                    )
                    as Map)
                .cast<String, dynamic>();

        expect((session['proxies'] as List).first['name'], '🇫🇮 Finland');
        expect(
          (session['proxy-groups'] as List).first['name'],
          'Основной',
          reason: 'наши маршруты через VPN ведут в первую группу',
        );
        expect(_group(session, 'Основной')['proxies'], [
          '🇫🇮 Finland',
          '🇩🇪 Germany',
          '🇱🇻 Latvia',
        ]);
        expect(_group(session, 'Недоступные сайты')['proxies'].first, 'DIRECT');
        expect(_group(session, 'YouTube')['proxies'], ['🇩🇪 Germany']);
        expect(session['profile'], {'store-selected': false});
        expect(
          session['rules'],
          (CustomClashConfig.tryParse(body)!.map['rules']),
        );
      },
    );

    test(
      'выбор узла из proxy-providers в список не попадает: ядро отказало бы всему конфигу',
      () {
        final template = ClashTemplate.fromBody(body)!;
        final session =
            (jsonDecode(
                      template.sessionConfig(
                        node: '🇩🇪 Germany',
                        choices: {'Недоступные сайты': 'provider-node-1'},
                      ),
                    )
                    as Map)
                .cast<String, dynamic>();
        expect(
          _group(session, 'Недоступные сайты')['proxies'].first,
          'Любой доступный',
        );
      },
    );

    test('группа на proxy-providers сохраняет default-selected из шаблона', () {
      const withProviderDef = '''
proxies:
  - {name: FI, type: vless, server: 198.51.100.1, port: 443, uuid: 00000000-0000-4000-8000-000000000001}
proxy-providers:
  pool:
    type: http
    url: https://example.com/pool.yaml
proxy-groups:
  - name: Основной
    type: select
    proxies: [FI]
  - name: Стриминг
    type: select
    use: [pool]
    proxies: [DIRECT]
    default-selected: Provider-US
rules:
  - MATCH,Основной
''';
      final template = ClashTemplate.fromBody(withProviderDef)!;
      final group = template.groups.singleWhere((g) => g.name == 'Стриминг');
      expect(group.fromProviders, isTrue);
      expect(group.defaultSelected, 'Provider-US');
      expect(template.currentOf(group, const {}), 'Provider-US');
      expect(
        template.currentOf(group, const {'Стриминг': 'Provider-DE'}),
        'Provider-DE',
      );
      final switched =
          (jsonDecode(
                    template.sessionConfig(
                      node: 'FI',
                      choices: const {'Стриминг': 'Provider-DE'},
                    ),
                  )
                  as Map)
              .cast<String, dynamic>();
      expect(_group(switched, 'Стриминг')['proxies'], ['DIRECT']);
      expect(_group(switched, 'Стриминг')['default-selected'], 'Provider-DE');
    });

    test(
      'главная с автовыбором становится select: всё остальное идёт через выбранный сервер',
      () {
        final auto = body.replaceFirst(
          '  - name: Основной\n    type: select',
          '  - name: Основной\n    type: url-test',
        );
        final template = ClashTemplate.fromBody(auto)!;
        final session =
            (jsonDecode(template.sessionConfig(node: '🇱🇻 Latvia')) as Map)
                .cast<String, dynamic>();
        expect(_group(session, 'Основной')['type'], 'select');
        expect(_group(session, 'Основной')['proxies'].first, '🇱🇻 Latvia');
      },
    );

    test(
      'группа, выбранная в главной, встаёт первой вместо сервера, узел сервера остаётся первым',
      () {
        final template = ClashTemplate.fromBody(
          _fixture('clash-template-main-groups.txt'),
        )!;
        final session =
            (jsonDecode(
                      template.sessionConfig(
                        node: '🇳🇱 Netherlands #1',
                        choices: {
                          '🌙 Main': '🌏 Public',
                          '🌏 Public': '🇩🇪 Germany | 🇳🇱 Netherlands',
                        },
                      ),
                    )
                    as Map)
                .cast<String, dynamic>();
        expect(
          (session['proxies'] as List).first['name'],
          '🇳🇱 Netherlands #1',
        );
        expect(_group(session, '🌙 Main')['proxies'].first, '🌏 Public');
        expect(
          _group(session, '🌏 Public')['proxies'].first,
          '🇩🇪 Germany | 🇳🇱 Netherlands',
        );
      },
    );

    test(
      'закрепление в url-test в конфиг не пишется: у ядра нет такого поля, его шлём через API',
      () {
        final template = ClashTemplate.fromBody(
          _fixture('clash-template-main-groups.txt'),
        )!;
        final session =
            (jsonDecode(
                      template.sessionConfig(
                        node: '🇩🇪 Germany #1',
                        choices: {
                          '🇩🇪 Germany | 🇳🇱 Netherlands':
                              '🇩🇪 DE • Scan #1754AD',
                        },
                      ),
                    )
                    as Map)
                .cast<String, dynamic>();
        final group = _group(session, '🇩🇪 Germany | 🇳🇱 Netherlands');
        expect(group['type'], 'url-test');
        expect(group['proxies'], isNull);
        expect(_group(session, '🌙 Main')['proxies'].first, '🇩🇪 Germany #1');
      },
    );

    test(
      'сервер в главной как выбор не считается: главную ведёт нажатый сервер',
      () {
        final template = ClashTemplate.fromBody(
          _fixture('clash-template-main-groups.txt'),
        )!;
        expect(template.mainChoice({'🌙 Main': '🇩🇪 Germany #1'}), isNull);
        expect(template.mainChoice({'🌙 Main': 'чужая группа'}), isNull);
        final session =
            (jsonDecode(
                      template.sessionConfig(
                        node: '🇳🇱 Netherlands #1',
                        choices: {'🌙 Main': '🇩🇪 Germany #1'},
                      ),
                    )
                    as Map)
                .cast<String, dynamic>();
        expect(
          _group(session, '🌙 Main')['proxies'].first,
          '🇳🇱 Netherlands #1',
        );
      },
    );

    test(
      'mihomo получает шаблон целиком с нашими входами и без его портов',
      () {
        final template = ClashTemplate.fromBody(body)!;
        final config =
            (jsonDecode(
                      MihomoConfigGen.generate(
                        template.sessionConfig(node: '🇫🇮 Finland'),
                        const AppSettings(),
                        socksPort: 10808,
                      ),
                    )
                    as Map)
                .cast<String, dynamic>();
        expect(config['mixed-port'], isNull);
        expect(config['socks-port'], 10808);
        expect([
          for (final g in config['proxy-groups'] as List) g['name'],
        ], containsAll(['Основной', 'YouTube', 'Недоступные сайты']));
        expect((config['rules'] as List).last, 'MATCH,Основной');
      },
    );

    test(
      'сплит-группа Остальное в MATCH не перехватывает mainGroup и не сбивает правило прямой отдачи',
      () {
        const splitTemplate = '''
proxies:
  - {name: FI, type: vless, server: 198.51.100.1, port: 443, uuid: 00000000-0000-4000-8000-000000000001}
  - {name: DE, type: vless, server: 198.51.100.2, port: 443, uuid: 00000000-0000-4000-8000-000000000002}
proxy-groups:
  - name: "🚀 Proxy"
    type: select
    proxies: [FI, DE]
  - name: "YouTube"
    type: select
    proxies: ["🚀 Proxy", FI, DE]
  - name: "Остальное, РФ"
    type: select
    proxies: [DIRECT, "🚀 Proxy"]
rules:
  - DOMAIN-SUFFIX,youtube.com,YouTube
  - MATCH,Остальное, РФ
''';
        final template = ClashTemplate.fromBody(splitTemplate)!;
        expect(template.mainGroup, '🚀 Proxy');
        expect(template.isRuleTarget('Остальное, РФ'), isTrue);
        final session = jsonDecode(
          template.sessionConfig(node: 'DE'),
        ) as Map<String, dynamic>;
        expect(_group(session, '🚀 Proxy')['proxies'].first, 'DE');
        expect(_group(session, 'Остальное, РФ')['proxies'], [
          'DIRECT',
          '🚀 Proxy',
        ]);
      },
    );

    test(
      'MATCH на конкретный узел при выборе другого узла перенаправляется на mainGroup',
      () {
        const nodeMatchTemplate = '''
proxies:
  - {name: FI, type: vless, server: 198.51.100.1, port: 443, uuid: 00000000-0000-4000-8000-000000000001}
  - {name: DE, type: vless, server: 198.51.100.2, port: 443, uuid: 00000000-0000-4000-8000-000000000002}
proxy-groups:
  - name: "Основной"
    type: select
    proxies: [DE, FI]
  - name: "Streaming"
    type: select
    proxies: [FI, DE]
rules:
  - DOMAIN-SUFFIX,example.org,Streaming
  - MATCH,DE
''';
        final template = ClashTemplate.fromBody(nodeMatchTemplate)!;
        final sessionJson = template.sessionConfig(node: 'FI');
        expect(CustomClashConfig.tryParse(sessionJson)!.primaryTarget, 'Основной');
        final generated = jsonDecode(
          MihomoConfigGen.generate(
            sessionJson,
            const AppSettings(),
            socksPort: 2080,
          ),
        ) as Map<String, dynamic>;
        expect((generated['rules'] as List).last, 'MATCH,Основной');
      },
    );

    test(
      'DOMAIN-REGEX с запятой и скобкой не ломает разбор цели и недостижимые sub-rules не мешают MATCH',
      () {
        const regexYaml = '''
proxies:
  - name: "DE"
    type: trojan
    server: 198.51.100.1
    port: 443
    password: pass
proxy-groups:
  - name: "Основной"
    type: select
    proxies: ["DE"]
  - name: "Streaming"
    type: select
    proxies: ["DE", "DIRECT"]
sub-rules:
  unused:
    - DOMAIN-SUFFIX,unused.example,Streaming
rules:
  - DOMAIN-REGEX,^(foo|bar)\\.{1,3}example\\.com\$,Streaming
  - MATCH,DIRECT
''';
        final template = ClashTemplate.fromBody(regexYaml)!;
        expect(template.isRuleTarget('Streaming'), isTrue);
        final parsed = CustomClashConfig.tryParse(template.sessionConfig(node: 'DE'))!;
        expect((parsed.map['rules'] as List).last, 'MATCH,DIRECT');

        const unreachableSubYaml = '''
proxies:
  - name: "DE"
    type: trojan
    server: 198.51.100.1
    port: 443
    password: pass
proxy-groups:
  - name: "Основной"
    type: select
    proxies: ["DE"]
  - name: "Streaming"
    type: select
    proxies: ["DE", "DIRECT"]
sub-rules:
  unused:
    - DOMAIN-SUFFIX,unused.example,Streaming
rules:
  - MATCH,DIRECT
''';
        final unusedSub = ClashTemplate.fromBody(unreachableSubYaml)!;
        final session = CustomClashConfig.tryParse(unusedSub.sessionConfig(node: 'DE'))!;
        expect((session.map['rules'] as List).last, 'MATCH,Основной');

        const parensSubYaml = '''
proxies:
  - name: "DE"
    type: trojan
    server: 198.51.100.1
    port: 443
    password: pass
proxy-groups:
  - name: "Основной"
    type: select
    proxies: ["DE"]
  - name: "Streaming"
    type: select
    proxies: ["DE", "DIRECT"]
sub-rules:
  "streaming (hd)":
    - DOMAIN-SUFFIX,video.example,Streaming
rules:
  - SUB-RULE,(NETWORK,TCP),streaming (hd)
  - MATCH,DIRECT
''';
        final parensSub = ClashTemplate.fromBody(parensSubYaml)!;
        final parensSession = CustomClashConfig.tryParse(
          parensSub.sessionConfig(node: 'DE'),
        )!;
        expect((parensSession.map['rules'] as List).last, 'MATCH,DIRECT');
      },
    );
  });
}
