#include "flutter_window.h"

#include <flutter/standard_method_codec.h>
#include <flutter_windows.h>
#include <dwmapi.h>
#include <wtsapi32.h>

#include <cstring>
#include <cwchar>
#include <optional>

#include "flutter/generated_plugin_registrant.h"

#include "deep_link.h"
#include "single_instance.h"
#include "tunnel_channel_handler.h"
#include "windows_tun_service_client.h"
#include "windows_hotkeys.h"
#include "windows_tray.h"

#include <string>

#ifndef WM_DWMCOLORIZATIONCOLORCHANGED
#define WM_DWMCOLORIZATIONCOLORCHANGED 0x0320
#endif

#ifndef DWMWA_CLOAKED
#define DWMWA_CLOAKED 14
#endif

namespace {

// окно показывается по первому кадру, без кадра остаётся процесс без окна и трея;
// id не единица, её первой берёт window_manager, который сабклассит это окно
constexpr UINT_PTR kStartupWatchdogTimerId = 0x4B440001;
// с запасом на самый медленный честный старт
constexpr UINT kStartupWatchdogMs = 20000;

// слайдшоу обоев с автоакцентом шлёт пачки сообщений, схлопываем таймером окна
constexpr UINT_PTR kSystemThemeTimerId = 0x4B440002;
constexpr UINT kSystemThemeCoalesceMs = 50;

constexpr UINT_PTR kOcclusionCheckTimerId = 0x4B440003;
constexpr UINT kOcclusionCheckMs = 2000;
constexpr ULONGLONG kDisplayWakeCoalesceMs = 500;

// GUID_CONSOLE_DISPLAY_STATE: {6FE69556-704A-47A0-8F24-C28D936FDA47}
constexpr GUID kGuidConsoleDisplayState = {
    0x6fe69556,
    0x704a,
    0x47a0,
    {0x8f, 0x24, 0xc2, 0x8d, 0x93, 0x6f, 0xda, 0x47}};

bool IsWindowCompletelyOccluded(HWND hwnd) {
  if (hwnd == nullptr || !::IsWindowVisible(hwnd) || ::IsIconic(hwnd)) {
    return false;
  }
  RECT client_rc = {};
  if (!::GetClientRect(hwnd, &client_rc) ||
      client_rc.right <= client_rc.left ||
      client_rc.bottom <= client_rc.top) {
    return false;
  }
  POINT tl = {client_rc.left, client_rc.top};
  POINT br = {client_rc.right, client_rc.bottom};
  ::ClientToScreen(hwnd, &tl);
  ::ClientToScreen(hwnd, &br);
  RECT target_rc = {tl.x, tl.y, br.x, br.y};
  if (target_rc.right <= target_rc.left || target_rc.bottom <= target_rc.top) {
    return false;
  }

  HRGN visible_rgn = ::CreateRectRgnIndirect(&target_rc);
  if (visible_rgn == nullptr) {
    return false;
  }
  HRGN window_rgn = ::CreateRectRgn(0, 0, 0, 0);
  if (window_rgn == nullptr) {
    ::DeleteObject(visible_rgn);
    return false;
  }

  bool occluded = false;
  for (HWND cur = ::GetWindow(hwnd, GW_HWNDPREV); cur != nullptr;
       cur = ::GetWindow(cur, GW_HWNDPREV)) {
    if (cur == hwnd) continue;
    if (!::IsWindowVisible(cur) || ::IsIconic(cur)) continue;

    const LONG_PTR ex_style = ::GetWindowLongPtrW(cur, GWL_EXSTYLE);
    if ((ex_style & WS_EX_TRANSPARENT) != 0) continue;
    if ((ex_style & WS_EX_LAYERED) != 0) {
      COLORREF cr = 0;
      BYTE alpha = 255;
      DWORD flags = 0;
      if (!::GetLayeredWindowAttributes(cur, &cr, &alpha, &flags)) continue;
      if ((flags & LWA_COLORKEY) != 0) continue;
      if ((flags & LWA_ALPHA) != 0 && alpha < 255) continue;
    }

    DWORD cloaked = 0;
    if (SUCCEEDED(::DwmGetWindowAttribute(cur, DWMWA_CLOAKED, &cloaked,
                                          sizeof(cloaked))) &&
        cloaked != 0) {
      continue;
    }

    RECT custom_rgn_rc = {};
    if (::GetWindowRgnBox(cur, &custom_rgn_rc) != ERROR) {
      continue;
    }

    RECT occ_rc = {};
    if (FAILED(::DwmGetWindowAttribute(cur, DWMWA_EXTENDED_FRAME_BOUNDS,
                                       &occ_rc, sizeof(occ_rc)))) {
      if (!::GetWindowRect(cur, &occ_rc)) continue;
    }
    if (!::IsZoomed(cur)) {
      ::InflateRect(&occ_rc, -8, -8);
    }
    if (occ_rc.right <= occ_rc.left || occ_rc.bottom <= occ_rc.top) {
      continue;
    }

    ::SetRectRgn(window_rgn, occ_rc.left, occ_rc.top, occ_rc.right,
                 occ_rc.bottom);
    if (::CombineRgn(visible_rgn, visible_rgn, window_rgn, RGN_DIFF) ==
        NULLREGION) {
      occluded = true;
      break;
    }
  }

  ::DeleteObject(window_rgn);
  ::DeleteObject(visible_rgn);
  return occluded;
}

// вкладкам нужна ширина узкого телефона (360) рядом с боковой панелью (77)
constexpr int kMinWindowWidth = 480;
constexpr int kMinWindowHeight = 580;

void ApplyMinWindowSize(HWND hwnd, MINMAXINFO* info) {
  const double scale = FlutterDesktopGetDpiForHWND(hwnd) / 96.0;
  LONG width = static_cast<LONG>(kMinWindowWidth * scale);
  LONG height = static_cast<LONG>(kMinWindowHeight * scale);
  // на маленьком экране с крупным масштабом минимум не больше рабочей области
  MONITORINFO monitor = {sizeof(monitor)};
  if (::GetMonitorInfo(::MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST),
                       &monitor)) {
    const LONG work_width = monitor.rcWork.right - monitor.rcWork.left;
    const LONG work_height = monitor.rcWork.bottom - monitor.rcWork.top;
    if (width > work_width) width = work_width;
    if (height > work_height) height = work_height;
  }
  info->ptMinTrackSize.x = width;
  info->ptMinTrackSize.y = height;
}
}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

// деструктор unique_ptr удаляет, не обнулив указатель, и WM_PARENTNOTIFY от гибнущего вида Flutter
// ушёл бы в HandleTopLevelWindowProc уже без вида; при внешнем WM_QUIT сперва штатно сносим окно и прокси
FlutterWindow::~FlutterWindow() {
  if (GetHandle() != nullptr) {
    Destroy();
  }
  flutter_controller_ = nullptr;
}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  RegisterKeqdroidTunnelChannel(flutter_controller_->engine());
  RegisterKeqdroidTunServiceChannel(flutter_controller_->engine());
  SetupSystemThemeChannel();
  SetupWindowSurfaceChannel();
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    first_frame_seen_ = true;
    ::KillTimer(GetHandle(), kStartupWatchdogTimerId);
    if (show_on_first_frame_) {
      this->Show();
      ::SetForegroundWindow(GetHandle());
      KeqdroidNotifyWindowVisibility(true);
    }
  });
  ::SetTimer(GetHandle(), kStartupWatchdogTimerId, kStartupWatchdogMs,
             nullptr);

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  WindowsTrayInit(GetHandle());
  KeqdroidAllowDeepLinkMessages(GetHandle());
  ::ChangeWindowMessageFilterEx(GetHandle(), kAutostartConnectMsg, MSGFLT_ALLOW,
                                nullptr);
  ::ChangeWindowMessageFilterEx(GetHandle(), kActivateWindowMsg, MSGFLT_ALLOW,
                                nullptr);
  wts_registered_ =
      (::WTSRegisterSessionNotification(GetHandle(), NOTIFY_FOR_THIS_SESSION) !=
       FALSE);
  power_display_notify_ = ::RegisterPowerSettingNotification(
      GetHandle(), &kGuidConsoleDisplayState, DEVICE_NOTIFY_WINDOW_HANDLE);

  return true;
}

void FlutterWindow::SetupSystemThemeChannel() {
  system_theme_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "keqdroid/system_theme",
          &flutter::StandardMethodCodec::GetInstance());
  system_theme_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        if (call.method_name() == "startWatch") {
          system_theme_watching_ = true;
          result->Success();
        } else if (call.method_name() == "stopWatch") {
          system_theme_watching_ = false;
          if (GetHandle() != nullptr) {
            ::KillTimer(GetHandle(), kSystemThemeTimerId);
          }
          result->Success();
        } else {
          result->NotImplemented();
        }
      });
}

void FlutterWindow::SetupWindowSurfaceChannel() {
  window_surface_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "keqdroid/window_surface",
          &flutter::StandardMethodCodec::GetInstance());
  window_surface_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        if (call.method_name() == "getSurfaceState") {
          result->Success(flutter::EncodableValue(surface_visible_));
        } else {
          result->NotImplemented();
        }
      });
}

void FlutterWindow::SyncOcclusionTimer(HWND hwnd) {
  if (hwnd == nullptr) {
    return;
  }
  const bool should_poll = !window_active_ && !session_locked_ &&
                           !monitor_off_ && !system_suspended_ &&
                           ::IsWindowVisible(hwnd) && !::IsIconic(hwnd);
  if (should_poll) {
    ::SetTimer(hwnd, kOcclusionCheckTimerId, kOcclusionCheckMs, nullptr);
  } else {
    ::KillTimer(hwnd, kOcclusionCheckTimerId);
  }
}

void FlutterWindow::UpdateSurfaceVisibility(HWND hwnd) {
  const bool next_visible = !session_locked_ && !monitor_off_ &&
                            !system_suspended_ && !window_occluded_;
  SyncOcclusionTimer(hwnd);
  if (surface_visible_ == next_visible) {
    return;
  }
  surface_visible_ = next_visible;
  if (window_surface_channel_) {
    flutter::EncodableMap args;
    args[flutter::EncodableValue("visible")] =
        flutter::EncodableValue(surface_visible_);
    window_surface_channel_->InvokeMethod(
        "onSurfaceVisibilityChanged",
        std::make_unique<flutter::EncodableValue>(args));
  }
  if (surface_visible_ && flutter_controller_) {
    flutter_controller_->ForceRedraw();
  }
}

void FlutterWindow::HandleDisplayWake() {
  const ULONGLONG now = ::GetTickCount64();
  if (last_display_wake_ms_ != 0 &&
      (now - last_display_wake_ms_) < kDisplayWakeCoalesceMs) {
    return;
  }
  last_display_wake_ms_ = now;
  if (flutter_controller_) {
    flutter_controller_->engine()->ReloadSystemFonts();
  }
  if (window_surface_channel_) {
    window_surface_channel_->InvokeMethod(
        "onDisplayWake", std::make_unique<flutter::EncodableValue>());
  }
}

void FlutterWindow::OnDestroy() {
  KeqdroidUnregisterAllHotkeys(GetHandle());
  WindowsTrayDispose(GetHandle());
  // до сноса flutter_controller_: отрезаем отложенные ответы канала и без блокировки снимаем наш прокси
  system_theme_watching_ = false;
  if (GetHandle() != nullptr) {
    ::KillTimer(GetHandle(), kSystemThemeTimerId);
    ::KillTimer(GetHandle(), kOcclusionCheckTimerId);
  }
  if (power_display_notify_ != nullptr) {
    ::UnregisterPowerSettingNotification(power_display_notify_);
    power_display_notify_ = nullptr;
  }
  if (wts_registered_ && GetHandle() != nullptr) {
    ::WTSUnRegisterSessionNotification(GetHandle());
    wts_registered_ = false;
  }
  if (system_theme_channel_) {
    system_theme_channel_->SetMethodCallHandler(nullptr);
    system_theme_channel_.reset();
  }
  if (window_surface_channel_) {
    window_surface_channel_->SetMethodCallHandler(nullptr);
    window_surface_channel_.reset();
  }
  ShutdownKeqdroidTunServiceChannel();
  KeqdroidShutdownTunnelChannel();

  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

void FlutterWindow::ReportStartupFailure(HWND hwnd) {
  // закрытие обязано завершать процесс: иконку трея ставит Dart, а его нет
  WindowsTraySetMinimizeToTray(false);
  ::ShowWindow(hwnd, SW_SHOW);
  ::SetForegroundWindow(hwnd);
  ::MessageBoxW(
      hwnd,
      L"keqdroid запустился, но не смог показать интерфейс.\n\n"
      L"Закройте это окно и пришлите файл app.log из папки\n"
      L"%APPDATA%\\com.keqdroid\\keqdroid — по нему видно, что сломалось.",
      L"keqdroid", MB_OK | MB_ICONERROR);
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  // до Flutter и плагинов: любой может ответить сам, и прокси повис бы; на WM_QUERYENDSESSION рано, выключение ещё отменят
  if (message == WM_ENDSESSION && wparam) {
    KeqdroidClearSystemProxyOnSessionEnd();
  }
  // тоже до плагинов: window_manager отвечает на WM_GETMINMAXINFO сам и дальше не пускает
  if (message == WM_GETMINMAXINFO) {
    ApplyMinWindowSize(hwnd, reinterpret_cast<MINMAXINFO*>(lparam));
  }
  // до HandleTopLevelWindowProc: плагин может перехватить сообщение;
  // не возвращаем управление, чтобы движок Flutter тоже обновил системную яркость
  if (system_theme_watching_ &&
      (message == WM_DWMCOLORIZATIONCOLORCHANGED ||
       (message == WM_SETTINGCHANGE && lparam != 0 &&
        std::wcscmp(reinterpret_cast<const wchar_t*>(lparam),
                    L"ImmersiveColorSet") == 0))) {
    ::SetTimer(hwnd, kSystemThemeTimerId, kSystemThemeCoalesceMs, nullptr);
  }

  if (message == WM_WTSSESSION_CHANGE) {
    if (wparam == WTS_SESSION_LOCK || wparam == WTS_CONSOLE_DISCONNECT ||
        wparam == WTS_REMOTE_DISCONNECT) {
      session_locked_ = true;
      UpdateSurfaceVisibility(hwnd);
    } else if (wparam == WTS_SESSION_UNLOCK ||
               wparam == WTS_CONSOLE_CONNECT ||
               wparam == WTS_REMOTE_CONNECT) {
      session_locked_ = false;
      if (!window_active_ && ::IsWindowVisible(hwnd) && !::IsIconic(hwnd)) {
        window_occluded_ = IsWindowCompletelyOccluded(hwnd);
      } else {
        window_occluded_ = false;
      }
      UpdateSurfaceVisibility(hwnd);
    }
  }

  if (message == WM_POWERBROADCAST) {
    if (wparam == PBT_APMSUSPEND) {
      system_suspended_ = true;
      UpdateSurfaceVisibility(hwnd);
    } else if (wparam == PBT_APMRESUMEAUTOMATIC ||
               wparam == PBT_APMRESUMESUSPEND) {
      system_suspended_ = false;
      UpdateSurfaceVisibility(hwnd);
      HandleDisplayWake();
    } else if (wparam == PBT_POWERSETTINGCHANGE && lparam != 0) {
      const auto* setting =
          reinterpret_cast<const POWERBROADCAST_SETTING*>(lparam);
      if (::IsEqualGUID(setting->PowerSetting, kGuidConsoleDisplayState) &&
          setting->DataLength >= sizeof(DWORD)) {
        DWORD display_state = 0;
        std::memcpy(&display_state, setting->Data, sizeof(DWORD));
        const bool was_off = monitor_off_;
        monitor_off_ = (display_state == 0);
        UpdateSurfaceVisibility(hwnd);
        if (was_off && !monitor_off_) {
          HandleDisplayWake();
        }
      }
    }
  }

  if (message == WM_DISPLAYCHANGE) {
    HandleDisplayWake();
  }

  if (message == WM_ACTIVATE) {
    if (LOWORD(wparam) == WA_INACTIVE) {
      window_active_ = false;
      SyncOcclusionTimer(hwnd);
    } else {
      window_active_ = true;
      window_occluded_ = false;
      UpdateSurfaceVisibility(hwnd);
    }
  }

  if (message == WM_SHOWWINDOW) {
    window_occluded_ = false;
    if (!wparam) {
      ::KillTimer(hwnd, kOcclusionCheckTimerId);
    } else {
      UpdateSurfaceVisibility(hwnd);
    }
  }

  if (message == WM_SIZE) {
    if (wparam == SIZE_MINIMIZED) {
      WindowsTrayNoteWindowMinimized();
      window_occluded_ = false;
      ::KillTimer(hwnd, kOcclusionCheckTimerId);
    } else if (wparam == SIZE_RESTORED || wparam == SIZE_MAXIMIZED) {
      WindowsTrayNoteWindowRestored();
      window_occluded_ = false;
      UpdateSurfaceVisibility(hwnd);
    }
  }

  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    // window_manager на SIZE_MINIMIZED возвращает 0 сам: вид Flutter не узнаёт про 0x0 и шлёт inactive вместо hidden
    if (result && !(message == WM_SIZE && wparam == SIZE_MINIMIZED)) {
      return *result;
    }
  }

  {
    LRESULT tray_result = 0;
    if (WindowsTrayHandleMessage(hwnd, message, wparam, lparam, &tray_result)) {
      return tray_result;
    }
  }

  switch (message) {
    case kAutostartConnectMsg:
      KeqdroidRequestAutostartConnect();
      return 0;
    case kActivateWindowMsg:
      if (!first_frame_seen_) {
        show_on_first_frame_ = true;
        WindowsTrayCancelStartHidden();
      } else {
        WindowsTrayActivateMainWindow();
      }
      return 1;
    case WM_COPYDATA: {
      std::string url;
      if (KeqdroidDeepLinkFromCopyData(lparam, &url)) {
        // из трея поднимаемся сами: только этот процесс знает, спрятано ли окно, а итог импорта должно быть видно
        if (!first_frame_seen_) {
          show_on_first_frame_ = true;
          WindowsTrayCancelStartHidden();
        } else {
          WindowsTrayActivateMainWindow();
        }
        KeqdroidRequestDeepLink(url);
        return TRUE;
      }
      break;
    }
    case WM_HOTKEY: {
      const std::string action =
          KeqdroidHotkeyActionForId(static_cast<int>(wparam));
      if (!action.empty()) {
        KeqdroidNotifyHotkeyPressed(action);
        return 0;
      }
      break;
    }
    case WM_TIMER:
      if (wparam == kStartupWatchdogTimerId) {
        ::KillTimer(hwnd, kStartupWatchdogTimerId);
        if (!first_frame_seen_) {
          ReportStartupFailure(hwnd);
        }
        return 0;
      }
      if (wparam == kSystemThemeTimerId) {
        ::KillTimer(hwnd, kSystemThemeTimerId);
        if (system_theme_watching_ && system_theme_channel_) {
          system_theme_channel_->InvokeMethod(
              "onChanged", std::make_unique<flutter::EncodableValue>());
        }
        return 0;
      }
      if (wparam == kOcclusionCheckTimerId) {
        if (window_active_ || session_locked_ || monitor_off_ ||
            system_suspended_ || !::IsWindowVisible(hwnd) ||
            ::IsIconic(hwnd)) {
          ::KillTimer(hwnd, kOcclusionCheckTimerId);
          if (window_occluded_) {
            window_occluded_ = false;
            UpdateSurfaceVisibility(hwnd);
          }
          return 0;
        }
        const bool occluded = IsWindowCompletelyOccluded(hwnd);
        if (occluded != window_occluded_) {
          window_occluded_ = occluded;
          UpdateSurfaceVisibility(hwnd);
        }
        return 0;
      }
      break;
    case WM_FONTCHANGE:
      if (flutter_controller_) {
        flutter_controller_->engine()->ReloadSystemFonts();
      }
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
