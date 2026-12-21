#include "windows_outbound_interface.h"

#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <winsock2.h>
#include <ws2tcpip.h>
#include <windows.h>
#include <iphlpapi.h>
#include <netioapi.h>

#include <algorithm>
#include <climits>
#include <cstdio>
#include <cwchar>
#include <vector>

namespace {

bool ReadIpInterface(const NET_LUID& luid,
                     ADDRESS_FAMILY family,
                     ULONG* metric,
                     bool* connected) {
  MIB_IPINTERFACE_ROW row;
  ::InitializeIpInterfaceEntry(&row);
  row.Family = family;
  row.InterfaceLuid = luid;
  if (::GetIpInterfaceEntry(&row) != NO_ERROR) {
    return false;
  }
  *metric = row.Metric;
  *connected = row.Connected != FALSE;
  return true;
}

bool IsVirtualOrTunnelAdapter(const MIB_IF_ROW2& row) {
  if (row.Type == IF_TYPE_SOFTWARE_LOOPBACK ||
      row.Type == IF_TYPE_PROP_VIRTUAL ||
      row.Type == IF_TYPE_TUNNEL) {
    return true;
  }
  if (std::wcsncmp(row.Alias, L"tun-keqdis", 10) == 0) {
    return true;
  }
  const std::wstring desc(row.Description);
  return desc.find(L"Wintun") != std::wstring::npos ||
         desc.find(L"wintun") != std::wstring::npos ||
         desc.find(L"sing") != std::wstring::npos ||
         desc.find(L"TAP") != std::wstring::npos ||
         desc.find(L"WireGuard") != std::wstring::npos;
}

std::string FormatGuid(const GUID& g) {
  char buf[40] = {};
  std::snprintf(buf, sizeof(buf),
                "%08lx-%04x-%04x-%02x%02x-%02x%02x%02x%02x%02x%02x",
                static_cast<unsigned long>(g.Data1), g.Data2, g.Data3,
                g.Data4[0], g.Data4[1], g.Data4[2], g.Data4[3],
                g.Data4[4], g.Data4[5], g.Data4[6], g.Data4[7]);
  return buf;
}

std::string FormatIpv4(const IN_ADDR& addr) {
  char buf[16] = {};
  std::snprintf(buf, sizeof(buf), "%u.%u.%u.%u",
                static_cast<unsigned>(addr.S_un.S_un_b.s_b1),
                static_cast<unsigned>(addr.S_un.S_un_b.s_b2),
                static_cast<unsigned>(addr.S_un.S_un_b.s_b3),
                static_cast<unsigned>(addr.S_un.S_un_b.s_b4));
  return buf;
}

std::string FormatIpv4Subnet(const IN_ADDR& addr, UINT8 prefix_len) {
  const uint8_t a = addr.S_un.S_un_b.s_b1;
  const uint8_t b = addr.S_un.S_un_b.s_b2;
  const uint8_t c = addr.S_un.S_un_b.s_b3;
  const uint8_t d = addr.S_un.S_un_b.s_b4;
  if (a == 127 || (a == 169 && b == 254)) {
    return std::string();
  }
  const uint32_t host = (static_cast<uint32_t>(a) << 24) |
                        (static_cast<uint32_t>(b) << 16) |
                        (static_cast<uint32_t>(c) << 8) |
                        static_cast<uint32_t>(d);
  const UINT8 bits = prefix_len > 32 ? 32 : prefix_len;
  const uint32_t mask = bits == 0 ? 0u : (~0u << (32 - bits));
  const uint32_t net = host & mask;
  char buf[32] = {};
  std::snprintf(buf, sizeof(buf), "%u.%u.%u.%u/%u",
                (net >> 24) & 0xff, (net >> 16) & 0xff,
                (net >> 8) & 0xff, net & 0xff,
                static_cast<unsigned>(bits));
  return buf;
}

}  // namespace

std::wstring FindTunBypassInterface(uint32_t tun_index, bool mihomo_rule) {
  PMIB_IPFORWARD_TABLE2 table = nullptr;
  if (::GetIpForwardTable2(mihomo_rule ? AF_INET : AF_UNSPEC, &table) !=
      NO_ERROR) {
    return L"";
  }

  ULONG best = ULONG_MAX;
  ULONG best_wifi = ULONG_MAX;
  bool found = false;
  bool found_wifi = false;
  NET_LUID luid = {};
  NET_LUID luid_wifi = {};

  for (ULONG i = 0; i < table->NumEntries; ++i) {
    const MIB_IPFORWARD_ROW2& route = table->Table[i];
    if (route.DestinationPrefix.PrefixLength != 0 ||
        route.InterfaceIndex == tun_index) {
      continue;
    }
    MIB_IF_ROW2 ifrow = {};
    ifrow.InterfaceLuid = route.InterfaceLuid;
    if (::GetIfEntry2(&ifrow) != NO_ERROR ||
        ifrow.OperStatus != IfOperStatusUp) {
      continue;
    }

    // адаптер мог пересоздаться между поиском индекса и чтением маршрутов, сверяем и точное имя
    if (ifrow.Type == IF_TYPE_SOFTWARE_LOOPBACK ||
        ::_wcsicmp(ifrow.Alias, L"tun-keqdis") == 0) {
      continue;
    }

    ULONG if_metric = 0;
    bool connected = false;
    if (mihomo_rule) {
      if (ifrow.Type == IF_TYPE_PROP_VIRTUAL) {
        continue;
      }
      if (!ReadIpInterface(route.InterfaceLuid, AF_INET, &if_metric,
                           &connected) ||
          !connected) {
        continue;
      }
    } else if (!ReadIpInterface(route.InterfaceLuid, AF_INET, &if_metric,
                                &connected) &&
               !ReadIpInterface(route.InterfaceLuid, AF_INET6, &if_metric,
                                &connected)) {
      continue;
    }

    const ULONG metric = route.Metric + if_metric;
    // xray отдаёт Wi-Fi первенство над любым проводом, у sing-tun решает только метрика
    if (!mihomo_rule && ifrow.Type == IF_TYPE_IEEE80211) {
      if (metric < best_wifi) {
        best_wifi = metric;
        luid_wifi = route.InterfaceLuid;
        found_wifi = true;
      }
      continue;
    }
    if (metric < best) {
      best = metric;
      luid = route.InterfaceLuid;
      found = true;
    }
  }
  ::FreeMibTable(table);

  if (found_wifi) {
    luid = luid_wifi;
    found = true;
  }
  if (!found) {
    return L"";
  }
  WCHAR alias[NDIS_IF_MAX_STRING_SIZE + 1] = {};
  if (::ConvertInterfaceLuidToAlias(&luid, alias, NDIS_IF_MAX_STRING_SIZE + 1) !=
      NO_ERROR) {
    return L"";
  }
  return alias;
}

std::string GetPhysicalNetworkFingerprint(bool prefer_wifi) {
  PMIB_IPFORWARD_TABLE2 table = nullptr;
  if (::GetIpForwardTable2(AF_UNSPEC, &table) != NO_ERROR || table == nullptr) {
    return std::string();
  }

  uint64_t best_metric = UINT64_MAX;
  uint64_t best_wifi_metric = UINT64_MAX;
  bool found = false;
  bool found_wifi = false;
  NET_LUID best_luid = {};
  NET_LUID best_wifi_luid = {};
  ADDRESS_FAMILY best_family = AF_UNSPEC;
  ADDRESS_FAMILY best_wifi_family = AF_UNSPEC;

  for (ULONG i = 0; i < table->NumEntries; ++i) {
    const MIB_IPFORWARD_ROW2& route = table->Table[i];
    if (route.DestinationPrefix.PrefixLength != 0) {
      continue;
    }
    const ADDRESS_FAMILY family = route.DestinationPrefix.Prefix.si_family;
    if (family != AF_INET && family != AF_INET6) {
      continue;
    }
    MIB_IF_ROW2 ifrow = {};
    ifrow.InterfaceLuid = route.InterfaceLuid;
    if (::GetIfEntry2(&ifrow) != NO_ERROR ||
        ifrow.OperStatus != IfOperStatusUp ||
        IsVirtualOrTunnelAdapter(ifrow)) {
      continue;
    }
    ULONG if_metric = 0;
    bool connected = false;
    if (!ReadIpInterface(route.InterfaceLuid, family, &if_metric, &connected) ||
        !connected) {
      continue;
    }
    const uint64_t metric =
        static_cast<uint64_t>(route.Metric) + static_cast<uint64_t>(if_metric);
    if (prefer_wifi && ifrow.Type == IF_TYPE_IEEE80211) {
      if (!found_wifi || metric < best_wifi_metric ||
          (metric == best_wifi_metric && best_wifi_family != AF_INET &&
           family == AF_INET)) {
        best_wifi_metric = metric;
        best_wifi_luid = route.InterfaceLuid;
        best_wifi_family = family;
        found_wifi = true;
      }
      continue;
    }
    if (!found || metric < best_metric ||
        (metric == best_metric && best_family != AF_INET && family == AF_INET)) {
      best_metric = metric;
      best_luid = route.InterfaceLuid;
      best_family = family;
      found = true;
    }
  }

  if (found_wifi) {
    best_luid = best_wifi_luid;
    found = true;
  }

  SOCKADDR_INET best_v4_gw = {};
  uint64_t best_v4_metric = UINT64_MAX;
  if (found) {
    for (ULONG i = 0; i < table->NumEntries; ++i) {
      const MIB_IPFORWARD_ROW2& route = table->Table[i];
      if (route.InterfaceLuid.Value != best_luid.Value ||
          route.DestinationPrefix.PrefixLength != 0 ||
          route.DestinationPrefix.Prefix.si_family != AF_INET) {
        continue;
      }
      if (route.Metric < best_v4_metric) {
        best_v4_metric = route.Metric;
        best_v4_gw = route.NextHop;
      }
    }
  }
  ::FreeMibTable(table);

  if (!found) {
    return std::string();
  }

  MIB_IF_ROW2 chosen = {};
  chosen.InterfaceLuid = best_luid;
  if (::GetIfEntry2(&chosen) != NO_ERROR) {
    return std::string();
  }
  if (chosen.Type == IF_TYPE_WWANPP || chosen.Type == IF_TYPE_WWANPP2) {
    return "cell";
  }
  const std::string kind = chosen.Type == IF_TYPE_IEEE80211 ? "wifi" : "eth";

  std::vector<std::string> subnets;
  PMIB_UNICASTIPADDRESS_TABLE uni_table = nullptr;
  if (::GetUnicastIpAddressTable(AF_INET, &uni_table) == NO_ERROR &&
      uni_table != nullptr) {
    for (ULONG i = 0; i < uni_table->NumEntries; ++i) {
      const MIB_UNICASTIPADDRESS_ROW& u = uni_table->Table[i];
      if (u.InterfaceLuid.Value != best_luid.Value ||
          u.DadState == IpDadStateInvalid ||
          u.DadState == IpDadStateDuplicate) {
        continue;
      }
      const std::string sub =
          FormatIpv4Subnet(u.Address.Ipv4.sin_addr, u.OnLinkPrefixLength);
      if (!sub.empty() &&
          std::find(subnets.begin(), subnets.end(), sub) == subnets.end()) {
        subnets.push_back(sub);
      }
    }
    ::FreeMibTable(uni_table);
  }
  std::sort(subnets.begin(), subnets.end());
  std::string sub_joined;
  for (size_t i = 0; i < subnets.size(); ++i) {
    if (i > 0) sub_joined += ",";
    sub_joined += subnets[i];
  }

  std::string gw_ip;
  if (best_v4_gw.si_family == AF_INET &&
      best_v4_gw.Ipv4.sin_addr.S_un.S_addr != 0) {
    gw_ip = FormatIpv4(best_v4_gw.Ipv4.sin_addr);
  }

  return kind + "|guid=" + FormatGuid(chosen.InterfaceGuid) +
         "|sub=" + sub_joined + "|gw=" + gw_ip;
}
