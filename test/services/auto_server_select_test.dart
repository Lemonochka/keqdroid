import 'package:flutter_test/flutter_test.dart';
import 'package:keqdroid/models/ping_sample.dart';
import 'package:keqdroid/models/server_item.dart';
import 'package:keqdroid/services/auto_select_watchdog.dart';
import 'package:keqdroid/services/auto_server_select.dart';

// Кого выбирает Авто.
//
// Неудачный замер обнуляет pingMs, поэтому красный сервер и ни разу не
// меренный в списке выглядят одинаково. Различает их lastTestedAt, и
// путать их нельзя: первый не работал, а про второй мы просто не знаем.
ServerItem _server(
  String id, {
  required String sub,
  int? ping,
  DateTime? tested,
  String? type,
  List<PingSample> samples = const [],
}) => ServerItem(
  id: id,
  config: 'vless://uuid@$id.example.com:443?type=tcp&security=none#$id',
  type: ServerItemType.subscription,
  subscriptionId: sub,
  addedAt: DateTime(2026),
  pingMs: ping,
  lastTestedAt: tested,
  lastPingType: type,
  pingSamples: samples,
);

void main() {
  final tested = DateTime(2026, 9, 22);

  test('берёт лучший по замеру внутри своей подписки', () {
    final servers = [
      _server('a', sub: 's1', ping: 120, tested: tested),
      _server('b', sub: 's1', ping: 40, tested: tested),
      // Чужая подписка быстрее, но она не наше дело.
      _server('c', sub: 's2', ping: 10, tested: tested),
    ];

    expect(AutoServerSelect.pick(servers, subscriptionId: 's1')?.id, 'b');
  });

  test('сервер, с которого съехали, второй раз не берём', () {
    final servers = [
      _server('a', sub: 's1', ping: 40, tested: tested),
      _server('b', sub: 's1', ping: 90, tested: tested),
    ];

    expect(
      AutoServerSelect.pick(servers, subscriptionId: 's1', exclude: 'a')?.id,
      'b',
    );
  });

  test('соседей умершего по адресу обходим', () {
    // Живой тест: погасили VPS, а его же Vless остался в списке со старым
    // хорошим пингом. Протоколы на одной машине умирают вместе.
    final servers = [
      _server('pl-hy2', sub: 's1', ping: 38, tested: tested),
      _server('pl-vless', sub: 's1', ping: 40, tested: tested),
      _server('ru-hy2', sub: 's1', ping: 90, tested: tested),
    ];
    // У обоих польских один адрес, как у двух протоколов на одном VPS.
    final samehost = [
      for (final s in servers)
        s.id.startsWith('pl')
            ? ServerItem(
                id: s.id,
                config:
                    'vless://uuid@pl.example.com:443?type=tcp&security=none#${s.id}',
                type: ServerItemType.subscription,
                subscriptionId: 's1',
                addedAt: DateTime(2026),
                pingMs: s.pingMs,
                lastTestedAt: tested,
              )
            : s,
    ];

    expect(
      AutoServerSelect.pick(
        samehost,
        subscriptionId: 's1',
        exclude: 'pl-hy2',
        excludeHost: 'pl.example.com',
      )?.id,
      'ru-hy2',
    );
  });

  test('если на других адресах никого, сосед лучше пустоты', () {
    final servers = [
      _server('a', sub: 's1', ping: 40, tested: tested),
      _server('b', sub: 's1', ping: 60, tested: tested),
    ];

    expect(
      AutoServerSelect.pick(
        servers,
        subscriptionId: 's1',
        exclude: 'a',
        excludeHost: 'b.example.com',
      )?.id,
      'b',
    );
  });

  test('единственный сервер берём даже после отказа', () {
    // Совсем никого и один и тот же отличаются: во втором случае
    // честнее попробовать ещё раз, чем не подключаться вовсе.
    final servers = [_server('a', sub: 's1', ping: 40, tested: tested)];

    expect(
      AutoServerSelect.pick(servers, subscriptionId: 's1', exclude: 'a')?.id,
      'a',
    );
  });

  test('непомеренный идёт раньше того, чей замер провалился', () {
    final servers = [
      _server('failed', sub: 's1', tested: tested),
      _server('unknown', sub: 's1'),
    ];

    expect(AutoServerSelect.pick(servers, subscriptionId: 's1')?.id, 'unknown');
  });

  test('когда все красные — всё равно кто-то, а не пустота', () {
    final servers = [
      _server('a', sub: 's1', tested: tested),
      _server('b', sub: 's1', tested: tested),
    ];

    expect(AutoServerSelect.pick(servers, subscriptionId: 's1'), isNotNull);
  });

  test('подписка без серверов не выбирает никого', () {
    expect(
      AutoServerSelect.pick([
        _server('a', sub: 's2', ping: 10, tested: tested),
      ], subscriptionId: 's1'),
      isNull,
    );
  });

  test('в замер идут текущий и лучшие соседи, не вся подписка', () {
    final servers = [
      for (var i = 0; i < 15; i++)
        _server('s$i', sub: 's1', ping: 10 + i, tested: tested),
      _server('other-sub', sub: 's2', ping: 1, tested: tested),
    ];
    final current = servers[7];

    final picked = AutoServerSelect.candidatesToMeasure(
      servers,
      subscriptionId: 's1',
      current: current,
      limit: 5,
    );

    // Сам текущий идёт первым: уйти с него можно только по его же замеру.
    expect(picked.first.id, 's7');
    expect(picked.length, 5);
    expect(picked.map((s) => s.id), isNot(contains('other-sub')));
    // Соседи по старым замерам, лучшие первыми.
    expect(picked.skip(1).map((s) => s.id), ['s0', 's1', 's2', 's3']);
  });

  group('оценка по истории замеров', () {
    final now = DateTime(2026, 10, 6, 12);
    List<PingSample> history(List<int?> values, {String type = 'url'}) => [
      for (var i = 0; i < values.length; i++)
        PingSample(
          at: now.subtract(Duration(minutes: 5 * (values.length - i))),
          ms: values[i],
          type: type,
        ),
    ];

    test('ровный сервер обходит того, у кого пинг скачет', () {
      final servers = [
        _server(
          'jumpy',
          sub: 's1',
          ping: 90,
          tested: now,
          type: 'url',
          samples: history([80, 400, 90]),
        ),
        _server(
          'steady',
          sub: 's1',
          ping: 155,
          tested: now,
          type: 'url',
          samples: history([150, 160, 155]),
        ),
      ];

      expect(
        AutoServerSelect.pick(servers, subscriptionId: 's1', now: now)?.id,
        'steady',
      );
    });

    test('недавний провал опускает сервер ниже живых без провалов', () {
      final servers = [
        _server(
          'flaky',
          sub: 's1',
          ping: 60,
          tested: now,
          type: 'url',
          samples: history([70, null, 60]),
        ),
        _server(
          'calm',
          sub: 's1',
          ping: 210,
          tested: now,
          type: 'url',
          samples: history([200, 210]),
        ),
      ];

      expect(
        AutoServerSelect.pick(servers, subscriptionId: 's1', now: now)?.id,
        'calm',
      );
    });

    test('замеры старше суток не считаются', () {
      final old = PingSample(
        at: now.subtract(const Duration(days: 2)),
        ms: null,
        type: 'url',
      );
      final server = _server(
        'a',
        sub: 's1',
        ping: 100,
        tested: now,
        type: 'url',
        samples: [
          old,
          ...history([100]),
        ],
      );

      expect(AutoServerSelect.latencyScore(server, now), 100);
    });

    test('замеры другим методом с текущими не смешиваются', () {
      final server = _server(
        'a',
        sub: 's1',
        ping: 100,
        tested: now,
        type: 'url',
        samples: [
          ...history([5, 900], type: 'tcp'),
          ...history([100]),
        ],
      );

      expect(AutoServerSelect.latencyScore(server, now), 100);
    });

    test('без истории оценка — последний замер, как раньше', () {
      final server = _server('a', sub: 's1', ping: 120, tested: now);

      expect(AutoServerSelect.latencyScore(server, now), 120);
    });
  });

  test(
    'после теста скорости выбирается самый быстрый, а не самый медленный',
    () {
      // У теста скорости в поле пинга кбит/с, и чем больше, тем лучше.
      final servers = [
        _server('slow', sub: 's1', ping: 3000, tested: tested, type: 'speed'),
        _server('fast', sub: 's1', ping: 90000, tested: tested, type: 'speed'),
      ];

      expect(AutoServerSelect.pick(servers, subscriptionId: 's1')?.id, 'fast');
    },
  );

  test('свой сервер автовыбора попадает в замер, даже если он в хвосте', () {
    final servers = [
      for (var i = 0; i < 6; i++)
        _server('s$i', sub: 's1', ping: 10 + i, tested: tested),
      _server('home', sub: 's1', tested: tested),
    ];

    final picked = AutoServerSelect.candidatesToMeasure(
      servers,
      subscriptionId: 's1',
      current: servers[3],
      limit: 4,
      include: {'home'},
    );

    expect(picked.map((s) => s.id), ['s3', 'home', 's0', 's1']);
  });

  test('свой сервер из соседней подписки тоже попадает в замер', () {
    // Автовыбор уехал в соседнюю подписку и ждёт свой сервер в родной.
    final servers = [
      _server('b1', sub: 'neighbour', ping: 50, tested: tested),
      _server('b2', sub: 'neighbour', ping: 60, tested: tested),
      _server('home', sub: 'own', ping: 40, tested: tested),
    ];

    final picked = AutoServerSelect.candidatesToMeasure(
      servers,
      subscriptionId: 'neighbour',
      current: servers[0],
      limit: 4,
      include: {'home'},
    );

    expect(picked.map((s) => s.id), ['b1', 'home', 'b2']);
  });

  test(
    'ежеминутная проверка из соседней подписки меряет только текущий и свой',
    () {
      final servers = [
        _server('b1', sub: 'neighbour', ping: 50, tested: tested),
        _server('b2', sub: 'neighbour', ping: 10, tested: tested),
        _server('home', sub: 'own', ping: 40, tested: tested),
      ];

      final picked = AutoServerSelect.candidatesToMeasure(
        servers,
        subscriptionId: 'neighbour',
        current: servers[0],
        limit: NeighbourHomePace.measureLimit,
        include: {'home'},
      );

      expect(picked.map((s) => s.id), ['b1', 'home']);
    },
  );

  group('записывать ли замер', () {
    ({String id, bool success, int? latencyMs}) ok(String id) =>
        (id: id, success: true, latencyMs: 100);
    ({String id, bool success, int? latencyMs}) dead(String id) =>
        (id: id, success: false, latencyMs: null);

    test('не ответил никто — не пишем: это сеть, а не серверы', () {
      // Лифт или метро: иначе лучшие серверы сутки висели бы красными
      // и уходили в конец очереди замеров.
      expect(
        AutoServerSelect.worthRecording([dead('a'), dead('b'), dead('c')]),
        isFalse,
      );
      expect(AutoServerSelect.worthRecording(const []), isFalse);
    });

    test('ответил хоть один — сеть жива, отказы остальных правда', () {
      expect(
        AutoServerSelect.worthRecording([dead('a'), ok('b'), dead('c')]),
        isTrue,
      );
    });
  });

  group('соседние подписки', () {
    const order = ['top', 'empty', 'own', 'below', 'bottom'];
    const withServers = {'top', 'own', 'below', 'bottom'};

    test('ближайшая выше и ближайшая ниже, пустую пропускаем', () {
      // Пустую подписку на экране не видно, соседом она не считается.
      expect(
        AutoServerSelect.neighbourSubscriptions(
          order,
          ownerId: 'own',
          withServers: withServers,
        ),
        ['top', 'below'],
      );
    });

    test('у верхней подписки сосед только снизу', () {
      expect(
        AutoServerSelect.neighbourSubscriptions(
          order,
          ownerId: 'top',
          withServers: withServers,
        ),
        ['own'],
      );
    });

    test('единственная подписка соседей не имеет', () {
      expect(
        AutoServerSelect.neighbourSubscriptions(
          const ['own'],
          ownerId: 'own',
          withServers: const {'own'},
        ),
        isEmpty,
      );
    });

    test('контроль — по два лучших из каждой соседней', () {
      final servers = [
        _server('t1', sub: 'top', ping: 300, tested: tested),
        _server('t2', sub: 'top', ping: 100, tested: tested),
        _server('t3', sub: 'top', ping: 200, tested: tested),
        _server('b1', sub: 'below', ping: 90, tested: tested),
        _server('o1', sub: 'own', ping: 10, tested: tested),
      ];

      final picked = AutoServerSelect.controls(
        servers,
        subscriptionIds: const ['top', 'below'],
        perSubscription: 2,
        skip: const {'t2'},
      );

      expect(picked.map((s) => s.id), ['t3', 't1', 'b1']);
    });
  });

  // долгое нажатие на Авто: отмеченные серверы автовыбор не берёт, руками их выбрать можно
  group('отмеченные мимо Авто', () {
    ServerItem skipped(String id, {required String sub, int? ping}) => _server(
      id,
      sub: sub,
      ping: ping,
      tested: tested,
    ).copyWith(autoSkip: true);

    test('лучший по замеру, но отмеченный, не берётся', () {
      final servers = [
        skipped('fast', sub: 's1', ping: 20),
        _server('slow', sub: 's1', ping: 150, tested: tested),
      ];

      expect(AutoServerSelect.pick(servers, subscriptionId: 's1')?.id, 'slow');
    });

    test('отмечены все: берётся лучший из них, а не пустота', () {
      final servers = [
        skipped('a', sub: 's1', ping: 120),
        skipped('b', sub: 's1', ping: 40),
        _server('other', sub: 's2', ping: 10, tested: tested),
      ];

      expect(AutoServerSelect.pick(servers, subscriptionId: 's1')?.id, 'b');
    });

    test('в замер сторожа отмеченные не идут, текущий идёт', () {
      final current = skipped('cur', sub: 's1', ping: 300);
      final servers = [
        current,
        skipped('fast', sub: 's1', ping: 10),
        _server('ok', sub: 's1', ping: 80, tested: tested),
      ];

      final picked = AutoServerSelect.candidatesToMeasure(
        servers,
        subscriptionId: 's1',
        current: current,
      );

      expect(picked.map((s) => s.id), ['cur', 'ok']);
    });

    test('контроль в соседней подписке отмеченных не берёт', () {
      final servers = [
        skipped('t1', sub: 'top', ping: 10),
        _server('t2', sub: 'top', ping: 100, tested: tested),
        _server('t3', sub: 'top', ping: 200, tested: tested),
      ];

      final picked = AutoServerSelect.controls(
        servers,
        subscriptionIds: const ['top'],
        perSubscription: 2,
      );

      expect(picked.map((s) => s.id), ['t2', 't3']);
    });

    test('на отмеченный свой сервер из соседней подписки не возвращаемся', () {
      final servers = [
        skipped('home', sub: 'own', ping: 40),
        _server('other', sub: 'own', ping: 90, tested: tested),
      ];

      expect(AutoServerSelect.canPick(servers, 'home'), isFalse);
      expect(AutoServerSelect.canPick(servers, 'other'), isTrue);
      expect(AutoServerSelect.canPick(servers, 'gone'), isFalse);
      expect(
        AutoServerSelect.canPick([
          ...servers,
          skipped('only', sub: 'all-skipped'),
        ], 'only'),
        isTrue,
      );
    });
  });

  group('на кого переезжать', () {
    final now = DateTime(2026, 10, 28, 12);
    List<PingSample> history(List<int?> values) => [
      for (var i = 0; i < values.length; i++)
        PingSample(
          at: now.subtract(Duration(minutes: 5 * (values.length - i))),
          ms: values[i],
          type: 'url',
        ),
    ];

    test('ровный обходит того, кто сегодня скакал и падал', () {
      final jumpy = _server(
        'jumpy',
        sub: 's1',
        samples: history([80, null, 400]),
      );
      final steady = _server('steady', sub: 's1', samples: history([150, 160]));

      expect(
        AutoServerSelect.switchScore(jumpy, 70, now),
        greaterThan(AutoServerSelect.switchScore(steady, 155, now)),
      );
    });

    test('без истории решает сам ответ', () {
      expect(
        AutoServerSelect.switchScore(_server('a', sub: 's1'), 120, now),
        120,
      );
      expect(AutoServerSelect.switchScore(null, 120, now), 120);
    });

    test('судья берёт ровного, даже если тот ответил медленнее', () {
      final servers = {
        'jumpy': _server('jumpy', sub: 's1', samples: history([80, null, 400])),
        'steady': _server('steady', sub: 's1', samples: history([150, 160])),
      };
      final verdict = AutoServerSelect.judge(
        currentId: 'cur',
        results: [
          (id: 'cur', success: false, latencyMs: null),
          (id: 'jumpy', success: true, latencyMs: 70),
          (id: 'steady', success: true, latencyMs: 155),
        ],
        batchComplete: true,
        score: (id, ms) => AutoServerSelect.switchScore(servers[id], ms, now),
      );

      expect(verdict.nextId, 'steady');
    });
  });

  group('разделение штрафов по сетям (БС против дома)', () {
    final now = DateTime(2026, 11, 2, 18);

    PingSample sample(int minutesAgo, int? ms, String net) => PingSample(
      at: now.subtract(Duration(minutes: minutesAgo)),
      ms: ms,
      type: 'url',
      network: net,
    );

    test(
      'провалы под мобильными БС не уводят на Обход БС после возврата на домашний Wi-Fi',
      () {
        final de = _server(
          'de',
          sub: 's1',
          ping: null,
          tested: now.subtract(const Duration(minutes: 10)),
          type: 'url',
          samples: [
            sample(300, 55, 'wifi:home'),
            sample(295, 60, 'wifi:home'),
            sample(30, null, 'cell'),
            sample(20, null, 'cell'),
            sample(10, null, 'cell'),
          ],
        );
        final bypassBs = _server(
          'bypass-bs',
          sub: 's1',
          ping: 165,
          tested: now.subtract(const Duration(minutes: 10)),
          type: 'url',
          samples: [
            sample(300, 170, 'wifi:home'),
            sample(295, 180, 'wifi:home'),
            sample(30, 168, 'cell'),
            sample(20, 166, 'cell'),
            sample(10, 165, 'cell'),
          ],
        );

        expect(
          AutoServerSelect.pick(
            [de, bypassBs],
            subscriptionId: 's1',
            currentNetwork: 'cell',
            now: now,
          )?.id,
          'bypass-bs',
        );
        expect(
          AutoServerSelect.latencyScore(de, now, currentNetwork: 'cell'),
          isNull,
        );

        expect(
          AutoServerSelect.pick(
            [de, bypassBs],
            subscriptionId: 's1',
            currentNetwork: 'wifi:home',
            now: now,
          )?.id,
          'de',
        );
        expect(
          AutoServerSelect.switchScore(
            de,
            58,
            now,
            currentNetwork: 'wifi:home',
          ),
          lessThan(
            AutoServerSelect.switchScore(
              bypassBs,
              170,
              now,
              currentNetwork: 'wifi:home',
            ),
          ),
        );
      },
    );

    test(
      'раздача Wi-Fi с телефона под БС и домашний Wi-Fi не портят оценки друг другу',
      () {
        final fi = _server(
          'fi',
          sub: 's1',
          ping: 62,
          tested: now,
          type: 'url',
          samples: [
            sample(40, null, 'wifi:hotspot'),
            sample(35, null, 'wifi:hotspot'),
            sample(1, 62, 'wifi:home'),
          ],
        );
        final bypassBs = _server(
          'bypass-bs',
          sub: 's1',
          ping: 160,
          tested: now,
          type: 'url',
          samples: [
            sample(40, 162, 'wifi:hotspot'),
            sample(35, 158, 'wifi:hotspot'),
            sample(1, 160, 'wifi:home'),
          ],
        );

        expect(
          AutoServerSelect.pick(
            [fi, bypassBs],
            subscriptionId: 's1',
            currentNetwork: 'wifi:home',
            now: now,
          )?.id,
          'fi',
        );
        expect(
          AutoServerSelect.switchScore(
            fi,
            64,
            now,
            currentNetwork: 'wifi:home',
          ),
          66,
        );
      },
    );

    test(
      'первый вход в новую сеть после установки под БС не хоронит обычные серверы',
      () {
        final failedOnCell = _server(
          'nl',
          sub: 's1',
          ping: null,
          tested: now.subtract(const Duration(minutes: 5)),
          type: 'url',
          samples: [sample(5, null, 'cell')],
        );
        final deadOnHome = _server(
          'dead-home',
          sub: 's1',
          ping: null,
          tested: now.subtract(const Duration(minutes: 2)),
          type: 'url',
          samples: [sample(2, null, 'wifi:home')],
        );
        final current = _server('cur', sub: 's1', ping: 200, tested: now);

        // падавший только в cell идёт как непроверенный раньше упавшего дома
        final batch = AutoServerSelect.candidatesToMeasure(
          [current, deadOnHome, failedOnCell],
          subscriptionId: 's1',
          current: current,
          limit: 2,
          currentNetwork: 'wifi:home',
          now: now,
        );
        expect(batch.map((s) => s.id), ['cur', 'nl']);
      },
    );

    test(
      'протухший отказ старше суток, чужой pingMs и старый сэмпл без метки не искажают выбор',
      () {
        final expiredHomeFail = _server(
          'office-old-fail',
          sub: 's1',
          ping: 55,
          tested: now.subtract(const Duration(minutes: 10)),
          type: 'url',
          samples: [
            PingSample(
              at: now.subtract(const Duration(days: 3)),
              ms: null,
              type: 'url',
              network: 'wifi:office',
            ),
            sample(10, 55, 'cell'),
          ],
        );
        final freshOfficeFail = _server(
          'office-dead-now',
          sub: 's1',
          ping: null,
          tested: now.subtract(const Duration(minutes: 5)),
          type: 'url',
          samples: [sample(5, null, 'wifi:office')],
        );
        final current = _server('cur', sub: 's1', ping: 200, tested: now);

        final batch = AutoServerSelect.candidatesToMeasure(
          [current, freshOfficeFail, expiredHomeFail],
          subscriptionId: 's1',
          current: current,
          limit: 2,
          currentNetwork: 'wifi:office',
          now: now,
        );
        expect(batch.map((s) => s.id), ['cur', 'office-old-fail']);

        // сервер с историей wifi:home не штрафуется обезличенным сэмплом network: null и упавшим speed в cell
        final homeWithUntaggedNoise = _server(
          'de',
          sub: 's1',
          ping: null,
          tested: now.subtract(const Duration(minutes: 1)),
          type: 'speed',
          samples: [
            sample(3, 55, 'wifi:home'),
            PingSample(
              at: now.subtract(const Duration(minutes: 2)),
              ms: null,
              type: 'url',
            ),
            sample(1, null, 'cell'),
          ],
        );
        final cellFlakyFast = _server(
          'cell-only',
          sub: 's1',
          ping: 40,
          tested: now.subtract(const Duration(minutes: 1)),
          type: 'url',
          samples: [
            sample(10, null, 'cell'),
            sample(5, null, 'cell'),
            sample(1, 40, 'cell'),
          ],
        );
        final homeSteady = _server(
          'home-steady',
          sub: 's1',
          ping: 95,
          tested: now.subtract(const Duration(minutes: 2)),
          type: 'url',
          samples: [sample(2, 95, 'wifi:home')],
        );

        expect(
          AutoServerSelect.latencyScore(
            homeWithUntaggedNoise,
            now,
            currentNetwork: 'wifi:home',
          ),
          55,
        );
        expect(
          AutoServerSelect.switchScore(
            homeWithUntaggedNoise,
            57,
            now,
            currentNetwork: 'wifi:home',
          ),
          59,
        );
        expect(
          AutoServerSelect.pick(
            [cellFlakyFast, homeSteady],
            subscriptionId: 's1',
            currentNetwork: 'wifi:home',
            now: now,
          )?.id,
          'home-steady',
        );
        expect(
          AutoServerSelect.pick(
            [homeSteady, homeWithUntaggedNoise],
            subscriptionId: 's1',
            preferRecentlyTested: 'de',
            currentNetwork: 'wifi:home',
            now: now,
          )?.id,
          'de',
        );
        expect(
          AutoServerSelect.pick(
            [homeSteady, cellFlakyFast],
            subscriptionId: 's1',
            preferRecentlyTested: 'cell-only',
            currentNetwork: 'wifi:home',
            now: now,
          )?.id,
          'home-steady',
        );
      },
    );

    test(
      'нестабильный сервер в этой же сети по-прежнему получает полный штраф',
      () {
        final flakyHome = _server(
          'flaky',
          sub: 's1',
          ping: 60,
          tested: now,
          type: 'url',
          samples: [
            sample(15, 65, 'wifi:home'),
            sample(10, null, 'wifi:home'),
            sample(5, 60, 'wifi:home'),
          ],
        );
        final steadyHome = _server(
          'steady',
          sub: 's1',
          ping: 150,
          tested: now,
          type: 'url',
          samples: [sample(15, 148, 'wifi:home'), sample(5, 150, 'wifi:home')],
        );

        expect(
          AutoServerSelect.pick(
            [flakyHome, steadyHome],
            subscriptionId: 's1',
            currentNetwork: 'wifi:home',
            now: now,
          )?.id,
          'steady',
        );
      },
    );
  });
}
