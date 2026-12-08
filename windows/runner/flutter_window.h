#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/encodable_value.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>

#include <memory>

#include "win32_window.h"

// A window that does nothing but host a Flutter view.
class FlutterWindow : public Win32Window {
 public:
  // Creates a new FlutterWindow hosting a Flutter view running |project|.
  explicit FlutterWindow(const flutter::DartProject& project);
  virtual ~FlutterWindow();

  void SetShowOnFirstFrame(bool show) { show_on_first_frame_ = show; }

 protected:
  // Win32Window:
  bool OnCreate() override;
  void OnDestroy() override;
  LRESULT MessageHandler(HWND window, UINT const message, WPARAM const wparam,
                         LPARAM const lparam) noexcept override;

 private:
  void ReportStartupFailure(HWND hwnd);
  void SetupSystemThemeChannel();
  void SetupWindowSurfaceChannel();
  void UpdateSurfaceVisibility(HWND hwnd);
  void SyncOcclusionTimer(HWND hwnd);
  void HandleDisplayWake();

  // The project to run.
  flutter::DartProject project_;

  // The Flutter instance hosted by this window.
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;

  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      system_theme_channel_;
  bool system_theme_watching_ = false;

  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      window_surface_channel_;
  HPOWERNOTIFY power_display_notify_ = nullptr;
  bool wts_registered_ = false;
  bool window_active_ = true;
  bool session_locked_ = false;
  bool monitor_off_ = false;
  bool system_suspended_ = false;
  bool window_occluded_ = false;
  bool surface_visible_ = true;
  ULONGLONG last_display_wake_ms_ = 0;

  // по первому кадру, а не по видимости: при автозапуске в трей окно законно так и не показывается
  bool first_frame_seen_ = false;

  bool show_on_first_frame_ = true;
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
