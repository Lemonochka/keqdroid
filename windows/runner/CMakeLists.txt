cmake_minimum_required(VERSION 3.14)
project(runner LANGUAGES CXX)

# Define the application target. To change its name, change BINARY_NAME in the
# top-level CMakeLists.txt, not the value here, or `flutter run` will no longer
# work.
#
# Any new source files that you add to the application should be added here.
add_executable(${BINARY_NAME} WIN32
  "flutter_window.cpp"
  "deep_link.cpp"
  "tunnel_channel_handler.cpp"
  "windows_core_lifecycle.cpp"
  "windows_menu_theme.cpp"
  "windows_hotkeys.cpp"
  "windows_traffic_stats.cpp"
  "windows_outbound_interface.cpp"
  "windows_process_memory.cpp"
  "windows_screen_capture.cpp"
  "windows_tray.cpp"
  "windows_tun_adapters.cpp"
  "windows_tun_service_client.cpp"
  "proxy_debug_log.cpp"
  "windows_apps_list.cpp"
  "windows_autostart.cpp"
  "window_placement.cpp"
  "main.cpp"
  "utils.cpp"
  "win32_window.cpp"
  "${FLUTTER_MANAGED_DIR}/generated_plugin_registrant.cc"
  "Runner.rc"
  "runner.exe.manifest"
)

# Apply the standard set of build settings. This can be removed for applications
# that need different build settings.
apply_standard_settings(${BINARY_NAME})

# Исходники раннера лежат в UTF-8, а MSVC без этого ключа читает их в кодировке
# системы: русский текст, который видит пользователь, превратился бы в кашу на
# любой не-английской Windows. Только этому таргету — apply_standard_settings
# общая для плагинов, и трогать её ради нас нельзя.
target_compile_options(${BINARY_NAME} PRIVATE "/utf-8")

# Add preprocessor definitions for the build version.
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION=\"${FLUTTER_VERSION}\"")
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION_MAJOR=${FLUTTER_VERSION_MAJOR}")
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION_MINOR=${FLUTTER_VERSION_MINOR}")
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION_PATCH=${FLUTTER_VERSION_PATCH}")
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION_BUILD=${FLUTTER_VERSION_BUILD}")

# Disable Windows macros that collide with C++ standard library functions.
target_compile_definitions(${BINARY_NAME} PRIVATE "NOMINMAX")

# Add dependency libraries and include directories. Add any application-specific
# dependencies here.
target_link_libraries(${BINARY_NAME} PRIVATE flutter flutter_wrapper_app)
# taskschd/ole32/oleaut32 — автозапуск с правами администратора: задачу
# планировщика читаем через COM (windows_autostart.cpp).
target_link_libraries(${BINARY_NAME} PRIVATE "dwmapi.lib" "gdi32.lib" "wtsapi32.lib" "wininet.lib" "winhttp.lib" "gdiplus.lib" "iphlpapi.lib" "shell32.lib" "taskschd.lib" "ole32.lib" "oleaut32.lib" "advapi32.lib" "psapi.lib" "setupapi.lib" "cfgmgr32.lib" "bcrypt.lib")
target_include_directories(${BINARY_NAME} PRIVATE "${CMAKE_SOURCE_DIR}")

# Run the Flutter tool portions of the build. This must not be removed.
add_dependencies(${BINARY_NAME} flutter_assemble)
