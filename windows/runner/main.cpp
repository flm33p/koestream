#include <algorithm>
#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <flutter_windows.h>
#include <windows.h>

#include "flutter_window.h"
#include "utils.h"

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  const UINT restore_msg = ::RegisterWindowMessageW(kRestoreWindowMessageName);
  HANDLE single_mutex = ::CreateMutexW(nullptr, TRUE, kSingleInstanceMutexName);
  if (single_mutex != nullptr && ::GetLastError() == ERROR_ALREADY_EXISTS) {
    HWND existing =
        ::FindWindowW(L"FLUTTER_RUNNER_WIN32_WINDOW", kWindowTitle);
    if (existing == nullptr) {
      existing = ::FindWindowW(L"FLUTTER_RUNNER_WIN32_WINDOW", L"koestream");
    }
    if (existing != nullptr && restore_msg != 0) {
      ::PostMessageW(existing, restore_msg, 0, 0);
    }
    ::CloseHandle(single_mutex);
    return EXIT_SUCCESS;
  }

  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  flutter::DartProject project(L"data");

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  POINT zero_pt = {0, 0};
  HMONITOR monitor = ::MonitorFromPoint(zero_pt, MONITOR_DEFAULTTOPRIMARY);
  MONITORINFO mi = {};
  mi.cbSize = sizeof(mi);
  int origin_x = 10;
  int origin_y = 10;
  int init_w = 1280;
  int init_h = 720;
  if (::GetMonitorInfoW(monitor, &mi)) {
    UINT dpi = ::FlutterDesktopGetDpiForMonitor(monitor);
    double scale = dpi > 0 ? static_cast<double>(dpi) / 96.0 : 1.0;
    int work_w = static_cast<int>((mi.rcWork.right - mi.rcWork.left) / scale);
    int work_h = static_cast<int>((mi.rcWork.bottom - mi.rcWork.top) / scale);
    int work_left = static_cast<int>(mi.rcWork.left / scale);
    int work_top = static_cast<int>(mi.rcWork.top / scale);
    init_w = (std::min)(1280, (std::max)(640, static_cast<int>(work_w * 0.88)));
    init_h = (std::min)(800, (std::max)(480, static_cast<int>(work_h * 0.88)));
    origin_x = work_left + (std::max)(0, (work_w - init_w) / 2);
    origin_y = work_top + (std::max)(0, (work_h - init_h) / 2);
  }

  Win32Window::Point origin(origin_x, origin_y);
  Win32Window::Size size(init_w, init_h);
  if (!window.Create(kWindowTitle, origin, size)) {
    if (single_mutex != nullptr) {
      ::ReleaseMutex(single_mutex);
      ::CloseHandle(single_mutex);
    }
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  ::CoUninitialize();
  if (single_mutex != nullptr) {
    ::ReleaseMutex(single_mutex);
    ::CloseHandle(single_mutex);
  }
  return EXIT_SUCCESS;
}
