// From a VS developer prompt: cl /EHsc /std:c++17 windows_outbound_interface_test.cpp iphlpapi.lib ws2_32.lib
// Simulate competing default routes without modifying the host network.
#define WIN32_LEAN_AND_MEAN
#include <winsock2.h>
#include <ws2tcpip.h>
#include <windows.h>
#include <iphlpapi.h>
#include <netioapi.h>
#include <cstdio>
#include <cstdlib>
#include <cwchar>
#include <string>

namespace {
const wchar_t* candidate;
ULONG candidate_type;
bool with_physical;

ULONG Routes(ADDRESS_FAMILY, PMIB_IPFORWARD_TABLE2* output) {
  auto* table = static_cast<PMIB_IPFORWARD_TABLE2>(
      std::calloc(1, sizeof(MIB_IPFORWARD_TABLE2) + sizeof(MIB_IPFORWARD_ROW2)));
  if (!table) return ERROR_NOT_ENOUGH_MEMORY;
  table->NumEntries = with_physical ? 2 : 1;
  for (ULONG i = 0; i < table->NumEntries; ++i) {
    table->Table[i].InterfaceIndex = i + 1;
    table->Table[i].InterfaceLuid.Value = i + 1;
    table->Table[i].Metric = 10 * i;
  }
  *output = table;
  return NO_ERROR;
}

ULONG Alias(const NET_LUID* luid, WCHAR* buffer, size_t count) {
  return wcscpy_s(buffer, count, luid->Value == 1 ? candidate : L"Ethernet");
}

ULONG Interface(PMIB_IF_ROW2 row) {
  row->OperStatus = IfOperStatusUp;
  row->Type = row->InterfaceLuid.Value == 1 ? candidate_type : IF_TYPE_ETHERNET_CSMACD;
  return Alias(&row->InterfaceLuid, row->Alias, _countof(row->Alias));
}

ULONG IpInterface(PMIB_IPINTERFACE_ROW row) {
  row->Metric = 1;
  row->Connected = TRUE;
  return NO_ERROR;
}
void FreeRoutes(void* table) { std::free(table); }
}  // namespace

#define GetIpForwardTable2 Routes
#define GetIfEntry2 Interface
#define GetIpInterfaceEntry IpInterface
#define ConvertInterfaceLuidToAlias Alias
#define FreeMibTable FreeRoutes
#include "../../windows/runner/windows_outbound_interface.cpp"

int main() {
  int failures = 0;
  auto check = [&](bool mihomo, const wchar_t* expected, unsigned index = 77) {
    const auto actual = FindTunBypassInterface(index, mihomo);
    if (actual != expected) {
      std::wprintf(L"unexpected %ls for %ls: %ls\n", mihomo ? L"mihomo" : L"xray",
                   candidate, actual.c_str());
      ++failures;
    }
  };
  with_physical = true;
  candidate_type = IF_TYPE_ETHERNET_CSMACD;
  candidate = L"tun-keqdis";
  check(false, L"Ethernet", 1);
  check(false, L"Ethernet");
  check(true, L"Ethernet");
  candidate = L"TUN-KEQDIS";
  check(false, L"Ethernet");
  candidate = L"tun-keqdis-lab";
  check(false, candidate);
  candidate_type = IF_TYPE_SOFTWARE_LOOPBACK;
  candidate = L"Loopback";
  check(false, L"Ethernet");
  check(true, L"Ethernet");
  with_physical = false;
  check(false, L"");
  check(true, L"");
  return failures;
}
