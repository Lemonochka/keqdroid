import 'package:flutter_test/flutter_test.dart';
import 'package:keqdroid/utils/fake_ip.dart';
import 'package:keqdroid/utils/mihomo_config_gen.dart';

// Список не подменять один на все ядра: mihomo читает его как есть, xray и
// sing-box в переводе на синтаксис правил.
void main() {
  test('mihomo берёт тот же список с многоуровневой маской +.', () {
    expect(MihomoConfigGen.fakeIpFilter, same(kFakeIpFilter));
    expect(
      kFakeIpFilter.where((e) => e.startsWith('*.')),
      isEmpty,
      reason: 'в mihomo *. ловит только один уровень и пропускает корень и 0.pool.ntp.org',
    );
    expect(kFakeIpFilter, containsAll([
      '+.lan',
      '+.ntp.org',
      '+.msftconnecttest.com',
      '+.mtalk.google.com',
      '+.stun.*.*',
    ]));
  });

  test('перевод в синтаксис правил', () {
    final rules = fakeIpFilterAsRules();
    expect(rules, hasLength(kFakeIpFilter.length));
    expect(rules, contains('full:localhost'));
    expect(rules, contains('full:connectivitycheck.gstatic.com'));
    expect(rules, contains('domain:lan'));
    expect(rules, contains('domain:msftconnecttest.com'));
    expect(rules, contains('domain:mtalk.google.com'));
    expect(rules, contains(r'regexp:^time\.[^.]+\.com$'));
    expect(rules, contains(r'regexp:^(?:.+\.)?stun\.[^.]+\.[^.]+$'));
  });

  test('регулярные выражения ловят ровно свои метки', () {
    final single = RegExp(r'^time\.[^.]+\.com$');
    expect(single.hasMatch('time.windows.com'), isTrue);
    expect(single.hasMatch('time.a.b.com'), isFalse);

    final deep = RegExp(r'^(?:.+\.)?stun\.[^.]+\.[^.]+$');
    expect(deep.hasMatch('stun.example.org'), isTrue);
    expect(deep.hasMatch('eu.1.stun.example.org'), isTrue);
    expect(deep.hasMatch('notstun.example.org'), isFalse);
  });
}
