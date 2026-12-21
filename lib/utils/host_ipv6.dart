import 'dart:io';

import '../core/app_logger.dart';

// для режима Закрывать хватает живого IPv6-стека даже до RA/DHCPv6, чтобы не уйти в bypass;
// для режима Через VPN ниже ищем глобальный адрес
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

  // глобальный unicast: 2000::/3, остальное (link-local, ULA, ::1, mapped, multicast) отсеиваем
  if ((b[0] & 0xe0) != 0x20) return false;
  // 6to4
  if (b[0] == 0x20 && b[1] == 0x02) return false;
  // Teredo
  if (b[0] == 0x20 && b[1] == 0x01 && b[2] == 0x00 && b[3] == 0x00) {
    return false;
  }
  // 2001:2::/48, пул FakeDNS
  if (b[0] == 0x20 &&
      b[1] == 0x01 &&
      b[2] == 0x00 &&
      b[3] == 0x02 &&
      b[4] == 0x00 &&
      b[5] == 0x00) {
    return false;
  }
  // ORCHID и ORCHIDv2
  if (b[0] == 0x20 &&
      b[1] == 0x01 &&
      b[2] == 0x00 &&
      ((b[3] & 0xf0) == 0x10 || (b[3] & 0xf0) == 0x20)) {
    return false;
  }
  // документация: 2001:db8::/32 и 3fff::/20 (RFC 9637)
  if (b[0] == 0x20 && b[1] == 0x01 && b[2] == 0x0d && b[3] == 0xb8) {
    return false;
  }
  if (b[0] == 0x3f && b[1] == 0xff && (b[2] & 0xf0) == 0x00) {
    return false;
  }
  return true;
}
