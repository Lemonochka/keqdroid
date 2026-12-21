import 'package:flutter_test/flutter_test.dart';
import 'package:keqdroid/utils/host_ipv6.dart';

void main() {
  group('isGlobalIpv6', () {
    test('accepts global unicast IPv6 addresses', () {
      for (final addr in const [
        '2001:4860:4860::8888',
        '2606:4700:4700::1111',
        '2a02:6b8::feed:0ff',
        '2001:db9::1',
        '2001:4860:4860::8888%en0',
        '  2606:2800:220:1:248:1893:25c8:1946  ',
      ]) {
        expect(isGlobalIpv6(addr), isTrue, reason: addr);
      }
    });

    test(
      'rejects non-global, tunnel, documentation, and invalid addresses',
      () {
        for (final addr in const [
          '',
          'not-an-ip',
          '192.0.2.1',
          '::',
          '::1',
          '::ffff:192.0.2.1',
          '::ffff:2001:db8::1',
          'fe80::1',
          'fe90::1',
          'febf::1',
          'fc00::1',
          'fd12:3456:789a::1',
          'ff02::1',
          '2001:0::1',
          '2001:0000:4136:e378:8000:63bf:3fff:fdd2',
          '2001::1',
          '2001:2::1',
          '2001:10::1',
          '2001:20::1',
          '2001:db8::1',
          '3fff::1',
          '3fff:fff::1',
          '2002:c000:0201::1',
          '100::1',
          '64:ff9b::192.0.2.1',
        ]) {
          expect(isGlobalIpv6(addr), isFalse, reason: addr);
        }
      },
    );
  });

  test('hostHasIpv6Stack returns a bool without throwing', () async {
    expect(
      await hostHasIpv6Stack(excludeInterfaceName: 'tun-keqdis'),
      isA<bool>(),
    );
  });

  group('isIgnoredIpv6Interface', () {
    test('keeps external Hyper-V switches and normal interfaces', () {
      for (final name in const [
        'vEthernet (External)',
        'vEthernet (WSL-External)',
        'Ethernet',
        'br-lan',
      ]) {
        expect(isIgnoredIpv6Interface(name), isFalse, reason: name);
      }
    });

    test(
      'skips WSL, Default Switch, tunnel, bridge, and excluded adapters',
      () {
        for (final name in const [
          'vEthernet (WSL)',
          'vEthernet (WSL (Hyper-V firewall))',
          'vEthernet (Default Switch)',
          'docker0',
          'Teredo Tunneling Pseudo-Interface',
        ]) {
          expect(isIgnoredIpv6Interface(name), isTrue, reason: name);
        }
        expect(
          isIgnoredIpv6Interface(
            'tun-keqdis',
            excludeInterfaceName: 'tun-keqdis',
          ),
          isTrue,
        );
      },
    );
  });
}
