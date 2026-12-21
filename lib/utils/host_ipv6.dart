import 'dart:io';

import '../core/app_logger.dart';

// без IPv6 на TUN весь IPv6-трафик утекает мимо туннеля, а при выключенном в системе IPv6 ядро
// не поднимает TUN с IPv6-адресом. для режима «Закрывать» смотрим наличие живого IPv6-стека (даже
// до получения RA/DHCPv6), чтобы не понижать защиту в bypass; для «Пускать через VPN» нужны глобальные.
Future<bool> hostHasIpv6Stack({String? excludeInterfaceName}) async {
  try {
    final interfaces = await NetworkInterface.list(
      includeLoopback: false,
      includeLinkLocal: true,
      type: InternetAddressType.IPv6,
    );
    for (final iface in interfaces) {
      if (isIgnoredIpv6Interface(
        iface.name,
        excludeInterfaceName: excludeInterfaceName,
      )) {
        continue;
      }
      if (iface.addresses.isNotEmpty) return true;
    }
  } catch (e) {
    AppLogger.instance.debug('Network interfaces not listed', error: e);
  }
  return false;
}

Future<bool> hostHasGlobalIpv6({String? excludeInterfaceName}) async {
  try {
    final interfaces = await NetworkInterface.list(
      includeLoopback: false,
      includeLinkLocal: false,
      type: InternetAddressType.IPv6,
    );
    for (final iface in interfaces) {
      if (isIgnoredIpv6Interface(
        iface.name,
        excludeInterfaceName: excludeInterfaceName,
      )) {
        continue;
      }
      for (final addr in iface.addresses) {
        if (isGlobalIpv6(addr.address)) return true;
      }
    }
  } catch (e) {
    // не перечислилось, считаем что IPv6 нет: лишний адрес на адаптере опаснее пропущенной утечки
    AppLogger.instance.debug('Network interfaces not listed', error: e);
  }
  return false;
}

bool isIgnoredIpv6Interface(String name, {String? excludeInterfaceName}) {
  if (excludeInterfaceName != null && name == excludeInterfaceName) return true;
  final lowerName = name.toLowerCase();
  return lowerName.contains('teredo') ||
      lowerName.contains('isatap') ||
      lowerName == 'vethernet (wsl)' ||
      lowerName.startsWith('vethernet (wsl (') ||
      lowerName == 'vethernet (default switch)' ||
      lowerName.startsWith('docker') ||
      RegExp(r'^br-[0-9a-f]{12}$').hasMatch(lowerName) ||
      lowerName.startsWith('virbr') ||
      lowerName.startsWith('vmnet');
}

bool isGlobalIpv6(String raw) {
  final address = raw.split('%').first.trim();
  final parsed = InternetAddress.tryParse(address);
  if (parsed == null || parsed.type != InternetAddressType.IPv6) return false;
  final b = parsed.rawAddress;
  if (b.length != 16) return false;

  // global unicast is 2000::/3; excludes ::, ::1, ::ffff:0:0/96, fc00::/7, fe80::/10, ff00::/8
  if ((b[0] & 0xe0) != 0x20) return false;
  // 2002::/16 (6to4)
  if (b[0] == 0x20 && b[1] == 0x02) return false;
  // 2001:0::/32 (Teredo)
  if (b[0] == 0x20 && b[1] == 0x01 && b[2] == 0x00 && b[3] == 0x00) {
    return false;
  }
  // 2001:2::/48 (benchmarking / FakeDNS)
  if (b[0] == 0x20 &&
      b[1] == 0x01 &&
      b[2] == 0x00 &&
      b[3] == 0x02 &&
      b[4] == 0x00 &&
      b[5] == 0x00) {
    return false;
  }
  // 2001:10::/28 (ORCHID) and 2001:20::/28 (ORCHIDv2)
  if (b[0] == 0x20 &&
      b[1] == 0x01 &&
      b[2] == 0x00 &&
      ((b[3] & 0xf0) == 0x10 || (b[3] & 0xf0) == 0x20)) {
    return false;
  }
  // 2001:db8::/32 (documentation)
  if (b[0] == 0x20 && b[1] == 0x01 && b[2] == 0x0d && b[3] == 0xb8) {
    return false;
  }
  // 3fff::/20 (documentation, RFC 9637)
  if (b[0] == 0x3f && b[1] == 0xff && (b[2] & 0xf0) == 0x00) {
    return false;
  }
  return true;
}
