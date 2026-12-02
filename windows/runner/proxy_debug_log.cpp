#include "proxy_debug_log.h"

#include <windows.h>

#include <cstdarg>
#include <cstdio>
#include <deque>
#include <fstream>
#include <mutex>
#include <string>

namespace {

constexpr std::size_t kMaxBufferedLines = 2000;

// без atexit-деструктора: фоновый поток пробы системного прокси может дописывать при выходе из wWinMain
struct ProxyDebugState {
  std::mutex mutex;
  std::deque<std::string> lines;
  std::wstring log_file_path;
};

ProxyDebugState& LogState() {
  static ProxyDebugState* state = new ProxyDebugState();
  return *state;
}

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
  std::string utf8(static_cast<std::size_t>(size), '\0');
  ::WideCharToMultiByte(CP_UTF8, 0, wide.c_str(), static_cast<int>(wide.size()),
                        utf8.data(), size, nullptr, nullptr);
  return utf8;
}

void EnsureLogFilePathUnlocked(ProxyDebugState& state) {
  if (!state.log_file_path.empty()) {
    return;
  }
  wchar_t temp[MAX_PATH] = {};
  const DWORD len = ::GetTempPathW(MAX_PATH, temp);
  if (len == 0 || len >= MAX_PATH) {
    state.log_file_path = L"keqdis_proxy_debug.log";
    return;
  }
  state.log_file_path = std::wstring(temp) + L"keqdis_proxy_debug.log";
}

void AppendLineUnlocked(ProxyDebugState& state, const std::string& line) {
  state.lines.push_back(line);
  while (state.lines.size() > kMaxBufferedLines) {
    state.lines.pop_front();
  }

  EnsureLogFilePathUnlocked(state);
  std::ofstream out(state.log_file_path, std::ios::app);
  if (out) {
    out << line << '\n';
  }

  std::string debug_line = line + "\n";
  ::OutputDebugStringA(debug_line.c_str());
}

}  // namespace

void ProxyDebugClear() {
  auto& state = LogState();
  std::lock_guard<std::mutex> lock(state.mutex);
  state.lines.clear();
  EnsureLogFilePathUnlocked(state);
  std::ofstream out(state.log_file_path, std::ios::trunc);
}

void ProxyDebugLog(const char* fmt, ...) {
  char message[2048] = {};
  va_list args;
  va_start(args, fmt);
  vsnprintf(message, sizeof(message), fmt, args);
  va_end(args);

  SYSTEMTIME st = {};
  ::GetLocalTime(&st);

  char line[2300] = {};
  snprintf(line, sizeof(line), "%04u-%02u-%02u %02u:%02u:%02u.%03u %s", st.wYear,
           st.wMonth, st.wDay, st.wHour, st.wMinute, st.wSecond, st.wMilliseconds,
           message);

  auto& state = LogState();
  std::lock_guard<std::mutex> lock(state.mutex);
  AppendLineUnlocked(state, line);
}

std::string ProxyDebugGetLogs(const std::size_t max_lines) {
  auto& state = LogState();
  std::lock_guard<std::mutex> lock(state.mutex);
  if (state.lines.empty()) {
    EnsureLogFilePathUnlocked(state);
    return std::string("(proxy debug log empty — file: ") +
           WideToUtf8(state.log_file_path) + ")";
  }

  const std::size_t count =
      max_lines == 0 ? state.lines.size()
                     : (max_lines < state.lines.size() ? max_lines : state.lines.size());
  const std::size_t start = state.lines.size() - count;

  std::string out;
  out.reserve(count * 80);
  for (std::size_t i = start; i < state.lines.size(); ++i) {
    out += state.lines[i];
    out += '\n';
  }
  return out;
}

std::string ProxyDebugGetLogFilePathUtf8() {
  auto& state = LogState();
  std::lock_guard<std::mutex> lock(state.mutex);
  EnsureLogFilePathUnlocked(state);
  return WideToUtf8(state.log_file_path);
}
