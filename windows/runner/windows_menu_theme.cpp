#include "windows_menu_theme.h"

#include <windows.h>

namespace {

enum class PreferredAppMode { kDefault, kAllowDark, kForceDark, kForceLight };

using SetPreferredAppModeFn = PreferredAppMode(WINAPI*)(PreferredAppMode);
using FlushMenuThemesFn = void(WINAPI*)();

DWORD WindowsBuild() {
  using RtlGetVersionFn = LONG(WINAPI*)(OSVERSIONINFOW*);
  const auto get_version = reinterpret_cast<RtlGetVersionFn>(
      ::GetProcAddress(::GetModuleHandleW(L"ntdll.dll"), "RtlGetVersion"));
  OSVERSIONINFOW info = {};
  info.dwOSVersionInfoSize = sizeof(info);
  return get_version != nullptr && get_version(&info) == 0 ? info.dwBuildNumber
                                                           : 0;
}

bool IsHighContrast() {
  HIGHCONTRASTW contrast = {};
  contrast.cbSize = sizeof(contrast);
  return ::SystemParametersInfoW(SPI_GETHIGHCONTRAST, sizeof(contrast),
                                 &contrast, 0) &&
         (contrast.dwFlags & HCF_HIGHCONTRASTON) != 0;
}

}  // namespace

// системное меню темнеет только через безымянные функции uxtheme, как в Chromium
// (base/win/dark_mode_support.cc) и Notepad++. До 1903 под номером 135 другая функция
void SetPopupMenuDarkMode(bool dark) {
  static const DWORD build = WindowsBuild();
  if (build < 18362) return;
  static const HMODULE uxtheme =
      ::LoadLibraryExW(L"uxtheme.dll", nullptr, LOAD_LIBRARY_SEARCH_SYSTEM32);
  if (uxtheme == nullptr) return;
  static const auto set_mode = reinterpret_cast<SetPreferredAppModeFn>(
      ::GetProcAddress(uxtheme, MAKEINTRESOURCEA(135)));
  static const auto flush = reinterpret_cast<FlushMenuThemesFn>(
      ::GetProcAddress(uxtheme, MAKEINTRESOURCEA(136)));
  if (set_mode == nullptr || flush == nullptr) return;
  set_mode(IsHighContrast() ? PreferredAppMode::kDefault
           : dark           ? PreferredAppMode::kForceDark
                            : PreferredAppMode::kForceLight);
  flush();
}
