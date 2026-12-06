#include "tunnel_channel_handler.h"
#include "proxy_debug_log.h"
#include "single_instance.h"
#include "windows_apps_list.h"
#include "windows_autostart.h"
#include "windows_core_lifecycle.h"
#include "windows_hotkeys.h"
#include "windows_outbound_interface.h"
#include "windows_process_memory.h"
#include "windows_screen_capture.h"
#include "windows_traffic_stats.h"
#include "windows_tray.h"
#include "windows_tun_adapters.h"

#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>

#include <shellapi.h>
#include <windows.h>
#include <dwmapi.h>
#include <wininet.h>
#include <winhttp.h>

#include <atomic>
#include <cstdio>
#include <functional>
#include <memory>
#include <mutex>
#include <queue>
#include <string>
#include <thread>
#include <unordered_map>
#include <vector>

#ifndef INTERNET_OPTION_PROXY_SETTINGS_CHANGED
#define INTERNET_OPTION_PROXY_SETTINGS_CHANGED 95
#endif

#ifndef INTERNET_OPTION_PER_CONNECTION_OPTION
#define INTERNET_OPTION_PER_CONNECTION_OPTION 75
#endif

#ifndef WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY
#define WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY 4
#endif

namespace {

constexpr char kChannel[] = "keqdroid_vpn_channel";

static const wchar_t kProxyBypass[] =
    L"localhost;127.*;10.*;172.16.*;172.17.*;172.18.*;172.19.*;172.20.*;"
    L"172.21.*;172.22.*;172.23.*;172.24.*;172.25.*;172.26.*;172.27.*;"
    L"172.28.*;172.29.*;172.30.*;172.31.*;192.168.*;169.254.*;[::1];<local>";
// per-connection API WinINet отвергает <local> с 0x57
static const wchar_t kPerConnBypass[] =
    L"localhost;127.*;10.*;172.16.*;172.17.*;172.18.*;172.19.*;172.20.*;"
    L"172.21.*;172.22.*;172.23.*;172.24.*;172.25.*;172.26.*;172.27.*;"
    L"172.28.*;172.29.*;172.30.*;172.31.*;192.168.*;169.254.*;[::1]";
static const wchar_t kLegacyProxyBypass[] = L"127.0.0.1;<local>;::1;localhost";
static const wchar_t kLegacyPerConnBypass[] = L"localhost;127.0.0.1;::1";

// без atexit-деструктора: отсоединённые потоки прокси могут завершаться уже после возврата из wWinMain
std::mutex& ProxyMutex() {
  static std::mutex* mutex = new std::mutex();
  return *mutex;
}
std::atomic<bool> g_shutting_down{false};

static const wchar_t kInternetSettingsKey[] =
    L"Software\\Microsoft\\Windows\\CurrentVersion\\Internet Settings";
static const wchar_t kConnectionsKey[] =
    L"Software\\Microsoft\\Windows\\CurrentVersion\\Internet Settings\\Connections";

std::string WideToUtf8(const std::wstring& wide) {
  if (wide.empty()) {
    return std::string();
  }
  const int size = ::WideCharToMultiByte(CP_UTF8, 0, wide.c_str(),
                                         static_cast<int>(wide.size()), nullptr, 0,
                                         nullptr, nullptr);
  if (size <= 0) {
    return std::string();
  }
  std::string utf8(static_cast<size_t>(size), '\0');
  ::WideCharToMultiByte(CP_UTF8, 0, wide.c_str(), static_cast<int>(wide.size()),
                        utf8.data(), size, nullptr, nullptr);
  return utf8;
}

std::wstring Utf8ToWide(const std::string& utf8) {
  if (utf8.empty()) {
    return std::wstring();
  }
  const int size = ::MultiByteToWideChar(CP_UTF8, 0, utf8.c_str(),
                                         static_cast<int>(utf8.size()), nullptr, 0);
  if (size <= 0) {
    return std::wstring();
  }
  std::wstring wide(static_cast<size_t>(size), L'\0');
  ::MultiByteToWideChar(CP_UTF8, 0, utf8.c_str(), static_cast<int>(utf8.size()),
                        wide.data(), size);
  return wide;
}

void NotifyProxySettingsChanged() {
  InternetSetOptionW(nullptr, INTERNET_OPTION_SETTINGS_CHANGED, nullptr, 0);
  InternetSetOptionW(nullptr, INTERNET_OPTION_REFRESH, nullptr, 0);
  InternetSetOptionW(nullptr, INTERNET_OPTION_PROXY_SETTINGS_CHANGED, nullptr, 0);
  if (g_shutting_down.load()) return;

  // после этой рассылки Chromium и WinINet перечитывают настройки
  constexpr UINT kFlags = SMTO_ABORTIFHUNG | SMTO_NOTIMEOUTIFNOTHUNG;
  DWORD_PTR broadcast_result = 0;
  SendMessageTimeoutW(
      HWND_BROADCAST, WM_SETTINGCHANGE, 0,
      reinterpret_cast<LPARAM>(const_cast<wchar_t*>(L"InternetSettings")),
      kFlags, 1000, &broadcast_result);
  if (g_shutting_down.load()) return;
  SendMessageTimeoutW(
      HWND_BROADCAST, WM_SETTINGCHANGE, 0,
      reinterpret_cast<LPARAM>(const_cast<wchar_t*>(L"ProxyEnable")),
      kFlags, 1000, &broadcast_result);
}

DWORD GetLastProxyError() {
  return ::GetLastError();
}

bool ReadRegistryProxy(bool* enabled, std::wstring* server);
std::wstring ReadRegistryProxyOverride();

const char* LstatusName(LSTATUS status) {
  switch (status) {
    case ERROR_SUCCESS:
      return "ERROR_SUCCESS";
    case ERROR_ACCESS_DENIED:
      return "ERROR_ACCESS_DENIED";
    case ERROR_FILE_NOT_FOUND:
      return "ERROR_FILE_NOT_FOUND";
    default:
      return "LSTATUS";
  }
}

void LogConnectionSettingsSnapshot(const char* tag) {
  HKEY key = nullptr;
  if (RegOpenKeyExW(HKEY_CURRENT_USER,
                    L"Software\\Microsoft\\Windows\\CurrentVersion\\Internet "
                    L"Settings\\Connections",
                    0, KEY_QUERY_VALUE, &key) != ERROR_SUCCESS) {
    ProxyDebugLog("[%s] Connections key: open failed err=0x%08lX", tag,
                  static_cast<unsigned long>(GetLastProxyError()));
    return;
  }

  DWORD type = 0;
  DWORD size = 0;
  if (RegQueryValueExW(key, L"DefaultConnectionSettings", nullptr, &type, nullptr,
                       &size) != ERROR_SUCCESS ||
      type != REG_BINARY) {
    ProxyDebugLog("[%s] DefaultConnectionSettings: missing or not REG_BINARY", tag);
    RegCloseKey(key);
    return;
  }

  std::vector<BYTE> buffer(size);
  if (RegQueryValueExW(key, L"DefaultConnectionSettings", nullptr, &type, buffer.data(),
                       &size) != ERROR_SUCCESS) {
    ProxyDebugLog("[%s] DefaultConnectionSettings: read failed", tag);
    RegCloseKey(key);
    return;
  }

  const unsigned flags_byte = buffer.size() > 8 ? buffer[8] : 0;
  ProxyDebugLog("[%s] DefaultConnectionSettings size=%lu flags_byte=0x%02X", tag,
                static_cast<unsigned long>(buffer.size()), flags_byte);

  if (buffer.size() > 12) {
    const DWORD proxy_len = buffer[12] | (buffer[13] << 8) | (buffer[14] << 16) |
                            (buffer[15] << 24);
    if (proxy_len > 0 && 16 + proxy_len <= buffer.size()) {
      std::string embedded(reinterpret_cast<const char*>(&buffer[16]), proxy_len);
      ProxyDebugLog("[%s] embedded proxy_server=\"%s\"", tag, embedded.c_str());
    }
  }

  RegCloseKey(key);
}

void AppendLe32(std::vector<BYTE>& out, DWORD value) {
  out.push_back(static_cast<BYTE>(value & 0xFF));
  out.push_back(static_cast<BYTE>((value >> 8) & 0xFF));
  out.push_back(static_cast<BYTE>((value >> 16) & 0xFF));
  out.push_back(static_cast<BYTE>((value >> 24) & 0xFF));
}

std::string WideToAscii(const std::wstring& wide) {
  if (wide.empty()) {
    return std::string();
  }
  const int size =
      ::WideCharToMultiByte(CP_ACP, 0, wide.c_str(), -1, nullptr, 0, nullptr, nullptr);
  if (size <= 1) {
    return std::string();
  }
  std::string ascii(static_cast<size_t>(size - 1), '\0');
  ::WideCharToMultiByte(CP_ACP, 0, wide.c_str(), -1, ascii.data(), size, nullptr, nullptr);
  return ascii;
}

void AppendAsciiField(std::vector<BYTE>& buf, const std::string& ascii) {
  AppendLe32(buf, static_cast<DWORD>(ascii.size()));
  buf.insert(buf.end(), ascii.begin(), ascii.end());
}

DWORD ReadConnectionSettingsCounter(HKEY connections_key) {
  DWORD counter = 1;
  DWORD type = 0;
  DWORD size = 0;
  if (RegQueryValueExW(connections_key, L"DefaultConnectionSettings", nullptr, &type,
                       nullptr, &size) != ERROR_SUCCESS ||
      type != REG_BINARY || size < 8) {
    return counter;
  }

  std::vector<BYTE> existing(size);
  if (RegQueryValueExW(connections_key, L"DefaultConnectionSettings", nullptr, &type,
                       existing.data(), &size) != ERROR_SUCCESS) {
    return counter;
  }

  counter = static_cast<DWORD>(existing[4]) | (static_cast<DWORD>(existing[5]) << 8) |
            (static_cast<DWORD>(existing[6]) << 16) |
            (static_cast<DWORD>(existing[7]) << 24);
  return counter + 1;
}

bool WriteConnectionSettingsBlob(bool enabled,
                                 const std::wstring& proxy_server,
                                 const std::wstring& bypass_wide) {
  HKEY key = nullptr;
  if (RegOpenKeyExW(HKEY_CURRENT_USER, kConnectionsKey, 0, KEY_READ | KEY_SET_VALUE,
                    &key) != ERROR_SUCCESS) {
    ProxyDebugLog("WriteConnectionSettingsBlob open failed err=0x%08lX",
                  static_cast<unsigned long>(GetLastProxyError()));
    return false;
  }

  const DWORD counter = ReadConnectionSettingsCounter(key);
  std::vector<BYTE> buf;
  AppendLe32(buf, 0x46);
  AppendLe32(buf, counter);

  if (!enabled) {
    AppendLe32(buf, PROXY_TYPE_DIRECT);
    AppendLe32(buf, 0);
    AppendLe32(buf, 0);
    AppendLe32(buf, 0);
    AppendLe32(buf, 0);
    buf.insert(buf.end(), 31, 0);
  } else {
    const std::string proxy_ascii = WideToAscii(proxy_server);
    const std::string bypass_ascii = WideToAscii(bypass_wide);
    AppendLe32(buf, PROXY_TYPE_DIRECT | PROXY_TYPE_PROXY);
    AppendAsciiField(buf, proxy_ascii);
    AppendAsciiField(buf, bypass_ascii);
    AppendLe32(buf, 0);
    AppendLe32(buf, 0);
    buf.insert(buf.end(), 31, 0);
  }

  const LSTATUS default_status = RegSetValueExW(
      key, L"DefaultConnectionSettings", 0, REG_BINARY, buf.data(),
      static_cast<DWORD>(buf.size()));
  const LSTATUS legacy_status = RegSetValueExW(
      key, L"SavedLegacySettings", 0, REG_BINARY, buf.data(),
      static_cast<DWORD>(buf.size()));
  RegCloseKey(key);

  ProxyDebugLog(
      "WriteConnectionSettingsBlob enabled=%d size=%zu counter=%lu default=%s legacy=%s "
      "proxy_ascii=\"%s\"",
      enabled ? 1 : 0, buf.size(), static_cast<unsigned long>(counter),
      LstatusName(default_status), LstatusName(legacy_status),
      enabled ? WideToAscii(proxy_server).c_str() : "");

  return default_status == ERROR_SUCCESS && legacy_status == ERROR_SUCCESS;
}

void LogProxyPolicySnapshot() {
  DWORD per_user = 1;
  DWORD size = sizeof(per_user);
  HKEY lm = nullptr;
  if (RegOpenKeyExW(HKEY_LOCAL_MACHINE, kInternetSettingsKey, 0, KEY_QUERY_VALUE,
                    &lm) == ERROR_SUCCESS) {
  if (RegQueryValueExW(lm, L"ProxySettingsPerUser", nullptr, nullptr,
                       reinterpret_cast<BYTE*>(&per_user), &size) != ERROR_SUCCESS) {
      per_user = 1;
    }
    RegCloseKey(lm);
  }
  ProxyDebugLog("ProxySettingsPerUser(HKLM)=%lu (0=machine proxy, 1=per-user)",
                static_cast<unsigned long>(per_user));
}

void LogRegistryProxySnapshot(const char* tag) {
  bool enabled = false;
  std::wstring server;
  ReadRegistryProxy(&enabled, &server);

  DWORD auto_detect = 0;
  DWORD auto_detect_size = sizeof(auto_detect);
  HKEY key = nullptr;
  wchar_t pac[512] = {};
  DWORD pac_size = sizeof(pac) - sizeof(wchar_t);
  DWORD pac_type = 0;

  if (RegOpenKeyExW(HKEY_CURRENT_USER, kInternetSettingsKey, 0, KEY_QUERY_VALUE, &key) ==
      ERROR_SUCCESS) {
    RegQueryValueExW(key, L"AutoDetect", nullptr, nullptr,
                     reinterpret_cast<BYTE*>(&auto_detect), &auto_detect_size);
    if (RegQueryValueExW(key, L"AutoConfigURL", nullptr, &pac_type,
                         reinterpret_cast<BYTE*>(pac), &pac_size) != ERROR_SUCCESS ||
        (pac_type != REG_SZ && pac_type != REG_EXPAND_SZ)) {
      pac[0] = L'\0';
    }
    RegCloseKey(key);
  }

  ProxyDebugLog(
      "[%s] HKCU ProxyEnable=%d ProxyServer=\"%s\" ProxyOverride=\"%s\" AutoDetect=%lu "
      "AutoConfigURL=\"%s\"",
      tag, enabled ? 1 : 0, WideToUtf8(server).c_str(),
      WideToUtf8(ReadRegistryProxyOverride()).c_str(),
      static_cast<unsigned long>(auto_detect), WideToUtf8(pac).c_str());
}

// Параметры Windows и WinINet читают двоичный DefaultConnectionSettings, а не один ProxyServer
bool SetPerConnectionProxy(bool enabled,
                           const std::wstring& proxy_server,
                           const std::wstring& bypass,
                           DWORD* out_error) {
  if (out_error != nullptr) {
    *out_error = 0;
  }

  ProxyDebugLog(
      "SetPerConnectionProxy enabled=%d server=\"%s\" bypass=\"%s\"",
      enabled ? 1 : 0, WideToUtf8(proxy_server).c_str(), WideToUtf8(bypass).c_str());

  INTERNET_PER_CONN_OPTIONW options[5] = {};
  DWORD option_count = 0;

  const DWORD proxy_flags =
      enabled ? (PROXY_TYPE_DIRECT | PROXY_TYPE_PROXY) : PROXY_TYPE_DIRECT;

  options[option_count].dwOption = INTERNET_PER_CONN_FLAGS;
  options[option_count].Value.dwValue = proxy_flags;
  option_count++;

  if (enabled) {
    if (proxy_server.empty()) {
      if (out_error != nullptr) {
        *out_error = ERROR_INVALID_PARAMETER;
      }
      return false;
    }

    options[option_count].dwOption = INTERNET_PER_CONN_PROXY_SERVER;
    options[option_count].Value.pszValue =
        const_cast<wchar_t*>(proxy_server.c_str());
    option_count++;

    options[option_count].dwOption = INTERNET_PER_CONN_PROXY_BYPASS;
    options[option_count].Value.pszValue = const_cast<wchar_t*>(bypass.c_str());
    option_count++;
  }

  INTERNET_PER_CONN_OPTION_LISTW list = {};
  list.dwSize = sizeof(INTERNET_PER_CONN_OPTION_LISTW);
  list.pszConnection = nullptr;
  list.dwOptionCount = option_count;
  list.dwOptionError = 0;
  list.pOptions = options;

  // до инициализации модуля WinINet может отвергать per-connection
  HINTERNET session = InternetOpenW(L"KeqdroidProxy", INTERNET_OPEN_TYPE_PRECONFIG,
                                    nullptr, nullptr, 0);
  if (session == nullptr) {
    if (out_error != nullptr) {
      *out_error = GetLastProxyError();
    }
    ProxyDebugLog("SetPerConnectionProxy InternetOpenW failed err=0x%08lX",
                  static_cast<unsigned long>(GetLastProxyError()));
    return false;
  }

  BOOL ok = InternetSetOptionW(nullptr, INTERNET_OPTION_PER_CONNECTION_OPTION, &list,
                               sizeof(list));
  DWORD err_global = ok ? 0 : GetLastProxyError();
  if (!ok) {
    ok = InternetSetOptionW(session, INTERNET_OPTION_PER_CONNECTION_OPTION, &list,
                            sizeof(list));
  }
  const DWORD err_session = ok ? 0 : GetLastProxyError();

  InternetCloseHandle(session);

  if (!ok && out_error != nullptr) {
    *out_error = err_session != 0 ? err_session : err_global;
  }

  ProxyDebugLog(
      "SetPerConnectionProxy result=%d global_err=0x%08lX session_err=0x%08lX "
      "option_count=%lu flags=0x%lX",
      ok ? 1 : 0, static_cast<unsigned long>(err_global),
      static_cast<unsigned long>(err_session),
      static_cast<unsigned long>(option_count),
      static_cast<unsigned long>(options[0].Value.dwValue));

  return ok != FALSE;
}

// просто host:port, другой формат Параметры не понимают
bool SetRegistryBrowserProxy(const std::wstring& proxy_server) {
  ProxyDebugLog("SetRegistryBrowserProxy server=\"%s\"",
                WideToUtf8(proxy_server).c_str());

  HKEY key = nullptr;
  if (RegOpenKeyExW(HKEY_CURRENT_USER, kInternetSettingsKey, 0, KEY_SET_VALUE, &key) !=
      ERROR_SUCCESS) {
    ProxyDebugLog("SetRegistryBrowserProxy RegOpenKeyEx failed err=0x%08lX",
                  static_cast<unsigned long>(GetLastProxyError()));
    return false;
  }

  const DWORD enable = 1;
  const DWORD auto_detect = 0;
  const LSTATUS enable_status =
      RegSetValueExW(key, L"ProxyEnable", 0, REG_DWORD,
                      reinterpret_cast<const BYTE*>(&enable), sizeof(enable));
  RegSetValueExW(key, L"AutoDetect", 0, REG_DWORD,
                 reinterpret_cast<const BYTE*>(&auto_detect), sizeof(auto_detect));

  const wchar_t empty = L'\0';
  RegSetValueExW(key, L"AutoConfigURL", 0, REG_SZ,
                 reinterpret_cast<const BYTE*>(&empty), sizeof(wchar_t));

  const LSTATUS server_status = RegSetValueExW(
      key, L"ProxyServer", 0, REG_SZ,
      reinterpret_cast<const BYTE*>(proxy_server.c_str()),
      static_cast<DWORD>((proxy_server.size() + 1) * sizeof(wchar_t)));

  const LSTATUS override_status =
      RegSetValueExW(key, L"ProxyOverride", 0, REG_SZ,
                     reinterpret_cast<const BYTE*>(kProxyBypass),
                     static_cast<DWORD>((wcslen(kProxyBypass) + 1) * sizeof(wchar_t)));

  RegCloseKey(key);
  const bool ok = enable_status == ERROR_SUCCESS && server_status == ERROR_SUCCESS &&
                  override_status == ERROR_SUCCESS;
  ProxyDebugLog(
      "SetRegistryBrowserProxy result=%d enable=%s server=%s override=%s",
      ok ? 1 : 0, LstatusName(enable_status), LstatusName(server_status),
      LstatusName(override_status));
  return ok;
}

bool SetRegistryInternetProxy(bool enabled,
                              const std::wstring& registry_proxy_server) {
  ProxyDebugLog("SetRegistryInternetProxy enabled=%d server=\"%s\"",
                enabled ? 1 : 0, WideToUtf8(registry_proxy_server).c_str());

  HKEY key = nullptr;
  if (RegOpenKeyExW(HKEY_CURRENT_USER, kInternetSettingsKey, 0, KEY_SET_VALUE, &key) !=
      ERROR_SUCCESS) {
    ProxyDebugLog("SetRegistryInternetProxy RegOpenKeyEx failed err=0x%08lX",
                  static_cast<unsigned long>(GetLastProxyError()));
    return false;
  }

  const DWORD enable = enabled ? 1 : 0;
  const LSTATUS enable_status =
      RegSetValueExW(key, L"ProxyEnable", 0, REG_DWORD,
                     reinterpret_cast<const BYTE*>(&enable), sizeof(enable));

  const DWORD migrate = 1;
  RegSetValueExW(key, L"MigrateProxy", 0, REG_DWORD,
                 reinterpret_cast<const BYTE*>(&migrate), sizeof(migrate));

  LSTATUS server_status = ERROR_SUCCESS;
  LSTATUS override_status = ERROR_SUCCESS;
  LSTATUS pac_clear_status = ERROR_SUCCESS;

  const wchar_t empty = L'\0';
  pac_clear_status =
      RegSetValueExW(key, L"AutoConfigURL", 0, REG_SZ,
                     reinterpret_cast<const BYTE*>(&empty), sizeof(wchar_t));

  if (enabled) {
    server_status =
        RegSetValueExW(key, L"ProxyServer", 0, REG_SZ,
                       reinterpret_cast<const BYTE*>(registry_proxy_server.c_str()),
                       static_cast<DWORD>((registry_proxy_server.size() + 1) *
                                          sizeof(wchar_t)));
    override_status =
        RegSetValueExW(key, L"ProxyOverride", 0, REG_SZ,
                      reinterpret_cast<const BYTE*>(kProxyBypass),
                      static_cast<DWORD>((wcslen(kProxyBypass) + 1) * sizeof(wchar_t)));
  } else {
    server_status =
        RegSetValueExW(key, L"ProxyServer", 0, REG_SZ,
                       reinterpret_cast<const BYTE*>(&empty), sizeof(wchar_t));
    override_status =
        RegSetValueExW(key, L"ProxyOverride", 0, REG_SZ,
                       reinterpret_cast<const BYTE*>(&empty), sizeof(wchar_t));
  }

  RegCloseKey(key);

  const bool ok = enable_status == ERROR_SUCCESS && server_status == ERROR_SUCCESS &&
                  override_status == ERROR_SUCCESS && pac_clear_status == ERROR_SUCCESS;
  ProxyDebugLog(
      "SetRegistryInternetProxy result=%d enable=%s server=%s override=%s pac=%s",
      ok ? 1 : 0, LstatusName(enable_status), LstatusName(server_status),
      LstatusName(override_status), LstatusName(pac_clear_status));
  return ok;
}

bool SetWinHttpProxy(bool enabled, const std::wstring& winhttp_proxy) {
  WINHTTP_PROXY_INFO proxy_info = {};
  if (enabled && !winhttp_proxy.empty()) {
    proxy_info.dwAccessType = WINHTTP_ACCESS_TYPE_NAMED_PROXY;
    proxy_info.lpszProxy = const_cast<wchar_t*>(winhttp_proxy.c_str());
    proxy_info.lpszProxyBypass = const_cast<wchar_t*>(kProxyBypass);
  } else {
    proxy_info.dwAccessType = WINHTTP_ACCESS_TYPE_NO_PROXY;
    proxy_info.lpszProxy = nullptr;
    proxy_info.lpszProxyBypass = nullptr;
  }
  const BOOL ok = WinHttpSetDefaultProxyConfiguration(&proxy_info);
  ProxyDebugLog("SetWinHttpProxy enabled=%d proxy=\"%s\" result=%d err=0x%08lX",
                enabled ? 1 : 0, WideToUtf8(winhttp_proxy).c_str(), ok ? 1 : 0,
                static_cast<unsigned long>(ok ? 0 : GetLastProxyError()));
  return ok != FALSE;
}

void ImportWinHttpFromIe() {
  wchar_t sys_dir[MAX_PATH] = {};
  const UINT sys_len = ::GetSystemDirectoryW(sys_dir, MAX_PATH);
  if (sys_len == 0 || sys_len >= MAX_PATH) {
    ProxyDebugLog("ImportWinHttpFromIe GetSystemDirectoryW failed");
    return;
  }
  const std::wstring netsh_path = std::wstring(sys_dir) + L"\\netsh.exe";

  STARTUPINFOW si = {};
  si.cb = sizeof(si);
  si.dwFlags = STARTF_USESHOWWINDOW;
  si.wShowWindow = SW_HIDE;

  PROCESS_INFORMATION pi = {};
  wchar_t cmdline[] = L"netsh.exe winhttp import proxy source=ie";

  if (CreateProcessW(netsh_path.c_str(), cmdline, nullptr, nullptr, FALSE,
                     CREATE_NO_WINDOW, nullptr, nullptr, &si, &pi)) {
    WaitForSingleObject(pi.hProcess, 10000);
    DWORD exit_code = 1;
    GetExitCodeProcess(pi.hProcess, &exit_code);
    CloseHandle(pi.hProcess);
    CloseHandle(pi.hThread);
    ProxyDebugLog("ImportWinHttpFromIe exit_code=%lu",
                  static_cast<unsigned long>(exit_code));
  } else {
    ProxyDebugLog("ImportWinHttpFromIe CreateProcess failed err=0x%08lX",
                  static_cast<unsigned long>(GetLastProxyError()));
  }
}

struct ProxyApplyResult {
  bool success = false;
  bool per_connection = false;
  bool connection_blob = false;
  bool registry = false;
  DWORD wininet_error = 0;
  int wininet_probe_http_status = 0;
  int winhttp_probe_http_status = 0;
};

int ProbeHttpViaWinInetPreconfig() {
  HINTERNET internet = InternetOpenW(L"KeqdisProxyProbe", INTERNET_OPEN_TYPE_PRECONFIG,
                                     nullptr, nullptr, 0);
  if (internet == nullptr) {
    ProxyDebugLog("ProbeWinInet: InternetOpen failed err=0x%08lX",
                  static_cast<unsigned long>(GetLastProxyError()));
    return -static_cast<int>(GetLastProxyError());
  }
  DWORD timeout_ms = 4000;
  DWORD retries = 1;
  InternetSetOptionW(internet, INTERNET_OPTION_CONNECT_TIMEOUT, &timeout_ms,
                     sizeof(timeout_ms));
  InternetSetOptionW(internet, INTERNET_OPTION_CONNECT_RETRIES, &retries,
                     sizeof(retries));
  InternetSetOptionW(internet, INTERNET_OPTION_SEND_TIMEOUT, &timeout_ms,
                     sizeof(timeout_ms));
  InternetSetOptionW(internet, INTERNET_OPTION_RECEIVE_TIMEOUT, &timeout_ms,
                     sizeof(timeout_ms));

  HINTERNET url = InternetOpenUrlW(
      internet, L"http://connectivitycheck.gstatic.com/generate_204", nullptr, 0,
      INTERNET_FLAG_RELOAD | INTERNET_FLAG_NO_CACHE_WRITE | INTERNET_FLAG_NO_UI, 0);
  if (url == nullptr) {
    const DWORD err = GetLastProxyError();
    ProxyDebugLog("ProbeWinInet: InternetOpenUrl failed err=0x%08lX",
                  static_cast<unsigned long>(err));
    InternetCloseHandle(internet);
    return -static_cast<int>(err);
  }

  DWORD status = 0;
  DWORD status_size = sizeof(status);
  if (!HttpQueryInfoW(url, HTTP_QUERY_STATUS_CODE | HTTP_QUERY_FLAG_NUMBER, &status,
                      &status_size, nullptr)) {
    status = 0;
  }

  InternetCloseHandle(url);
  InternetCloseHandle(internet);
  ProxyDebugLog("ProbeWinInet: HTTP status=%lu", static_cast<unsigned long>(status));
  return static_cast<int>(status);
}

int ProbeHttpViaWinHttpSystemProxy() {
  HINTERNET session = WinHttpOpen(L"KeqdisProxyProbe/1.0",
                                  WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY,
                                  WINHTTP_NO_PROXY_NAME, WINHTTP_NO_PROXY_BYPASS, 0);
  if (session == nullptr) {
    session = WinHttpOpen(L"KeqdisProxyProbe/1.0", WINHTTP_ACCESS_TYPE_DEFAULT_PROXY,
                          WINHTTP_NO_PROXY_NAME, WINHTTP_NO_PROXY_BYPASS, 0);
  }
  if (session == nullptr) {
    ProxyDebugLog("ProbeWinHttp: WinHttpOpen failed err=0x%08lX",
                  static_cast<unsigned long>(GetLastProxyError()));
    return -static_cast<int>(GetLastProxyError());
  }
  WinHttpSetTimeouts(session, 4000, 4000, 4000, 4000);

  HINTERNET connect = WinHttpConnect(session, L"connectivitycheck.gstatic.com",
                                     INTERNET_DEFAULT_HTTP_PORT, 0);
  if (connect == nullptr) {
    const DWORD err = GetLastProxyError();
    ProxyDebugLog("ProbeWinHttp: WinHttpConnect failed err=0x%08lX",
                  static_cast<unsigned long>(err));
    WinHttpCloseHandle(session);
    return -static_cast<int>(err);
  }

  HINTERNET request =
      WinHttpOpenRequest(connect, L"GET", L"/generate_204", nullptr, WINHTTP_NO_REFERER,
                         WINHTTP_DEFAULT_ACCEPT_TYPES, 0);
  if (request == nullptr) {
    const DWORD err = GetLastProxyError();
    WinHttpCloseHandle(connect);
    WinHttpCloseHandle(session);
    return -static_cast<int>(err);
  }

  BOOL sent = WinHttpSendRequest(request, WINHTTP_NO_ADDITIONAL_HEADERS, 0,
                                 WINHTTP_NO_REQUEST_DATA, 0, 0, 0);
  if (!sent || !WinHttpReceiveResponse(request, nullptr)) {
    const DWORD err = GetLastProxyError();
    ProxyDebugLog("ProbeWinHttp: request failed err=0x%08lX",
                  static_cast<unsigned long>(err));
    WinHttpCloseHandle(request);
    WinHttpCloseHandle(connect);
    WinHttpCloseHandle(session);
    return -static_cast<int>(err);
  }

  DWORD status = 0;
  DWORD status_size = sizeof(status);
  WinHttpQueryHeaders(request, WINHTTP_QUERY_STATUS_CODE | WINHTTP_QUERY_FLAG_NUMBER,
                      WINHTTP_HEADER_NAME_BY_INDEX, &status, &status_size,
                      WINHTTP_NO_HEADER_INDEX);

  WinHttpCloseHandle(request);
  WinHttpCloseHandle(connect);
  WinHttpCloseHandle(session);
  ProxyDebugLog("ProbeWinHttp: HTTP status=%lu", static_cast<unsigned long>(status));
  return static_cast<int>(status);
}

ProxyApplyResult ApplySystemProxy(bool enabled,
                                  const std::wstring& settings_ui_proxy,
                                  const std::wstring& browser_proxy,
                                  const std::wstring& winhttp_proxy,
                                  bool run_probes = false) {
  std::lock_guard<std::mutex> lock(ProxyMutex());
  ProxyApplyResult result;
  if (enabled && g_shutting_down.load()) {
    return result;
  }
  DWORD wininet_error = 0;

  ProxyDebugLog(
      "======== ApplySystemProxy BEGIN enabled=%d ui=\"%s\" browser=\"%s\" "
      "winhttp=\"%s\" log_file=%s ========",
      enabled ? 1 : 0, WideToUtf8(settings_ui_proxy).c_str(),
      WideToUtf8(browser_proxy).c_str(), WideToUtf8(winhttp_proxy).c_str(),
      ProxyDebugGetLogFilePathUtf8().c_str());
  LogProxyPolicySnapshot();
  LogRegistryProxySnapshot("before");
  LogConnectionSettingsSnapshot("before");

  if (enabled) {
    result.registry = SetRegistryBrowserProxy(settings_ui_proxy);
    if (!result.registry) {
      result.registry = SetRegistryInternetProxy(true, settings_ui_proxy);
    }
  } else {
    result.registry = SetRegistryInternetProxy(false, L"");
  }

  result.connection_blob =
      WriteConnectionSettingsBlob(enabled, settings_ui_proxy, kProxyBypass);

  result.per_connection = SetPerConnectionProxy(
      enabled, settings_ui_proxy, kPerConnBypass, &wininet_error);
  if (enabled && !result.per_connection) {
    ProxyDebugLog("ApplySystemProxy per_conn retry with registry bypass list");
    result.per_connection =
        SetPerConnectionProxy(enabled, settings_ui_proxy, kProxyBypass, &wininet_error);
  }
  result.wininet_error = wininet_error;

  SetWinHttpProxy(enabled, settings_ui_proxy);

  if (enabled) {
    ImportWinHttpFromIe();
  }

  NotifyProxySettingsChanged();

  LogRegistryProxySnapshot("after");
  LogConnectionSettingsSnapshot("after");

  if (enabled && run_probes) {
    result.wininet_probe_http_status = ProbeHttpViaWinInetPreconfig();
    result.winhttp_probe_http_status = ProbeHttpViaWinHttpSystemProxy();
    result.success = result.registry && result.connection_blob;
  } else if (enabled) {
    result.success = result.registry && result.connection_blob;
  } else {
    result.success = result.registry || result.connection_blob || result.per_connection;
  }

  ProxyDebugLog(
      "======== ApplySystemProxy END success=%d registry=%d blob=%d per_conn=%d "
      "wininet_err=0x%08lX wininet_probe=%d winhttp_probe=%d ========",
      result.success ? 1 : 0, result.registry ? 1 : 0, result.connection_blob ? 1 : 0,
      result.per_connection ? 1 : 0, static_cast<unsigned long>(result.wininet_error),
      result.wininet_probe_http_status, result.winhttp_probe_http_status);

  return result;
}

bool ReadRegistryProxy(bool* enabled, std::wstring* server) {
  HKEY key = nullptr;
  if (RegOpenKeyExW(HKEY_CURRENT_USER, kInternetSettingsKey, 0, KEY_QUERY_VALUE,
                    &key) != ERROR_SUCCESS) {
    return false;
  }

  DWORD enable = 0;
  DWORD enable_size = sizeof(enable);
  if (RegQueryValueExW(key, L"ProxyEnable", nullptr, nullptr,
                       reinterpret_cast<BYTE*>(&enable), &enable_size) == ERROR_SUCCESS) {
    *enabled = enable != 0;
  }

  wchar_t buffer[512] = {};
  DWORD buffer_size = sizeof(buffer) - sizeof(wchar_t);
  DWORD buffer_type = 0;
  if (RegQueryValueExW(key, L"ProxyServer", nullptr, &buffer_type,
                       reinterpret_cast<BYTE*>(buffer), &buffer_size) == ERROR_SUCCESS &&
      (buffer_type == REG_SZ || buffer_type == REG_EXPAND_SZ)) {
    *server = buffer;
  }

  RegCloseKey(key);
  return true;
}

std::wstring ReadRegistryProxyOverride() {
  HKEY key = nullptr;
  if (RegOpenKeyExW(HKEY_CURRENT_USER, kInternetSettingsKey, 0, KEY_QUERY_VALUE,
                    &key) != ERROR_SUCCESS) {
    return std::wstring();
  }
  wchar_t buffer[1024] = {};
  DWORD buffer_size = sizeof(buffer) - sizeof(wchar_t);
  DWORD buffer_type = 0;
  if (RegQueryValueExW(key, L"ProxyOverride", nullptr, &buffer_type,
                       reinterpret_cast<BYTE*>(buffer), &buffer_size) != ERROR_SUCCESS ||
      (buffer_type != REG_SZ && buffer_type != REG_EXPAND_SZ)) {
    buffer[0] = L'\0';
  }
  RegCloseKey(key);
  return buffer;
}

// свой прокси узнаём по списку исключений, как linux_system_proxy.dart: на 127.0.0.1 держат прокси и Clash Verge, и v2rayN
bool OurSystemProxyActive(std::wstring* server) {
  bool enabled = false;
  if (!ReadRegistryProxy(&enabled, server) || !enabled) {
    return false;
  }
  const std::wstring bypass = ReadRegistryProxyOverride();
  return server->rfind(L"127.0.0.1:", 0) == 0 &&
         (bypass == kProxyBypass || bypass == kPerConnBypass ||
          bypass == kLegacyProxyBypass || bypass == kLegacyPerConnBypass);
}

// после грязного выхода реестр мог оставить систему на мёртвом порту; до main Dart, с автоподключением не гоняется
void CleanupStaleSystemProxy() {
  std::wstring server;
  if (!OurSystemProxyActive(&server)) {
    return;
  }
  ProxyDebugLog("Startup: clearing stale loopback system proxy \"%s\"",
                WideToUtf8(server).c_str());
  ApplySystemProxy(false, L"", L"", L"");
}

// TokenIsElevated говорит да и у токена runas /trustlevel, и при выключенном UAC, хотя группа администраторов
// там только запрещающая и адаптер не создать; спрашиваем саму группу
bool IsProcessElevated() {
  SID_IDENTIFIER_AUTHORITY nt = SECURITY_NT_AUTHORITY;
  PSID admins = nullptr;
  if (!AllocateAndInitializeSid(&nt, 2, SECURITY_BUILTIN_DOMAIN_RID,
                                DOMAIN_ALIAS_RID_ADMINS, 0, 0, 0, 0, 0, 0,
                                &admins)) {
    return false;
  }
  BOOL member = FALSE;
  const BOOL ok = CheckTokenMembership(nullptr, admins, &member);
  FreeSid(admins);
  return ok && member;
}

bool RestartAsAdministrator() {
  wchar_t exe_path[MAX_PATH] = {};
  if (::GetModuleFileNameW(nullptr, exe_path, MAX_PATH) == 0) {
    return false;
  }

  std::wstring exe_dir = exe_path;
  const auto slash = exe_dir.find_last_of(L"\\/");
  if (slash != std::wstring::npos) {
    exe_dir.resize(slash);
  }

  std::wstring params;
  bool has_admin_restart = false;
  int argc = 0;
  wchar_t** argv = ::CommandLineToArgvW(::GetCommandLineW(), &argc);
  if (argv != nullptr) {
    for (int i = 1; i < argc; ++i) {
      if (_wcsicmp(argv[i], L"--admin-restart") == 0) {
        has_admin_restart = true;
        continue;
      }
      // ссылку уже импортировали: в процессе с правами она импортировалась бы второй раз, с ошибкой дубликат подписки
      if (std::wstring(argv[i]).find(L"://") != std::wstring::npos) {
        continue;
      }
      if (!params.empty()) {
        params += L' ';
      }
      params += L'"';
      params += argv[i];
      params += L'"';
    }
    ::LocalFree(argv);
  }
  if (!has_admin_restart) {
    if (!params.empty()) {
      params += L' ';
    }
    params += L"--admin-restart";
  }

  RunnerReleaseSingleInstanceMutex();

  SHELLEXECUTEINFOW exec_info = {};
  exec_info.cbSize = sizeof(exec_info);
  exec_info.fMask = SEE_MASK_NOASYNC;
  exec_info.lpVerb = L"runas";
  exec_info.lpFile = exe_path;
  exec_info.lpParameters = params.empty() ? L"--admin-restart" : params.c_str();
  exec_info.lpDirectory = exe_dir.c_str();
  exec_info.nShow = SW_SHOWDEFAULT;

  if (!::ShellExecuteExW(&exec_info)) {
    return false;
  }
  return exec_info.hInstApp > reinterpret_cast<HINSTANCE>(32);
}

// тяжёлое (реестр, рассылки WinINet, netsh winhttp import) стоит секундами, а поток платформы на Windows ещё и UI.
// работаем в своём потоке, ответ возвращаем через окно-сообщения в главном цикле
constexpr UINT kRunOnPlatformThreadMsg = WM_APP + 0x71;

using PendingMethodResult =
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>;

// состояние в куче и ответы в таблице: фоновые std::thread держат только числовой id и не разрушают ReplyManager в atexit
struct PlatformDispatchState {
  std::mutex mutex;
  std::queue<std::function<void()>> task_queue;
  HWND marshal_window = nullptr;
  uint64_t next_result_id = 1;
  std::unordered_map<uint64_t, PendingMethodResult> pending_results;
};

PlatformDispatchState& DispatchState() {
  static PlatformDispatchState* state = new PlatformDispatchState();
  return *state;
}

uint64_t ParkMethodResult(PendingMethodResult result) {
  if (!result) return 0;
  auto& state = DispatchState();
  std::lock_guard<std::mutex> lock(state.mutex);
  if (g_shutting_down.load()) return 0;
  const uint64_t id = state.next_result_id++;
  state.pending_results.emplace(id, std::move(result));
  return id;
}

PendingMethodResult TakeMethodResult(uint64_t id) {
  if (id == 0) return nullptr;
  auto& state = DispatchState();
  std::lock_guard<std::mutex> lock(state.mutex);
  const auto it = state.pending_results.find(id);
  if (it == state.pending_results.end()) return nullptr;
  PendingMethodResult out = std::move(it->second);
  state.pending_results.erase(it);
  return out;
}

void DrainPlatformThreadTasks() {
  if (g_shutting_down.load()) return;
  auto& state = DispatchState();
  for (;;) {
    std::function<void()> task;
    {
      std::lock_guard<std::mutex> lock(state.mutex);
      if (state.task_queue.empty() || g_shutting_down.load()) break;
      task = std::move(state.task_queue.front());
      state.task_queue.pop();
    }
    if (task && !g_shutting_down.load()) task();
  }
}

LRESULT CALLBACK MarshalWndProc(HWND hwnd, UINT msg, WPARAM wparam,
                                LPARAM lparam) {
  if (msg == kRunOnPlatformThreadMsg) {
    DrainPlatformThreadTasks();
    return 0;
  }
  return DefWindowProcW(hwnd, msg, wparam, lparam);
}

// один раз, на потоке платформы
void EnsureMarshalWindow() {
  auto& state = DispatchState();
  {
    std::lock_guard<std::mutex> lock(state.mutex);
    if (state.marshal_window != nullptr) return;
  }
  WNDCLASSW wc = {};
  wc.lpfnWndProc = MarshalWndProc;
  wc.hInstance = GetModuleHandleW(nullptr);
  wc.lpszClassName = L"KeqdroidProxyMarshalWindow";
  RegisterClassW(&wc);
  HWND created =
      CreateWindowExW(0, wc.lpszClassName, L"", 0, 0, 0, 0, 0, HWND_MESSAGE,
                      nullptr, wc.hInstance, nullptr);
  std::lock_guard<std::mutex> lock(state.mutex);
  state.marshal_window = created;
}

void PostToPlatformThread(std::function<void()> task) {
  if (g_shutting_down.load()) return;
  HWND marshal_hwnd = nullptr;
  {
    auto& state = DispatchState();
    std::lock_guard<std::mutex> lock(state.mutex);
    if (g_shutting_down.load()) return;
    state.task_queue.push(std::move(task));
    marshal_hwnd = state.marshal_window;
  }
  if (marshal_hwnd != nullptr) {
    PostMessageW(marshal_hwnd, kRunOnPlatformThreadMsg, 0, 0);
  }
}

bool HasAutostartFlag() {
  int argc = 0;
  wchar_t** argv = ::CommandLineToArgvW(::GetCommandLineW(), &argc);
  if (argv == nullptr) {
    return false;
  }
  bool found = false;
  for (int i = 1; i < argc; ++i) {
    if (_wcsicmp(argv[i], L"--autostart") == 0) {
      found = true;
      break;
    }
  }
  ::LocalFree(argv);
  return found;
}

std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> g_vpn_channel;
bool g_pending_autostart_connect = false;

// только с потока платформы: холодный старт до движка, WM_COPYDATA и обработчик там же
std::string g_pending_deep_link;

void DispatchDeepLinkToDart() {
  if (g_vpn_channel == nullptr || g_pending_deep_link.empty()) {
    return;
  }
  // без данных намеренно: пока открыто меню трея, вкладки серверов нет, и пуш со ссылкой потерялся бы;
  // ссылка ждёт getPendingDeepLink
  g_vpn_channel->InvokeMethod("onDeepLink",
                              std::make_unique<flutter::EncodableValue>());
}

void DispatchAutostartConnectToDart() {
  if (g_vpn_channel == nullptr) {
    g_pending_autostart_connect = true;
    return;
  }
  g_vpn_channel->InvokeMethod(
      "onAutostartConnect",
      std::make_unique<flutter::EncodableValue>());
}

void DispatchHotkeyToDart(const std::string& action) {
  if (g_vpn_channel == nullptr) {
    return;
  }
  flutter::EncodableMap args;
  args[flutter::EncodableValue("action")] = flutter::EncodableValue(action);
  g_vpn_channel->InvokeMethod(
      "onHotkeyPressed",
      std::make_unique<flutter::EncodableValue>(args));
}

void DispatchWindowVisibilityToDart(bool visible) {
  if (g_vpn_channel == nullptr) {
    return;
  }
  flutter::EncodableMap args;
  args[flutter::EncodableValue("visible")] = flutter::EncodableValue(visible);
  g_vpn_channel->InvokeMethod(
      "onWindowVisibility",
      std::make_unique<flutter::EncodableValue>(args));
}

}  // namespace

void KeqdroidPostToPlatformThread(std::function<void()> task) {
  PostToPlatformThread(std::move(task));
}

bool KeqdroidProcessIsAdmin() {
  return IsProcessElevated();
}

void KeqdroidRequestAutostartConnect() {
  PostToPlatformThread([]() { DispatchAutostartConnectToDart(); });
}

void KeqdroidSetPendingDeepLink(const std::string& url) {
  g_pending_deep_link = url;
}

void KeqdroidRequestDeepLink(const std::string& url) {
  PostToPlatformThread([url]() {
    g_pending_deep_link = url;
    DispatchDeepLinkToDart();
  });
}

void KeqdroidNotifyHotkeyPressed(const std::string& action) {
  PostToPlatformThread([action]() { DispatchHotkeyToDart(action); });
}

void KeqdroidNotifyWindowVisibility(bool visible) {
  PostToPlatformThread([visible]() { DispatchWindowVisibilityToDart(visible); });
}

void KeqdroidClearStaleSystemProxy() {
  CleanupStaleSystemProxy();
}

// Без WM_SETTINGCHANGE: сеанс кончается, а две рассылки по закрывающимся окнам съели бы до десяти секунд на выход.
// Без самой уборки после перезагрузки системный трафик шёл в мёртвый порт до открытия приложения
void KeqdroidClearSystemProxyOnSessionEnd() {
  // Рабочий поток с ProxyMutex может ждать нашего ответа на HWND_BROADCAST: прокачиваем посланные сообщения.
  std::unique_lock<std::mutex> lock(ProxyMutex(), std::try_to_lock);
  for (int i = 0; !lock.owns_lock() && i < 100; ++i) {
    MSG msg = {};
    ::PeekMessageW(&msg, nullptr, 0, 0, PM_NOREMOVE);
    if (lock.try_lock()) break;
    ::Sleep(15);
  }
  if (!lock.owns_lock()) return;
  std::wstring server;
  if (!OurSystemProxyActive(&server)) {
    return;
  }
  ProxyDebugLog("Session end: clearing loopback system proxy \"%s\"",
                WideToUtf8(server).c_str());
  SetRegistryInternetProxy(false, L"");
  WriteConnectionSettingsBlob(false, L"", kProxyBypass);
  DWORD ignored = 0;
  SetPerConnectionProxy(false, L"", kPerConnBypass, &ignored);
  SetWinHttpProxy(false, L"");
}

void KeqdroidShutdownTunnelChannel() {
  g_shutting_down.store(true);
  g_vpn_channel.reset();
  HWND marshal_hwnd = nullptr;
  std::queue<std::function<void()>> dropped_tasks;
  std::unordered_map<uint64_t, PendingMethodResult> dropped_results;
  {
    auto& state = DispatchState();
    std::lock_guard<std::mutex> lock(state.mutex);
    std::swap(state.task_queue, dropped_tasks);
    std::swap(state.pending_results, dropped_results);
    marshal_hwnd = state.marshal_window;
    state.marshal_window = nullptr;
  }
  dropped_tasks = {};
  dropped_results.clear();
  if (marshal_hwnd != nullptr) {
    ::DestroyWindow(marshal_hwnd);
  }

  // Рабочий поток с ProxyMutex может ждать нашего ответа на HWND_BROADCAST: прокачиваем посланные сообщения.
  std::unique_lock<std::mutex> lock(ProxyMutex(), std::try_to_lock);
  for (int i = 0; !lock.owns_lock() && i < 100; ++i) {
    MSG msg = {};
    ::PeekMessageW(&msg, nullptr, 0, 0, PM_NOREMOVE);
    if (lock.try_lock()) break;
    ::Sleep(15);
  }
  if (!lock.owns_lock()) return;
  std::wstring server;
  if (!OurSystemProxyActive(&server)) {
    return;
  }
  ProxyDebugLog("Window destroy: clearing loopback system proxy \"%s\"",
                WideToUtf8(server).c_str());
  SetRegistryInternetProxy(false, L"");
  WriteConnectionSettingsBlob(false, L"", kProxyBypass);
  DWORD ignored = 0;
  SetPerConnectionProxy(false, L"", kPerConnBypass, &ignored);
  SetWinHttpProxy(false, L"");
  InternetSetOptionW(nullptr, INTERNET_OPTION_SETTINGS_CHANGED, nullptr, 0);
  InternetSetOptionW(nullptr, INTERNET_OPTION_REFRESH, nullptr, 0);
  InternetSetOptionW(nullptr, INTERNET_OPTION_PROXY_SETTINGS_CHANGED, nullptr, 0);
  // WM_SETTINGCHANGE со строкой в lParam требует синхронного маршалинга: SendNotifyMessageW даёт ошибку 1159
  DWORD_PTR broadcast_result = 0;
  SendMessageTimeoutW(
      HWND_BROADCAST, WM_SETTINGCHANGE, 0,
      reinterpret_cast<LPARAM>(const_cast<wchar_t*>(L"InternetSettings")),
      SMTO_ABORTIFHUNG, 250, &broadcast_result);
  SendMessageTimeoutW(
      HWND_BROADCAST, WM_SETTINGCHANGE, 0,
      reinterpret_cast<LPARAM>(const_cast<wchar_t*>(L"ProxyEnable")),
      SMTO_ABORTIFHUNG, 250, &broadcast_result);
}

namespace {

// сборка идёт с _HAS_EXCEPTIONS=0: несовпавший std::get роняет процесс через abort
bool ArgBool(const flutter::EncodableMap* args, const char* key,
             bool fallback) {
  if (!args) return fallback;
  const auto it = args->find(flutter::EncodableValue(key));
  if (it == args->end()) return fallback;
  const auto* v = std::get_if<bool>(&it->second);
  return v ? *v : fallback;
}

int32_t ArgInt(const flutter::EncodableMap* args, const char* key,
               int32_t fallback) {
  if (!args) return fallback;
  const auto it = args->find(flutter::EncodableValue(key));
  if (it == args->end()) return fallback;
  if (const auto* v32 = std::get_if<int32_t>(&it->second)) return *v32;
  if (const auto* v64 = std::get_if<int64_t>(&it->second)) {
    return static_cast<int32_t>(*v64);
  }
  return fallback;
}

std::string ArgString(const flutter::EncodableMap* args, const char* key,
                      const std::string& fallback = std::string()) {
  if (!args) return fallback;
  const auto it = args->find(flutter::EncodableValue(key));
  if (it == args->end()) return fallback;
  const auto* v = std::get_if<std::string>(&it->second);
  return v ? *v : fallback;
}

}  // namespace

void RegisterKeqdroidTunnelChannel(flutter::FlutterEngine* engine) {
  if (engine == nullptr) {
    return;
  }
  g_shutting_down.store(false);

  KeqdroidInitCoreProcessGuard();
  // сироты ядер убиты выше, а их системный прокси снимаем здесь
  CleanupStaleSystemProxy();

  EnsureMarshalWindow();

  auto channel = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      engine->messenger(), kChannel,
      &flutter::StandardMethodCodec::GetInstance());

  channel->SetMethodCallHandler(
      [](const flutter::MethodCall<flutter::EncodableValue>& call,
         std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
        if (call.method_name() == "appendProxyDebugLog") {
          const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
          if (args && args->count(flutter::EncodableValue("message")) > 0) {
            const std::string msg = ArgString(args, "message");
            ProxyDebugLog("%s", msg.c_str());
          }
          result->Success();
          return;
        }

        if (call.method_name() == "getProxyDebugLogs") {
          const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
          const int max_lines =
              static_cast<int>(ArgInt(args, "maxLines", 400));
          result->Success(flutter::EncodableValue(
              ProxyDebugGetLogs(static_cast<std::size_t>(max_lines))));
          return;
        }

        if (call.method_name() == "getProxyDebugLogPath") {
          result->Success(
              flutter::EncodableValue(ProxyDebugGetLogFilePathUtf8()));
          return;
        }

        if (call.method_name() == "clearProxyDebugLogs") {
          ProxyDebugClear();
          result->Success();
          return;
        }

        if (call.method_name() == "setSystemProxy") {
          ProxyDebugLog("--- setSystemProxy called from Dart ---");

          const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
          if (!args) {
            result->Error("INVALID_ARGS", "Expected map arguments");
            return;
          }
          const bool enabled = ArgBool(args, "enabled", false);
          const std::string host = ArgString(args, "host", "127.0.0.1");
          const int socks_port = static_cast<int>(ArgInt(args, "socksPort", 2080));
          const int http_port =
              static_cast<int>(ArgInt(args, "httpPort", socks_port));
          const bool run_probes = ArgBool(args, "probe", false);

          std::wstring settings_ui_proxy;
          std::wstring browser_proxy;
          std::wstring winhttp_proxy;
          if (enabled) {
            const std::string proxy_utf8 =
                host + ":" + std::to_string(http_port);
            settings_ui_proxy = Utf8ToWide(proxy_utf8);
            browser_proxy = settings_ui_proxy;
            winhttp_proxy = settings_ui_proxy;
          }

          ProxyDebugLog(
              "setSystemProxy args enabled=%d host=%s socks=%d http=%d "
              "(SOCKS is not written to system proxy)",
              enabled ? 1 : 0, host.c_str(), socks_port, http_port);

          const uint64_t reply_id = ParkMethodResult(std::move(result));
          if (reply_id == 0) return;

          std::thread([enabled, run_probes, settings_ui_proxy, browser_proxy,
                       winhttp_proxy, reply_id]() {
            if (g_shutting_down.load()) return;
            const ProxyApplyResult apply = ApplySystemProxy(
                enabled, settings_ui_proxy, browser_proxy, winhttp_proxy,
                run_probes);

            bool applied = false;
            std::wstring applied_server;
            if (apply.success && !g_shutting_down.load()) {
              ReadRegistryProxy(&applied, &applied_server);
            }

            PostToPlatformThread([apply, applied, applied_server, reply_id]() {
              auto pending = TakeMethodResult(reply_id);
              if (!pending) return;
              if (!apply.success) {
                char message[512];
                snprintf(
                    message, sizeof(message),
                    "Failed to set system proxy (registry=%d blob=%d "
                    "per_conn=%d wininet_err=0x%08lX). Log: %s",
                    apply.registry ? 1 : 0, apply.connection_blob ? 1 : 0,
                    apply.per_connection ? 1 : 0,
                    static_cast<unsigned long>(apply.wininet_error),
                    ProxyDebugGetLogFilePathUtf8().c_str());
                flutter::EncodableMap details;
                details[flutter::EncodableValue("logFile")] =
                    flutter::EncodableValue(ProxyDebugGetLogFilePathUtf8());
                details[flutter::EncodableValue("logs")] =
                    flutter::EncodableValue(ProxyDebugGetLogs(120));
                details[flutter::EncodableValue("registryOk")] =
                    flutter::EncodableValue(apply.registry);
                details[flutter::EncodableValue("connectionBlobOk")] =
                    flutter::EncodableValue(apply.connection_blob);
                details[flutter::EncodableValue("perConnectionOk")] =
                    flutter::EncodableValue(apply.per_connection);
                details[flutter::EncodableValue("wininetError")] =
                    flutter::EncodableValue(
                        static_cast<int32_t>(apply.wininet_error));
                pending->Error("PROXY_FAILED", message,
                               flutter::EncodableValue(details));
                return;
              }

              flutter::EncodableMap response;
              response[flutter::EncodableValue("registryEnabled")] =
                  flutter::EncodableValue(applied);
              response[flutter::EncodableValue("registryServer")] =
                  flutter::EncodableValue(WideToUtf8(applied_server));
              response[flutter::EncodableValue("logFile")] =
                  flutter::EncodableValue(ProxyDebugGetLogFilePathUtf8());
              response[flutter::EncodableValue("logs")] =
                  flutter::EncodableValue(ProxyDebugGetLogs(80));
              response[flutter::EncodableValue("winInetProbeStatus")] =
                  flutter::EncodableValue(apply.wininet_probe_http_status);
              response[flutter::EncodableValue("winHttpProbeStatus")] =
                  flutter::EncodableValue(apply.winhttp_probe_http_status);
              pending->Success(flutter::EncodableValue(response));
            });
          }).detach();
          return;
        }

        if (call.method_name() == "testSystemProxyHttp") {
          const uint64_t reply_id = ParkMethodResult(std::move(result));
          if (reply_id == 0) return;
          std::thread([reply_id]() {
            if (g_shutting_down.load()) return;
            const int win_inet = ProbeHttpViaWinInetPreconfig();
            if (g_shutting_down.load()) return;
            const int win_http = ProbeHttpViaWinHttpSystemProxy();
            if (g_shutting_down.load()) return;
            PostToPlatformThread([win_inet, win_http, reply_id]() {
              auto pending = TakeMethodResult(reply_id);
              if (!pending) return;
              flutter::EncodableMap response;
              response[flutter::EncodableValue("winInet")] =
                  flutter::EncodableValue(win_inet);
              response[flutter::EncodableValue("winHttp")] =
                  flutter::EncodableValue(win_http);
              pending->Success(flutter::EncodableValue(response));
            });
          }).detach();
          return;
        }

        if (call.method_name() == "getSystemProxy") {
          bool enabled = false;
          std::wstring server;
          ReadRegistryProxy(&enabled, &server);
          flutter::EncodableMap response;
          response[flutter::EncodableValue("enabled")] =
              flutter::EncodableValue(enabled);
          response[flutter::EncodableValue("server")] =
              flutter::EncodableValue(WideToUtf8(server));
          result->Success(flutter::EncodableValue(response));
          return;
        }

        if (call.method_name() == "requestTunnelPermission") {
          result->Success(flutter::EncodableValue(IsProcessElevated()));
          return;
        }

        if (call.method_name() == "setMinimizeToTray") {
          const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
          const bool enabled = ArgBool(args, "enabled", true);
          WindowsTraySetMinimizeToTray(enabled);
          result->Success();
          return;
        }

        if (call.method_name() == "getMinimizeToTray") {
          result->Success(
              flutter::EncodableValue(WindowsTrayGetMinimizeToTray()));
          return;
        }

        if (call.method_name() == "setAutostartInTray") {
          bool enabled = false;
          const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
          if (args) {
            auto it = args->find(flutter::EncodableValue("enabled"));
            if (it != args->end()) {
              const auto* value = std::get_if<bool>(&it->second);
              enabled = value != nullptr && *value;
            }
          }
          KeqdroidSetAutostartInTray(enabled);
          result->Success();
          return;
        }

        if (call.method_name() == "isHiddenInTray") {
          result->Success(flutter::EncodableValue(WindowsTrayIsHiddenInTray()));
          return;
        }

        if (call.method_name() == "setGlobalHotkeys") {
          std::vector<KeqdroidHotkeySpec> specs;
          const auto* args =
              std::get_if<flutter::EncodableList>(call.arguments());
          if (args != nullptr) {
            for (const auto& entry : *args) {
              const auto* map = std::get_if<flutter::EncodableMap>(&entry);
              if (map == nullptr) {
                continue;
              }
              KeqdroidHotkeySpec spec;
              auto action_it = map->find(flutter::EncodableValue("action"));
              if (action_it != map->end()) {
                const auto* action =
                    std::get_if<std::string>(&action_it->second);
                if (action != nullptr) {
                  spec.action = *action;
                }
              }
              auto read_uint = [&](const char* key) -> UINT {
                auto it = map->find(flutter::EncodableValue(key));
                if (it == map->end()) {
                  return 0;
                }
                if (const auto* v32 = std::get_if<int32_t>(&it->second)) {
                  return static_cast<UINT>(*v32);
                }
                if (const auto* v64 = std::get_if<int64_t>(&it->second)) {
                  return static_cast<UINT>(*v64);
                }
                return 0;
              };
              spec.modifiers = read_uint("modifiers");
              spec.virtual_key = read_uint("keyCode");
              if (!spec.action.empty() && spec.virtual_key != 0) {
                specs.push_back(std::move(spec));
              }
            }
          }
          const std::vector<std::string> failed =
              KeqdroidApplyHotkeys(WindowsTrayGetMainHwnd(), specs);
          flutter::EncodableList failed_list;
          for (const auto& action : failed) {
            failed_list.push_back(flutter::EncodableValue(action));
          }
          result->Success(flutter::EncodableValue(failed_list));
          return;
        }

        if (call.method_name() == "restoreMainWindow") {
          result->Success(
              flutter::EncodableValue(WindowsTrayRestoreMainWindow()));
          return;
        }

        if (call.method_name() == "toggleMainWindow") {
          result->Success(
              flutter::EncodableValue(WindowsTrayToggleMainWindow()));
          return;
        }

        if (call.method_name() == "exitApp") {
          WindowsTrayExitApplication(WindowsTrayGetMainHwnd());
          result->Success();
          return;
        }

        if (call.method_name() == "setLaunchAtStartup") {
          const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
          const bool enabled = ArgBool(args, "enabled", false);
          const bool elevated = ArgBool(args, "elevated", false);
          const bool allow_elevation = ArgBool(args, "allowElevation", false);
          const bool approve = ArgBool(args, "approve", false);
          const uint64_t reply_id = ParkMethodResult(std::move(result));
          if (reply_id == 0) return;
          std::thread([enabled, elevated, allow_elevation, approve, reply_id]() {
            if (g_shutting_down.load()) return;
            // UAC только по переключателю в настройках, на старте задачу планировщика не трогаем
            const bool ok =
                KeqdroidApplyAutostart(enabled, elevated, allow_elevation);
            if (enabled && approve) KeqdroidUnblockAutostart();
            PostToPlatformThread([reply_id, ok]() {
              auto pending = TakeMethodResult(reply_id);
              if (pending) pending->Success(flutter::EncodableValue(ok));
            });
          }).detach();
          return;
        }

        if (call.method_name() == "isLaunchAtStartupBlocked") {
          const uint64_t reply_id = ParkMethodResult(std::move(result));
          if (reply_id == 0) return;
          std::thread([reply_id]() {
            if (g_shutting_down.load()) return;
            const bool blocked = KeqdroidIsAutostartBlocked();
            PostToPlatformThread([reply_id, blocked]() {
              auto pending = TakeMethodResult(reply_id);
              if (pending) pending->Success(flutter::EncodableValue(blocked));
            });
          }).detach();
          return;
        }

        if (call.method_name() == "isLaunchAtStartup") {
          const uint64_t reply_id = ParkMethodResult(std::move(result));
          if (reply_id == 0) return;
          std::thread([reply_id]() {
            if (g_shutting_down.load()) return;
            const bool on = KeqdroidIsAutostartEnabled();
            PostToPlatformThread([reply_id, on]() {
              auto pending = TakeMethodResult(reply_id);
              if (pending) pending->Success(flutter::EncodableValue(on));
            });
          }).detach();
          return;
        }

        if (call.method_name() == "isLaunchAtStartupElevated") {
          const uint64_t reply_id = ParkMethodResult(std::move(result));
          if (reply_id == 0) return;
          std::thread([reply_id]() {
            if (g_shutting_down.load()) return;
            const bool elevated = KeqdroidIsAutostartElevated();
            PostToPlatformThread([reply_id, elevated]() {
              auto pending = TakeMethodResult(reply_id);
              if (pending) pending->Success(flutter::EncodableValue(elevated));
            });
          }).detach();
          return;
        }

        if (call.method_name() == "isAutostartLaunch") {
          result->Success(flutter::EncodableValue(HasAutostartFlag()));
          return;
        }

        if (call.method_name() == "getPendingDeepLink") {
          // одноразово, как на Android: иначе подписка импортировалась бы на каждую пересборку вкладки
          if (g_pending_deep_link.empty()) {
            result->Success();
            return;
          }
          const std::string url = g_pending_deep_link;
          g_pending_deep_link.clear();
          result->Success(flutter::EncodableValue(url));
          return;
        }

        if (call.method_name() == "restartAsAdministrator") {
          // хоткеи снять до старта процесса с правами, иначе RegisterHotKey там получит сочетание занято
          KeqdroidUnregisterAllHotkeys(WindowsTrayGetMainHwnd());
          if (!RestartAsAdministrator()) {
            result->Error("ELEVATION_FAILED",
                          "Failed to restart as administrator");
            return;
          }
          result->Success();
          // как Выход из трея: один PostQuitMessage оставлял движок до деструктора окна, и он падал в flutter_windows.dll +0x1d7b0
          PostToPlatformThread(
              []() { WindowsTrayExitApplication(WindowsTrayGetMainHwnd()); });
          return;
        }

        if (call.method_name() == "initCoreProcessGuard") {
          KeqdroidInitCoreProcessGuard();
          result->Success();
          return;
        }

        if (call.method_name() == "attachCoreProcess") {
          const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
          const int32_t pid = ArgInt(args, "pid", 0);
          KeqdroidAttachCoreProcess(static_cast<DWORD>(pid));
          result->Success();
          return;
        }

        if (call.method_name() == "registerSessionCoreProcesses") {
          const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
          const int32_t xray_pid = ArgInt(args, "xrayPid", 0);
          const int32_t singbox_pid = ArgInt(args, "singboxPid", 0);
          KeqdroidRegisterSessionCoreProcesses(static_cast<DWORD>(xray_pid),
                                             static_cast<DWORD>(singbox_pid));
          result->Success();
          return;
        }

        if (call.method_name() == "clearSessionCoreProcesses") {
          KeqdroidClearSessionCoreProcesses();
          result->Success();
          return;
        }

        if (call.method_name() == "removeStaleTunAdapters") {
          std::vector<std::wstring> ids;
          const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
          if (args) {
            auto it = args->find(flutter::EncodableValue("instanceIds"));
            if (it != args->end()) {
              if (const auto* list =
                      std::get_if<flutter::EncodableList>(&it->second)) {
                for (const auto& value : *list) {
                  if (const auto* id = std::get_if<std::string>(&value)) {
                    ids.push_back(Utf8ToWide(*id));
                  }
                }
              }
            }
          }
          const uint64_t reply_id = ParkMethodResult(std::move(result));
          if (reply_id == 0) return;
          std::thread([ids, reply_id]() {
            if (g_shutting_down.load()) return;
            flutter::EncodableList removed;
            for (const auto& id : KeqdroidRemoveStaleWintunAdapters(ids)) {
              removed.emplace_back(WideToUtf8(id));
            }
            PostToPlatformThread([reply_id, removed]() {
              auto pending = TakeMethodResult(reply_id);
              if (pending) pending->Success(flutter::EncodableValue(removed));
            });
          }).detach();
          return;
        }

        if (call.method_name() == "listProcesses") {
          const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
          const bool include_system = ArgBool(args, "includeSystem", false);
          const uint64_t reply_id = ParkMethodResult(std::move(result));
          if (reply_id == 0) return;
          std::thread([include_system, reply_id]() {
            if (g_shutting_down.load()) return;
            const HRESULT com = ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
            flutter::EncodableList apps = ListWindowsApps(include_system);
            if (SUCCEEDED(com)) ::CoUninitialize();
            PostToPlatformThread([reply_id, apps = std::move(apps)]() {
              auto pending = TakeMethodResult(reply_id);
              if (pending) pending->Success(flutter::EncodableValue(apps));
            });
          }).detach();
          return;
        }

        if (call.method_name() == "getAppIcon") {
          const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
          if (!args) {
            result->Error("INVALID_ARGS", "Expected map arguments");
            return;
          }
          const std::string path_utf8 = ArgString(args, "path");
          if (path_utf8.empty()) {
            result->Success(flutter::EncodableValue(std::string()));
            return;
          }
          // иконку тоже в рабочем потоке: список сплита просит её на каждую строку, и прокрутка дёргалась
          const uint64_t reply_id = ParkMethodResult(std::move(result));
          if (reply_id == 0) return;
          std::thread([path = Utf8ToWide(path_utf8), reply_id]() {
            if (g_shutting_down.load()) return;
            // SHDefExtractIcon и SHGetFileInfo требуют COM на своём потоке
            const HRESULT com = ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
            const std::string icon = GetWindowsAppIconBase64(path);
            if (SUCCEEDED(com)) ::CoUninitialize();
            PostToPlatformThread([reply_id, icon]() {
              auto pending = TakeMethodResult(reply_id);
              if (pending) pending->Success(flutter::EncodableValue(icon));
            });
          }).detach();
          return;
        }

        if (call.method_name() == "getLaunchAction") {
          result->Success(flutter::EncodableValue());
          return;
        }

        if (call.method_name() == "clearLaunchAction") {
          result->Success();
          return;
        }

        if (call.method_name() == "getAndroidId") {
          result->Success(flutter::EncodableValue(std::string("")));
          return;
        }

        if (call.method_name() == "getDeviceModel") {
          result->Success(
              flutter::EncodableValue(std::string("Windows PC")));
          return;
        }

        // pid ядер передаёт Dart, у раннера их нет
        if (call.method_name() == "getProcessResources") {
          std::vector<flutter::EncodableValue> core_names;
          std::vector<uint32_t> batch_pids = {0};
          const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
          if (args != nullptr) {
            const auto it = args->find(flutter::EncodableValue("cores"));
            const auto* pids = it == args->end()
                                   ? nullptr
                                   : std::get_if<flutter::EncodableMap>(&it->second);
            if (pids != nullptr) {
              for (const auto& [name, pid] : *pids) {
                int64_t value = 0;
                if (const auto* v32 = std::get_if<int32_t>(&pid)) value = *v32;
                if (const auto* v64 = std::get_if<int64_t>(&pid)) value = *v64;
                if (value > 0) {
                  core_names.push_back(name);
                  batch_pids.push_back(static_cast<uint32_t>(value));
                }
              }
            }
          }
          const uint64_t reply_id = ParkMethodResult(std::move(result));
          if (reply_id == 0) return;
          std::thread([reply_id, core_names = std::move(core_names),
                       batch_pids = std::move(batch_pids)]() {
            if (g_shutting_down.load()) return;
            const auto encode = [](const ProcessResources& r) {
              flutter::EncodableMap m;
              m[flutter::EncodableValue("ok")] = flutter::EncodableValue(r.ok);
              m[flutter::EncodableValue("privateBytes")] =
                  flutter::EncodableValue(static_cast<int64_t>(r.private_bytes));
              m[flutter::EncodableValue("workingSet")] =
                  flutter::EncodableValue(static_cast<int64_t>(r.working_set));
              m[flutter::EncodableValue("peakWorkingSet")] =
                  flutter::EncodableValue(
                      static_cast<int64_t>(r.peak_working_set));
              m[flutter::EncodableValue("handles")] =
                  flutter::EncodableValue(static_cast<int32_t>(r.handles));
              m[flutter::EncodableValue("threads")] =
                  flutter::EncodableValue(static_cast<int32_t>(r.threads));
              m[flutter::EncodableValue("gdiObjects")] =
                  flutter::EncodableValue(static_cast<int32_t>(r.gdi_objects));
              m[flutter::EncodableValue("userObjects")] =
                  flutter::EncodableValue(static_cast<int32_t>(r.user_objects));
              return flutter::EncodableValue(m);
            };
            const auto queried = QueryProcessResourcesBatch(batch_pids);
            flutter::EncodableMap cores;
            for (size_t i = 0; i < core_names.size() && i + 1 < queried.size();
                 ++i) {
              cores[core_names[i]] = encode(queried[i + 1]);
            }
            flutter::EncodableMap response;
            response[flutter::EncodableValue("self")] =
                encode(queried.empty() ? ProcessResources{} : queried[0]);
            response[flutter::EncodableValue("cores")] =
                flutter::EncodableValue(cores);
            PostToPlatformThread([reply_id, response = std::move(response)]() {
              auto pending = TakeMethodResult(reply_id);
              if (pending) pending->Success(flutter::EncodableValue(response));
            });
          }).detach();
          return;
        }

        if (call.method_name() == "getTrafficStats") {
          std::string mode = "tun";
          const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
          if (args != nullptr) {
            const auto mode_it = args->find(flutter::EncodableValue("mode"));
            if (mode_it != args->end()) {
              const auto* mode_str =
                  std::get_if<std::string>(&mode_it->second);
              if (mode_str != nullptr && !mode_str->empty()) {
                mode = *mode_str;
              }
            }
          }
          const uint64_t reply_id = ParkMethodResult(std::move(result));
          if (reply_id == 0) return;
          std::thread([reply_id, mode = std::move(mode)]() {
            if (g_shutting_down.load()) return;
            uint64_t in_octets = 0;
            uint64_t out_octets = 0;
            const bool ok = ReadSessionTrafficCounters(mode.c_str(), &in_octets,
                                                       &out_octets);
            PostToPlatformThread([reply_id, ok, in_octets, out_octets]() {
              auto pending = TakeMethodResult(reply_id);
              if (!pending) return;
              flutter::EncodableMap response;
              response[flutter::EncodableValue("ok")] =
                  flutter::EncodableValue(ok);
              response[flutter::EncodableValue("inOctets")] =
                  flutter::EncodableValue(static_cast<int64_t>(in_octets));
              response[flutter::EncodableValue("outOctets")] =
                  flutter::EncodableValue(static_cast<int64_t>(out_octets));
              pending->Success(flutter::EncodableValue(response));
            });
          }).detach();
          return;
        }

        if (call.method_name() == "getTunBypassInterface") {
          int64_t tun_index = -1;
          bool mihomo_rule = false;
          const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
          if (args != nullptr) {
            const auto index_it = args->find(flutter::EncodableValue("tunIndex"));
            if (index_it != args->end()) {
              tun_index = index_it->second.TryGetLongValue().value_or(-1);
            }
            const auto rule_it = args->find(flutter::EncodableValue("rule"));
            if (rule_it != args->end()) {
              const auto* rule = std::get_if<std::string>(&rule_it->second);
              mihomo_rule = rule != nullptr && *rule == "mihomo";
            }
          }
          if (tun_index <= 0) {
            result->Success();
            return;
          }
          const uint64_t reply_id = ParkMethodResult(std::move(result));
          if (reply_id == 0) return;
          std::thread([reply_id, tun_index, mihomo_rule]() {
            if (g_shutting_down.load()) return;
            const std::wstring alias = FindTunBypassInterface(
                static_cast<uint32_t>(tun_index), mihomo_rule);
            PostToPlatformThread([reply_id, alias]() {
              auto pending = TakeMethodResult(reply_id);
              if (!pending) return;
              if (alias.empty()) {
                pending->Success();
              } else {
                pending->Success(flutter::EncodableValue(WideToUtf8(alias)));
              }
            });
          }).detach();
          return;
        }

        if (call.method_name() == "getPhysicalNetworkTag") {
          const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
          const bool prefer_wifi = ArgBool(args, "preferWifi", false);
          const uint64_t reply_id = ParkMethodResult(std::move(result));
          if (reply_id == 0) return;
          std::thread([reply_id, prefer_wifi]() {
            if (g_shutting_down.load()) return;
            const std::string fp = GetPhysicalNetworkFingerprint(prefer_wifi);
            PostToPlatformThread([reply_id, fp]() {
              auto pending = TakeMethodResult(reply_id);
              if (!pending) return;
              if (fp.empty()) {
                pending->Success();
              } else {
                pending->Success(flutter::EncodableValue(fp));
              }
            });
          }).detach();
          return;
        }

        if (call.method_name() == "getStatus") {
          flutter::EncodableMap status;
          status[flutter::EncodableValue("status")] =
              flutter::EncodableValue(std::string("disconnected"));
          result->Success(flutter::EncodableValue(status));
          return;
        }

        if (call.method_name() == "captureScreenForQr") {
          const uint64_t reply_id = ParkMethodResult(std::move(result));
          if (reply_id == 0) return;
          HWND hwnd = WindowsTrayGetMainHwnd();
          const bool hide = hwnd != nullptr && ::IsWindowVisible(hwnd) &&
                            !::IsIconic(hwnd);
          if (hide) {
            // без переходов DWM окно гаснет за кадр, а не за ~200 мс анимации
            BOOL off = TRUE;
            ::DwmSetWindowAttribute(hwnd, DWMWA_TRANSITIONS_FORCEDISABLED, &off,
                                    sizeof(off));
            ::ShowWindow(hwnd, SW_HIDE);
          }
          std::thread([reply_id, hwnd, hide]() {
            // кадр DWM уже без окна: с запасом на 30 Гц и медленный композитор в ВМ
            if (hide) ::Sleep(150);
            if (g_shutting_down.load()) return;
            std::vector<uint8_t> gray;
            int width = 0;
            int height = 0;
            const bool ok = KeqdroidCaptureScreenGray(&gray, &width, &height);
            PostToPlatformThread([reply_id, hwnd, hide, ok,
                                  gray = std::move(gray), width, height]() {
              if (hide && ::IsWindow(hwnd)) {
                ::ShowWindow(hwnd, SW_SHOW);
                ::SetForegroundWindow(hwnd);
                BOOL on = FALSE;
                ::DwmSetWindowAttribute(hwnd, DWMWA_TRANSITIONS_FORCEDISABLED,
                                        &on, sizeof(on));
              }
              auto pending = TakeMethodResult(reply_id);
              if (!pending) return;
              if (!ok) {
                pending->Error("CAPTURE_FAILED",
                               "Could not capture the screen");
                return;
              }
              pending->Success(flutter::EncodableValue(flutter::EncodableMap{
                  {flutter::EncodableValue("width"), flutter::EncodableValue(width)},
                  {flutter::EncodableValue("height"),
                   flutter::EncodableValue(height)},
                  {flutter::EncodableValue("gray"), flutter::EncodableValue(gray)},
              }));
            });
          }).detach();
          return;
        }

        if (call.method_name() == "stopVpn") {
          const uint64_t reply_id = ParkMethodResult(std::move(result));
          if (reply_id == 0) return;
          std::thread([reply_id]() {
            if (g_shutting_down.load()) return;
            ApplySystemProxy(false, L"", L"", L"");
            PostToPlatformThread([reply_id]() {
              auto pending = TakeMethodResult(reply_id);
              if (pending) pending->Success();
            });
          }).detach();
          return;
        }

        result->NotImplemented();
      });

  g_vpn_channel = std::move(channel);
  if (g_pending_autostart_connect) {
    g_pending_autostart_connect = false;
    DispatchAutostartConnectToDart();
  }
}
