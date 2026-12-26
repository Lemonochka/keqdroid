import 'package:flutter_test/flutter_test.dart';
import 'package:keqdroid/models/app_settings.dart';
import 'package:keqdroid/services/auto_select_home.dart';
import 'package:keqdroid/services/auto_select_watchdog.dart';
import 'package:keqdroid/services/auto_server_select.dart';

// Сторож автовыбора: когда он просыпается и когда меняет сервер.
//
// Главное, что здесь сторожится: с рабочего сервера уйти нельзя. Прослушка
// может разбудить судью сколько угодно раз, но решает всегда свежий замер:
// текущий ответил, и мы остаёмся, что бы ни показалось прослушке.
({String id, bool success, int? latencyMs}) _ok(String id, int ms) =>
    (id: id, success: true, latencyMs: ms);
({String id, bool success, int? latencyMs}) _dead(String id) =>
    (id: id, success: false, latencyMs: null);

void main() {
  group('судья: с рабочего сервера не уходим', () {
    test('текущий ответил — остаёмся, даже если соседи быстрее', () {
      final verdict = AutoServerSelect.judge(
        currentId: 'cur',
        results: [_ok('cur', 300), _ok('fast', 20)],
        batchComplete: true,
      );
      expect(verdict.decided, isTrue);
      expect(verdict.nextId, isNull);
    });

    test('медленный ответ — всё равно ответ', () {
      final verdict = AutoServerSelect.judge(
        currentId: 'cur',
        results: [_ok('cur', 900)],
        batchComplete: false,
      );
      expect(verdict.nextId, isNull);
      expect(verdict.decided, isTrue);
    });

    test('пока текущий не ответил, соседи ничего не решают', () {
      // Результаты приходят по мере готовности. Сервер, который просто
      // дальше соседей, иначе проигрывал бы гонку и покидался живым.
      final verdict = AutoServerSelect.judge(
        currentId: 'cur',
        results: [_ok('a', 40), _ok('b', 60), _ok('c', 90)],
        batchComplete: false,
      );
      expect(verdict.decided, isFalse);
    });
  });

  group('судья: уходим только на живой', () {
    test('текущий не ответил — самый быстрый из ответивших', () {
      final verdict = AutoServerSelect.judge(
        currentId: 'cur',
        results: [_dead('cur'), _ok('slow', 200), _ok('fast', 50), _dead('x')],
        batchComplete: true,
      );
      expect(verdict.nextId, 'fast');
    });

    test('мёртвые соседи со старым хорошим пингом не выбираются', () {
      // В замер они попадают, но не отвечают, и выбор их не видит.
      final verdict = AutoServerSelect.judge(
        currentId: 'cur',
        results: [_dead('cur'), _dead('old-best'), _ok('alive', 180)],
        batchComplete: true,
      );
      expect(verdict.nextId, 'alive');
    });

    test('отказ текущего и первый живой сосед — не ждём конца замера', () {
      // Живой тест: Vless отказал через 0,7 с, а замер ещё 3,7 с ждал
      // таймаута сервера, который к решению отношения не имел.
      final verdict = AutoServerSelect.judge(
        currentId: 'cur',
        results: [_dead('cur'), _ok('alive', 80)],
        batchComplete: false,
      );
      expect(verdict.nextId, 'alive');
    });

    test('отказ текущего, соседи ещё молчат — ждём соседей', () {
      final verdict = AutoServerSelect.judge(
        currentId: 'cur',
        results: [_dead('cur'), _dead('x')],
        batchComplete: false,
      );
      expect(verdict.decided, isFalse);
    });

    test('не ответил никто — остаёмся: это сеть или всё сразу', () {
      final verdict = AutoServerSelect.judge(
        currentId: 'cur',
        results: [_dead('cur'), _dead('a'), _dead('b')],
        batchComplete: true,
      );
      expect(verdict.decided, isTrue);
      expect(verdict.nextId, isNull);
    });
  });

  group('прослушка', () {
    test('первый же отказ ядра будит судью', () {
      // Только отказ и ловит сервер, отвечающий сбросом соединения: сброс приносит
      // байт, тишины нет. Разбудить судью ещё не повод менять сервер: решает замер.
      expect(AutoSelectWatchdog.dialFailuresSuggestDeadServer(1), isTrue);
      expect(AutoSelectWatchdog.dialFailuresSuggestDeadServer(0), isFalse);
    });

    test('живой сервер тишины не набирает', () {
      // Отправленное подтверждается самое позднее в следующую секунду.
      var s = const SilenceStreak();
      for (var i = 0; i < 20; i++) {
        s = s.next(sent: 400, received: 0);
        expect(AutoSelectWatchdog.trafficStalled(s.silent), isFalse);
        s = s.next(sent: 0, received: 60);
      }
    });

    test('мёртвый сервер набирает тишину и через паузы повторов', () {
      // Приложения долбят мёртвый сервер не каждую секунду: между повторами
      // пустые секунды, и они счёт не сбрасывают.
      var s = const SilenceStreak();
      s = s.next(sent: 300, received: 0);
      s = s.next(sent: 0, received: 0);
      s = s.next(sent: 0, received: 0);
      expect(AutoSelectWatchdog.trafficStalled(s.silent), isFalse);
      s = s.next(sent: 300, received: 0);
      expect(AutoSelectWatchdog.trafficStalled(s.silent), isTrue);
    });

    test('далёкие тихие секунды в тревогу не складываются', () {
      var s = const SilenceStreak();
      s = s.next(sent: 300, received: 0);
      for (var i = 0; i <= AutoSelectWatchdog.streakGapSeconds; i++) {
        s = s.next(sent: 0, received: 0);
      }
      s = s.next(sent: 300, received: 0);
      expect(s.silent, 1);
    });

    test('любой пришедший байт — тишина с нуля', () {
      var s = const SilenceStreak();
      s = s.next(sent: 300, received: 0);
      s = s.next(sent: 300, received: 1);
      expect(s.silent, 0);
    });

    test('на десктопе тишины нужно больше', () {
      // Там счётчики не видят подтверждений TCP, и пара тихих секунд бывает
      // и у живого сервера.
      expect(
        AutoSelectWatchdog.trafficStalled(
          AutoSelectWatchdog.silentSecondsBeforeCheck,
          desktop: true,
        ),
        isFalse,
      );
      expect(
        AutoSelectWatchdog.trafficStalled(
          AutoSelectWatchdog.desktopSilentSecondsBeforeCheck,
          desktop: true,
        ),
        isTrue,
      );
    });

    test('одна тихая секунда — ещё не повод', () {
      expect(AutoSelectWatchdog.trafficStalled(1), isFalse);
      expect(
        AutoSelectWatchdog.trafficStalled(
          AutoSelectWatchdog.silentSecondsBeforeCheck,
        ),
        isTrue,
      );
    });

    test('страховка: ушло и ничего не пришло — зовём судью', () {
      expect(
        AutoSelectWatchdog.shouldProbe(
          connected: true,
          autoSelectOn: true,
          trafficMoved: false,
          trafficSent: true,
        ),
        isTrue,
      );
    });

    test('страховка: пришло — сервер отвечает', () {
      expect(
        AutoSelectWatchdog.shouldProbe(
          connected: true,
          autoSelectOn: true,
          trafficMoved: true,
          trafficSent: true,
        ),
        isFalse,
      );
    });

    test('страховка: телефон лежит — замер никто не просил', () {
      // Живой тест: без этого ядро замера поднималось раз в полминуты.
      expect(
        AutoSelectWatchdog.shouldProbe(
          connected: true,
          autoSelectOn: true,
          trafficMoved: false,
          trafficSent: false,
        ),
        isFalse,
      );
    });

    test('страховка молчит при выключенном автовыборе', () {
      expect(
        AutoSelectWatchdog.shouldProbe(
          connected: true,
          autoSelectOn: false,
          trafficMoved: false,
          trafficSent: true,
        ),
        isFalse,
      );
    });
  });

  group('предохранитель от беготни по кругу', () {
    final t0 = DateTime(2026, 9, 23, 12);

    test('первые переезды разрешены', () {
      expect(AutoSelectWatchdog.switchAllowed(const [], t0), isTrue);
      expect(AutoSelectWatchdog.switchAllowed([t0], t0), isTrue);
    });

    test('лимит за окно — и сторож отходит в сторону', () {
      final recent = [
        for (var i = 0; i < AutoSelectWatchdog.maxSwitchesPerWindow; i++)
          t0.add(Duration(seconds: 10 * i)),
      ];
      expect(
        AutoSelectWatchdog.switchAllowed(
          recent,
          t0.add(const Duration(seconds: 40)),
        ),
        isFalse,
      );
    });

    test('после окна снова можно', () {
      final recent = [
        for (var i = 0; i < AutoSelectWatchdog.maxSwitchesPerWindow; i++) t0,
      ];
      expect(
        AutoSelectWatchdog.switchAllowed(
          recent,
          t0.add(AutoSelectWatchdog.switchWindow),
        ),
        isTrue,
      );
    });
  });

  group('мёртвая зона', () {
    test('после обычной проверки пауза прежняя', () {
      expect(
        AutoSelectWatchdog.quietAfterRound(deadRounds: 0),
        AutoSelectWatchdog.quietAfterCheck,
      );
    });

    test('пока не отвечает никто, пауза растёт до потолка', () {
      final pauses = [
        for (var n = 1; n <= 8; n++)
          AutoSelectWatchdog.quietAfterRound(deadRounds: n).inSeconds,
      ];
      expect(pauses, [15, 30, 60, 120, 120, 120, 120, 120]);
    });
  });

  group('прыжок в соседнюю подписку', () {
    final t0 = DateTime(2026, 10, 28, 9);
    DateTime at(int seconds) => t0.add(Duration(seconds: seconds));

    test('в лифте молчат все — раунды не считаются вовсе', () {
      var outage = const SubscriptionOutage();
      for (var i = 0; i < 10; i++) {
        outage = outage.afterRound(
          subscriptionId: 'own',
          ownAnswered: false,
          othersAnswered: false,
          now: at(25 * i),
        );
      }
      expect(outage.rounds, 0);
      expect(outage.shouldJump, isFalse);
    });

    test('своя молчит, соседняя отвечает два раунда — прыгаем', () {
      var outage = const SubscriptionOutage().afterRound(
        subscriptionId: 'own',
        ownAnswered: false,
        othersAnswered: true,
        now: at(0),
      );
      expect(outage.shouldJump, isFalse);
      expect(outage.suspects('own'), isTrue);

      outage = outage.afterRound(
        subscriptionId: 'own',
        ownAnswered: false,
        othersAnswered: true,
        now: at(25),
      );
      expect(outage.shouldJump, isTrue);
    });

    test('раунд без связи между ними счёт не сбрасывает и не двигает', () {
      var outage = const SubscriptionOutage().afterRound(
        subscriptionId: 'own',
        ownAnswered: false,
        othersAnswered: true,
        now: at(0),
      );
      outage = outage.afterRound(
        subscriptionId: 'own',
        ownAnswered: false,
        othersAnswered: false,
        now: at(25),
      );
      expect(outage.rounds, 1);
      outage = outage.afterRound(
        subscriptionId: 'own',
        ownAnswered: false,
        othersAnswered: true,
        now: at(50),
      );
      expect(outage.shouldJump, isTrue);
    });

    test('свой ответил — подозрение снято', () {
      var outage = const SubscriptionOutage().afterRound(
        subscriptionId: 'own',
        ownAnswered: false,
        othersAnswered: true,
        now: at(0),
      );
      outage = outage.afterRound(
        subscriptionId: 'own',
        ownAnswered: true,
        othersAnswered: true,
        now: at(25),
      );
      expect(outage.rounds, 0);
      expect(outage.suspects('own'), isFalse);
    });

    test('давний раунд с новым в пару не складывается', () {
      var outage = const SubscriptionOutage().afterRound(
        subscriptionId: 'own',
        ownAnswered: false,
        othersAnswered: true,
        now: at(0),
      );
      outage = outage.afterRound(
        subscriptionId: 'own',
        ownAnswered: false,
        othersAnswered: true,
        now: t0.add(
          SubscriptionOutage.forgetAfter + const Duration(seconds: 1),
        ),
      );
      expect(outage.rounds, 1);
      expect(outage.shouldJump, isFalse);
    });

    test('другая подписка начинает счёт заново', () {
      var outage = const SubscriptionOutage().afterRound(
        subscriptionId: 'own',
        ownAnswered: false,
        othersAnswered: true,
        now: at(0),
      );
      outage = outage.afterRound(
        subscriptionId: 'neighbour',
        ownAnswered: false,
        othersAnswered: true,
        now: at(25),
      );
      expect(outage.rounds, 1);
      expect(outage.suspects('own'), isFalse);
      expect(outage.suspects('neighbour'), isTrue);
    });
  });

  group('свой сервер, пока сидим в соседней подписке', () {
    final t0 = DateTime(2026, 10, 28, 9);
    DateTime minute(int n) => t0.add(NeighbourHomePace.every * n);

    test('после лифта назад через две минуты, а не через 10-15', () {
      var pace = const NeighbourHomePace();
      var home = const AutoSelectHome(
        subscriptionId: 'own',
        homeId: 'home',
        pickedId: 'neighbour',
      );
      final answers = [false, false, false, true, true];
      for (var i = 0; i < answers.length; i++) {
        expect(pace.due(minute(i)), isTrue, reason: 'минута $i');
        pace = pace.afterCheck(homeAnswered: answers[i], now: minute(i));
        home = home.afterCheck(homeAnswered: answers[i]);
      }
      expect(home.shouldReturn, isTrue);
      expect(
        NeighbourHomePace.every * AutoSelectHome.returnAfter,
        lessThanOrEqualTo(const Duration(minutes: 2)),
      );
    });

    test(
      'после пяти промахов подряд пауза 15 минут, потом снова пять попыток',
      () {
        var pace = const NeighbourHomePace();
        for (var i = 0; i < NeighbourHomePace.missesBeforePause; i++) {
          expect(pace.due(minute(i)), isTrue);
          pace = pace.afterCheck(homeAnswered: false, now: minute(i));
        }
        final last = minute(NeighbourHomePace.missesBeforePause - 1);
        expect(pace.due(last.add(const Duration(minutes: 14))), isFalse);
        final resumed = last.add(const Duration(minutes: 15));
        expect(pace.due(resumed), isTrue);

        pace = pace.afterCheck(homeAnswered: false, now: resumed);
        expect(pace.misses, 1);
        expect(pace.due(resumed.add(NeighbourHomePace.every)), isTrue);
      },
    );

    test('ответ своего сбрасывает счёт промахов', () {
      var pace = const NeighbourHomePace();
      for (var i = 0; i < NeighbourHomePace.missesBeforePause - 1; i++) {
        pace = pace.afterCheck(homeAnswered: false, now: minute(i));
      }
      pace = pace.afterCheck(homeAnswered: true, now: minute(4));
      expect(pace.misses, 0);
      expect(pace.pausedUntil, isNull);
    });
  });

  test('замер судьи короче, чем обычный пинг, но не впритык', () {
    // Мерим, жив ли, а не насколько быстр: живой сервер отвечает за доли
    // секунды, но на загруженном LTE нужен запас, иначе рабочий сервер
    // выглядел бы мёртвым.
    expect(AutoSelectWatchdog.judgeTimeoutSeconds, greaterThanOrEqualTo(3));
    expect(AutoSelectWatchdog.judgeTimeoutSeconds, lessThanOrEqualTo(6));
  });

  group('режим реакции автовыбора', () {
    test('пресеты и неизвестное значение возвращают обычный', () {
      expect(AutoSelectPace.fromSetting('calm'), same(AutoSelectPace.calm));
      expect(AutoSelectPace.fromSetting('normal'), same(AutoSelectPace.normal));
      expect(AutoSelectPace.fromSetting('fast'), same(AutoSelectPace.fast));
      expect(AutoSelectPace.fromSetting('other'), same(AutoSelectPace.normal));

      expect(AutoSelectPace.normal.judgeTimeoutSeconds, 4);
      expect(AutoSelectPace.fast.judgeTimeoutSeconds, 3);
      expect(AutoSelectPace.calm.judgeTimeoutSeconds, 5);
      expect(AutoSelectPace.fast.probeEvery, const Duration(seconds: 10));
      expect(AutoSelectPace.calm.probeEvery, const Duration(seconds: 60));
    });

    test('порог тишины и рост паузы мёртвой зоны следуют выбранному режиму', () {
      expect(AutoSelectPace.fast.trafficStalled(1), isTrue);
      expect(AutoSelectPace.fast.trafficStalled(1, desktop: true), isFalse);
      expect(AutoSelectPace.fast.trafficStalled(2, desktop: true), isTrue);
      expect(AutoSelectPace.calm.trafficStalled(3), isFalse);
      expect(AutoSelectPace.calm.trafficStalled(4), isTrue);
      expect(AutoSelectPace.calm.trafficStalled(7, desktop: true), isFalse);
      expect(AutoSelectPace.calm.trafficStalled(8, desktop: true), isTrue);

      expect(
        [
          for (var n = 0; n <= 6; n++)
            AutoSelectPace.fast.quietAfterRound(deadRounds: n).inSeconds,
        ],
        [5, 5, 10, 20, 40, 80, 120],
      );
      expect(
        [
          for (var n = 0; n <= 4; n++)
            AutoSelectPace.calm.quietAfterRound(deadRounds: n).inSeconds,
        ],
        [30, 30, 60, 120, 120],
      );
    });

    test('ручной режим применяет одно значение тишины и свои интервалы', () {
      const preset = AppSettings(autoSelectSpeed: AppSettings.autoSelectSpeedCalm);
      expect(AutoSelectPace.fromSettings(preset), AutoSelectPace.calm);

      const custom = AppSettings(
        autoSelectSpeed: AppSettings.autoSelectSpeedCalm,
        autoSelectCustom: true,
        autoSelectTimeoutSeconds: 7,
        autoSelectSilenceSeconds: 6,
        autoSelectProbeSeconds: 20,
        autoSelectQuietSeconds: 9,
      );
      final pace = AutoSelectPace.fromSettings(custom);
      expect(pace.judgeTimeoutSeconds, 7);
      expect(pace.silentSecondsBeforeCheck, 6);
      expect(pace.desktopSilentSecondsBeforeCheck, 6);
      expect(pace.probeEvery, const Duration(seconds: 20));
      expect(pace.quietAfterCheck, const Duration(seconds: 9));
      expect(pace.trafficStalled(5), isFalse);
      expect(pace.trafficStalled(6), isTrue);
      expect(pace.trafficStalled(5, desktop: true), isFalse);
      expect(pace.trafficStalled(6, desktop: true), isTrue);

      final copy = AutoSelectPace.fromSettings(custom);
      expect(pace, equals(copy));
      expect(pace.hashCode, equals(copy.hashCode));
      expect(pace, isNot(equals(AutoSelectPace.calm)));

      final fastCustom = AutoSelectPace.fromSettings(
        custom.copyWith(autoSelectQuietSeconds: 2),
      );
      expect(
        [
          for (var n = 0; n <= 7; n++)
            fastCustom.quietAfterRound(deadRounds: n).inSeconds,
        ],
        [2, 2, 4, 8, 16, 32, 64, 120],
      );
      final slowCustom = AutoSelectPace.fromSettings(
        custom.copyWith(autoSelectQuietSeconds: 60),
      );
      expect(
        [
          for (var n = 0; n <= 3; n++)
            slowCustom.quietAfterRound(deadRounds: n).inSeconds,
        ],
        [60, 60, 120, 120],
      );
    });
  });
}
