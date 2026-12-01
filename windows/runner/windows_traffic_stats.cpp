#include "windows_traffic_stats.h"

#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <winsock2.h>
#include <ws2tcpip.h>
#include <windows.h>
#include <iphlpapi.h>
#include <netioapi.h>

#include <cstring>
#include <string>

namespace {

bool IsVirtualVpnAdapter(const MIB_IF_ROW2& row) {
  if (row.OperStatus != IfOperStatusUp) {
    return false;
  }
  if (row.Type == IF_TYPE_PROP_VIRTUAL) {
    return true;
  }
  const std::wstring desc(row.Description);
  return desc.find(L"Wintun") != std::wstring::npos ||
         desc.find(L"wintun") != std::wstring::npos ||
         desc.find(L"sing") != std::wstring::npos ||
         desc.find(L"TAP") != std::wstring::npos ||
         desc.find(L"WireGuard") != std::wstring::npos;
}

bool IsLoopbackAdapter(const MIB_IF_ROW2& row) {
  return row.Type == IF_TYPE_SOFTWARE_LOOPBACK;
}

}  // namespace

bool ReadSessionTrafficCounters(const char* mode,
                                uint64_t* in_octets,
                                uint64_t* out_octets) {
  if (in_octets == nullptr || out_octets == nullptr) {
    return false;
  }
  const bool proxy_mode =
      mode != nullptr && std::strcmp(mode, "proxy") == 0;
  *in_octets = 0;
  *out_octets = 0;

  MIB_IF_TABLE2* table = nullptr;
  if (::GetIfTable2(&table) != NO_ERROR || table == nullptr) {
    return false;
  }

  uint64_t virtual_in = 0;
  uint64_t virtual_out = 0;
  uint64_t loop_in = 0;
  uint64_t loop_out = 0;

  for (ULONG i = 0; i < table->NumEntries; ++i) {
    const MIB_IF_ROW2& row = table->Table[i];
    if (IsVirtualVpnAdapter(row)) {
      virtual_in += row.InOctets;
      virtual_out += row.OutOctets;
    } else if (IsLoopbackAdapter(row)) {
      loop_in += row.InOctets;
      loop_out += row.OutOctets;
    }
  }

  ::FreeMibTable(table);

  if (proxy_mode) {
    *in_octets = loop_in;
    *out_octets = loop_out;
    return true;
  }

  *in_octets = virtual_in;
  *out_octets = virtual_out;
  return true;
}
