#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include <sddl.h>
#include <string>

#include "deep_link.h"
#include "flutter_window.h"
#include "single_instance.h"
#include "tunnel_channel_handler.h"
#include "utils.h"
#include "window_placement.h"
#include "windows_autostart.h"
#include "windows_core_lifecycle.h"
#include "windows_tray.h"

namespace {

constexpr wchar_t kWindowClassName[] = L"FLUTTER_RUNNER_WIN32_WINDOW";
constexpr wchar_t kWindowTitle[] = L"keqdroid";
constexpr wchar_t kSingleInstanceMutex[] = L"Local\\KeqDroid.SingleInstance";
constexpr wchar_t kAdminRestartFlag[] = L"--admin-restart";
constexpr wchar_t kAutostartFlag[] = L"--autostart";
// зовёт установщик (windows/installer/keqdroid.iss), окно не создаётся
constexpr wchar_t kUninstallCleanupFlag[] = L"--uninstall-cleanup";
constexpr wchar_t kAdoptAutostartFlag[] = L"--adopt-autostart";

HANDLE g_instance_mutex = nullptr;

std::wstring CurrentUserSidString() {
  HANDLE token = nullptr;
  if (!::OpenProcessToken(::GetCurrentProcess(), TOKEN_QUERY, &token)) {
    return std::wstring();
  }
  DWORD size = 0;
  ::GetTokenInformation(token, TokenUser, nullptr, 0, &size);
  std::wstring sid;
  if (size > 0) {
    auto* user = static_cast<TOKEN_USER*>(::LocalAlloc(LPTR, size));
    if (user != nullptr) {
      if (::GetTokenInformation(token, TokenUser, user, size, &size)) {
        wchar_t* text = nullptr;
        if (::ConvertSidToStringSidW(user->User.Sid, &text) &&
            text != nullptr) {
          sid = text;
          ::LocalFree(text);
        }
      }
      ::LocalFree(user);
    }
  }
  ::CloseHandle(token);
  return sid;
}

// процесс из планировщика идёт с правами: без метки ME обычный ярлык получает ACCESS_DENIED на мьютексе
HANDLE CreateSingleInstanceMutex(DWORD* out_error) {
  PSECURITY_DESCRIPTOR sd = nullptr;
  SECURITY_ATTRIBUTES sa = {sizeof(sa), nullptr, FALSE};
  SECURITY_ATTRIBUTES* sa_ptr = nullptr;
  const std::wstring sid = CurrentUserSidString();
  if (!sid.empty()) {
    const std::wstring sddl =
        L"D:(A;;GA;;;SY)(A;;GA;;;BA)(A;;GA;;;" + sid + L")S:(ML;;NW;;;ME)";
    if (::ConvertStringSecurityDescriptorToSecurityDescriptorW(
            sddl.c_str(), SDDL_REVISION_1, &sd, nullptr)) {
      sa.lpSecurityDescriptor = sd;
      sa_ptr = &sa;
    }
  }
  ::SetLastError(ERROR_SUCCESS);
  HANDLE handle = ::CreateMutexW(sa_ptr, TRUE, kSingleInstanceMutex);
  DWORD err = ::GetLastError();
  if (handle == nullptr && sa_ptr != nullptr && err != ERROR_ACCESS_DENIED) {
    ::SetLastError(ERROR_SUCCESS);
    handle = ::CreateMutexW(nullptr, TRUE, kSingleInstanceMutex);
    err = ::GetLastError();
  }
  if (sd != nullptr) {
    ::LocalFree(sd);
  }
  if (out_error != nullptr) {
    *out_error = err;
  }
  return handle;
}

bool FileExistsAt(const std::wstring& path) {
  const DWORD attrs = ::GetFileAttributesW(path.c_str());
  return attrs != INVALID_FILE_ATTRIBUTES &&
         (attrs & FILE_ATTRIBUTE_DIRECTORY) == 0;
}

std::wstring CurrentExecutableDir() {
  std::wstring buf(MAX_PATH, L'\0');
  while (buf.size() <= 32768) {
    const DWORD len =
        ::GetModuleFileNameW(nullptr, buf.data(), static_cast<DWORD>(buf.size()));
    if (len == 0) {
      return std::wstring();
    }
    if (len < buf.size()) {
      buf.resize(len);
      const auto slash = buf.find_last_of(L"\\/");
      if (slash == std::wstring::npos) {
        return std::wstring();
      }
      buf.resize(slash);
      return buf;
    }
    buf.resize(buf.size() * 2, L'\0');
  }
  return std::wstring();
}

void ReportWindowCreateFailure() {
  const std::wstring dir = CurrentExecutableDir();
  bool missing_data = false;
  if (!dir.empty()) {
    const bool has_icu = FileExistsAt(dir + L"\\data\\icudtl.dat");
    const bool has_code =
        FileExistsAt(dir + L"\\data\\app.so") ||
        FileExistsAt(dir + L"\\data\\flutter_assets\\kernel_blob.bin");
    missing_data = !has_icu || !has_code;
  }

  const bool ru = PRIMARYLANGID(::GetUserDefaultUILanguage()) == LANG_RUSSIAN;
  const wchar_t* text = nullptr;
  if (missing_data) {
    text = ru
               ? L"Не удалось запустить keqdroid: рядом с keqdroid.exe "
                 L"отсутствуют или заблокированы файлы в папке data "
                 L"(например, data\\app.so).\n\n"
                 L"Проверьте Журнал защиты Windows (антивирус мог поместить "
                 L"файл в карантин), распакуйте архив целиком в отдельную "
                 L"папку или переустановите приложение. Ваши подписки и "
                 L"настройки сохранены."
               : L"keqdroid could not start because required files in the "
                 L"\"data\" folder next to keqdroid.exe are missing or "
                 L"blocked (for example, data\\app.so).\n\n"
                 L"Check Windows Security protection history, extract the "
                 L"full archive into its own folder, or reinstall the app. "
                 L"Your subscriptions and settings are preserved.";
  } else {
    text = ru
               ? L"keqdroid не смог создать главное окно или графический "
                 L"контекст.\n\n"
                 L"Попробуйте перезагрузить компьютер или переустановить "
                 L"приложение."
               : L"keqdroid could not initialize its main window or graphics "
                 L"context.\n\n"
                 L"Try restarting your computer or reinstalling the app.";
  }
  ::MessageBoxW(nullptr, text, L"keqdroid", MB_OK | MB_ICONERROR);
}

bool HasCommandLineFlag(const wchar_t* flag) {
  int argc = 0;
  wchar_t** argv = ::CommandLineToArgvW(::GetCommandLineW(), &argc);
  if (argv == nullptr) {
    return false;
  }
  bool found = false;
  for (int i = 1; i < argc; ++i) {
    if (_wcsicmp(argv[i], flag) == 0) {
      found = true;
      break;
    }
  }
  ::LocalFree(argv);
  return found;
}

bool HasAdminRestartFlag() {
  return HasCommandLineFlag(kAdminRestartFlag);
}

bool HasAutostartFlag() {
  return HasCommandLineFlag(kAutostartFlag);
}

// мьютекс держится с первой строки, а окно появляется чуть позже, и вторая ссылка сразу за первой не нашла бы, кому отдаться
HWND WaitForExistingWindow() {
  for (int attempt = 0; attempt < 30; ++attempt) {
    HWND existing = ::FindWindowW(kWindowClassName, kWindowTitle);
    if (existing != nullptr) {
      return existing;
    }
    ::Sleep(100);
  }
  return nullptr;
}

void NotifyExistingInstanceAutostart(HWND existing) {
  if (existing == nullptr) {
    existing = WaitForExistingWindow();
  }
  if (existing != nullptr) {
    ::PostMessageW(existing, kAutostartConnectMsg, 0, 0);
  }
}

void GrantForegroundToWindow(HWND existing) {
  if (existing == nullptr) {
    return;
  }
  DWORD owner_pid = 0;
  ::GetWindowThreadProcessId(existing, &owner_pid);
  if (owner_pid != 0) {
    ::AllowSetForegroundWindow(owner_pid);
  }
}

bool ActivateExistingInstance(HWND existing) {
  if (existing == nullptr) {
    existing = WaitForExistingWindow();
  }
  if (existing == nullptr) {
    return WindowsTrayActivateMainWindow();
  }
  GrantForegroundToWindow(existing);
  DWORD_PTR handled = 0;
  if (::SendMessageTimeoutW(existing, kActivateWindowMsg, 0, 0,
                            SMTO_ABORTIFHUNG, 3000, &handled) != 0 &&
      handled != 0) {
    return true;
  }
  ::ShowWindowAsync(existing, ::IsIconic(existing) ? SW_RESTORE : SW_SHOW);
  ::SetForegroundWindow(existing);
  return true;
}

}  // namespace

void RunnerReleaseSingleInstanceMutex() {
  if (g_instance_mutex == nullptr) {
    return;
  }
  ::ReleaseMutex(g_instance_mutex);
  ::CloseHandle(g_instance_mutex);
  g_instance_mutex = nullptr;
}

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  if (HasCommandLineFlag(kUninstallCleanupFlag)) {
    KeqdroidKillOrphanCores();
    KeqdroidClearStaleSystemProxy();
    KeqdroidRemoveAutostartOfThisExe();
    KeqdroidUnregisterUrlProtocols();
    ::CoUninitialize();
    return EXIT_SUCCESS;
  }
  if (HasCommandLineFlag(kAdoptAutostartFlag)) {
    KeqdroidAdoptElevatedAutostart();
    ::CoUninitialize();
    return EXIT_SUCCESS;
  }

  flutter::DartProject project(L"data");

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  const bool admin_restart = HasAdminRestartFlag();
  const std::string deep_link = KeqdroidDeepLinkFromCommandLine();
  const bool start_in_tray = HasAutostartFlag() && KeqdroidAutostartInTray();

  if (admin_restart) {
    for (int attempt = 0; attempt < 100; ++attempt) {
      DWORD mutex_err = ERROR_SUCCESS;
      g_instance_mutex = CreateSingleInstanceMutex(&mutex_err);
      if (g_instance_mutex != nullptr &&
          mutex_err != ERROR_ALREADY_EXISTS &&
          mutex_err != ERROR_ACCESS_DENIED) {
        break;
      }
      if (g_instance_mutex != nullptr) {
        ::CloseHandle(g_instance_mutex);
        g_instance_mutex = nullptr;
      }
      ::Sleep(100);
    }
    if (g_instance_mutex == nullptr) {
      g_instance_mutex = CreateSingleInstanceMutex(nullptr);
    }
  } else {
    DWORD mutex_err = ERROR_SUCCESS;
    g_instance_mutex = CreateSingleInstanceMutex(&mutex_err);
    if (mutex_err == ERROR_ALREADY_EXISTS || mutex_err == ERROR_ACCESS_DENIED) {
      HWND existing = WaitForExistingWindow();
      bool activated_via_link = false;
      if (!deep_link.empty()) {
        GrantForegroundToWindow(existing);
        activated_via_link =
            KeqdroidForwardDeepLinkToRunningInstance(existing, deep_link);
      }
      if (HasAutostartFlag()) {
        NotifyExistingInstanceAutostart(existing);
      }
      // Run и задача планировщика могут сработать обе, и вторая подняла бы окно из трея
      if (!start_in_tray && !activated_via_link) {
        ActivateExistingInstance(existing);
      }
      if (g_instance_mutex != nullptr) {
        ::CloseHandle(g_instance_mutex);
        g_instance_mutex = nullptr;
      }
      ::CoUninitialize();
      return EXIT_SUCCESS;
    }
  }

  // на каждом старте: приложение портативное и обновляет себя на месте, путь иначе никто не поправит
  KeqdroidRegisterUrlProtocols();
  if (!deep_link.empty()) {
    KeqdroidSetPendingDeepLink(deep_link);
  }

  FlutterWindow window(project);
  window.SetShowOnFirstFrame(!start_in_tray);
  if (start_in_tray) {
    WindowsTrayStartHidden(SW_SHOWNORMAL);
  }
  const Win32Window::Size size(920, 720);
  const Win32Window::Point origin = Win32Window::ComputeCenteredOrigin(size);
  if (!window.Create(L"keqdroid", origin, size)) {
    if (!start_in_tray) {
      ReportWindowCreateFailure();
    }
    RunnerReleaseSingleInstanceMutex();
    ::CoUninitialize();
    return EXIT_FAILURE;
  }
  bool restore_maximized = false;
  if (KeqdroidRestoreWindowPlacement(window.GetHandle(), &restore_maximized) &&
      restore_maximized) {
    window.SetPreferredShowCommand(SW_SHOWMAXIMIZED);
    if (WindowsTrayIsHiddenInTray()) {
      WindowsTrayStartHidden(SW_SHOWMAXIMIZED);
    }
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  RunnerReleaseSingleInstanceMutex();
  ::CoUninitialize();
  return EXIT_SUCCESS;
}
