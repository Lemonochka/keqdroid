#include "windows_process_memory.h"

#include <windows.h>
#include <psapi.h>
#include <tlhelp32.h>

#include <atomic>
#include <memory>
#include <thread>
#include <unordered_map>
#include <vector>

namespace {

std::atomic<bool> g_prefetching{false};

void PrefetchCommittedMemory() {
  std::vector<WIN32_MEMORY_RANGE_ENTRY> ranges;
  MEMORY_BASIC_INFORMATION info{};
  const char* address = nullptr;
  while (VirtualQuery(address, &info, sizeof(info)) == sizeof(info)) {
    const bool readable =
        info.Protect != 0 && (info.Protect & (PAGE_NOACCESS | PAGE_GUARD)) == 0;
    if (info.State == MEM_COMMIT && readable &&
        (info.Type == MEM_PRIVATE || info.Type == MEM_IMAGE)) {
      ranges.push_back({info.BaseAddress, info.RegionSize});
    }
    address = static_cast<const char*>(info.BaseAddress) + info.RegionSize;
  }
  if (!ranges.empty()) {
    PrefetchVirtualMemory(GetCurrentProcess(), ranges.size(), ranges.data(), 0);
  }
}

std::unordered_map<DWORD, uint32_t> ThreadCounts(
    const std::vector<DWORD>& targets) {
  std::unordered_map<DWORD, uint32_t> counts;
  if (targets.empty()) return counts;
  for (DWORD pid : targets) {
    counts.emplace(pid, 0);
  }
  HANDLE snapshot = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
  if (snapshot == INVALID_HANDLE_VALUE) return counts;
  PROCESSENTRY32W entry{};
  entry.dwSize = sizeof(entry);
  size_t remaining = counts.size();
  if (Process32FirstW(snapshot, &entry)) {
    do {
      const auto it = counts.find(entry.th32ProcessID);
      if (it != counts.end()) {
        it->second = entry.cntThreads;
        if (--remaining == 0) break;
      }
    } while (Process32NextW(snapshot, &entry));
  }
  CloseHandle(snapshot);
  return counts;
}

ProcessResources QuerySingleProcess(DWORD self_pid, uint32_t pid,
                                    uint32_t threads) {
  ProcessResources out;
  const bool self = pid == 0 || static_cast<DWORD>(pid) == self_pid;
  const DWORD target = self ? self_pid : static_cast<DWORD>(pid);
  HANDLE process =
      self ? GetCurrentProcess()
           : OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, target);
  if (process == nullptr) return out;

  PROCESS_MEMORY_COUNTERS_EX counters{};
  if (GetProcessMemoryInfo(process,
                           reinterpret_cast<PROCESS_MEMORY_COUNTERS*>(&counters),
                           sizeof(counters))) {
    out.ok = true;
    out.private_bytes = counters.PrivateUsage;
    out.working_set = counters.WorkingSetSize;
    out.peak_working_set = counters.PeakWorkingSetSize;
  }
  DWORD handles = 0;
  if (GetProcessHandleCount(process, &handles)) out.handles = handles;
  out.gdi_objects = GetGuiResources(process, GR_GDIOBJECTS);
  out.user_objects = GetGuiResources(process, GR_USEROBJECTS);
  out.threads = threads;

  if (!self) CloseHandle(process);
  return out;
}

}  // namespace

ProcessResources QueryProcessResources(uint32_t pid) {
  return QueryProcessResourcesBatch({pid}).front();
}

std::vector<ProcessResources> QueryProcessResourcesBatch(
    const std::vector<uint32_t>& pids) {
  std::vector<ProcessResources> results;
  results.reserve(pids.size());
  if (pids.empty()) return results;
  const DWORD self_pid = GetCurrentProcessId();
  std::vector<DWORD> targets;
  targets.reserve(pids.size());
  for (uint32_t pid : pids) {
    targets.push_back(pid == 0 ? self_pid : static_cast<DWORD>(pid));
  }
  const auto thread_counts = ThreadCounts(targets);
  for (size_t i = 0; i < pids.size(); ++i) {
    const auto it = thread_counts.find(targets[i]);
    const uint32_t threads = it == thread_counts.end() ? 0 : it->second;
    results.push_back(QuerySingleProcess(self_pid, pids[i], threads));
  }
  return results;
}

void PrefetchOwnMemory(DWORD wait_ms) {
  if (g_prefetching.exchange(true)) return;
  std::shared_ptr<void> done(CreateEventW(nullptr, TRUE, FALSE, nullptr),
                             [](HANDLE event) {
                               if (event != nullptr) CloseHandle(event);
                             });
  std::thread([done] {
    PrefetchCommittedMemory();
    g_prefetching = false;
    if (done.get() != nullptr) SetEvent(done.get());
  }).detach();
  if (done.get() != nullptr) WaitForSingleObject(done.get(), wait_ms);
}
