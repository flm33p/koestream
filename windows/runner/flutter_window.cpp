#include "flutter_window.h"

#include <optional>
#include <mutex>
#include <string>
#include <vector>
#include <flutter_windows.h>
#include <windows.h>
#include <shellapi.h>

#include "flutter/generated_plugin_registrant.h"

namespace {
std::mutex g_drop_mutex;
std::string g_pending_dropped_files_utf8;
WNDPROC g_orig_child_wndproc = nullptr;
UINT g_restore_window_msg = ::RegisterWindowMessageW(kRestoreWindowMessageName);
HWND g_main_hwnd = nullptr;

bool QueryPrimaryWorkAreaLogical(int32_t* out_w, int32_t* out_h) {
  HMONITOR monitor = g_main_hwnd != nullptr
                         ? ::MonitorFromWindow(g_main_hwnd, MONITOR_DEFAULTTOPRIMARY)
                         : ::MonitorFromPoint(POINT{0, 0}, MONITOR_DEFAULTTOPRIMARY);
  MONITORINFO mi = {};
  mi.cbSize = sizeof(mi);
  if (!::GetMonitorInfoW(monitor, &mi)) {
    return false;
  }
  UINT dpi = ::FlutterDesktopGetDpiForMonitor(monitor);
  double scale = dpi > 0 ? static_cast<double>(dpi) / 96.0 : 1.0;
  if (out_w != nullptr) {
    *out_w = static_cast<int32_t>((mi.rcWork.right - mi.rcWork.left) / scale);
  }
  if (out_h != nullptr) {
    *out_h = static_cast<int32_t>((mi.rcWork.bottom - mi.rcWork.top) / scale);
  }
  return true;
}

std::string WideToUtf8(const std::wstring& wide) {
  if (wide.empty()) return std::string();
  int size_needed = WideCharToMultiByte(
      CP_UTF8, 0, wide.data(), (int)wide.size(), nullptr, 0, nullptr, nullptr);
  if (size_needed <= 0) return std::string();
  std::string result(size_needed, 0);
  WideCharToMultiByte(
      CP_UTF8, 0, wide.data(), (int)wide.size(), &result[0], size_needed, nullptr, nullptr);
  return result;
}

void HandleWin32DropFiles(HDROP hdrop) {
  UINT count = DragQueryFileW(hdrop, 0xFFFFFFFF, nullptr, 0);
  if (count > 0) {
    std::lock_guard<std::mutex> lock(g_drop_mutex);
    for (UINT i = 0; i < count; ++i) {
      UINT len = DragQueryFileW(hdrop, i, nullptr, 0);
      if (len > 0) {
        std::wstring path(len + 1, L'\0');
        DragQueryFileW(hdrop, i, &path[0], len + 1);
        path.resize(len);
        std::string utf8 = WideToUtf8(path);
        if (!utf8.empty()) {
          if (!g_pending_dropped_files_utf8.empty()) {
            g_pending_dropped_files_utf8.push_back('\n');
          }
          g_pending_dropped_files_utf8.append(utf8);
        }
      }
    }
  }
  DragFinish(hdrop);
}

LRESULT CALLBACK ChildDropWndProc(HWND hwnd, UINT msg, WPARAM wparam, LPARAM lparam) {
  if (msg == WM_DROPFILES) {
    HandleWin32DropFiles(reinterpret_cast<HDROP>(wparam));
    return 0;
  }
  if (g_orig_child_wndproc) {
    return CallWindowProcW(g_orig_child_wndproc, hwnd, msg, wparam, lparam);
  }
  return DefWindowProcW(hwnd, msg, wparam, lparam);
}
}  // namespace

extern "C" __declspec(dllexport) const uint8_t* koestream_get_dropped_files_ptr() {
  std::lock_guard<std::mutex> lock(g_drop_mutex);
  if (g_pending_dropped_files_utf8.empty()) return nullptr;
  return reinterpret_cast<const uint8_t*>(g_pending_dropped_files_utf8.data());
}

extern "C" __declspec(dllexport) int32_t koestream_get_dropped_files_len() {
  std::lock_guard<std::mutex> lock(g_drop_mutex);
  return static_cast<int32_t>(g_pending_dropped_files_utf8.size());
}

extern "C" __declspec(dllexport) void koestream_clear_dropped_files() {
  std::lock_guard<std::mutex> lock(g_drop_mutex);
  g_pending_dropped_files_utf8.clear();
}

extern "C" __declspec(dllexport) int32_t koestream_get_work_area_width() {
  int32_t w = 0;
  int32_t h = 0;
  return QueryPrimaryWorkAreaLogical(&w, &h) ? w : 0;
}

extern "C" __declspec(dllexport) int32_t koestream_get_work_area_height() {
  int32_t w = 0;
  int32_t h = 0;
  return QueryPrimaryWorkAreaLogical(&w, &h) ? h : 0;
}

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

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
  HWND child_hwnd = flutter_controller_->view()->GetNativeWindow();
  SetChildContent(child_hwnd);

  g_main_hwnd = GetHandle();
  // Enable native Win32 file & folder drag-and-drop on both top-level and child HWND
  DragAcceptFiles(GetHandle(), TRUE);
  if (child_hwnd) {
    DragAcceptFiles(child_hwnd, TRUE);
    g_orig_child_wndproc = reinterpret_cast<WNDPROC>(
        SetWindowLongPtrW(child_hwnd, GWLP_WNDPROC, reinterpret_cast<LONG_PTR>(ChildDropWndProc)));
  }

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  g_main_hwnd = nullptr;
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  if (g_restore_window_msg != 0 && message == g_restore_window_msg) {
    if (!::IsWindowVisible(hwnd)) {
      ::ShowWindow(hwnd, SW_SHOW);
    }
    if (::IsIconic(hwnd)) {
      ::ShowWindow(hwnd, SW_RESTORE);
    }
    ::SetForegroundWindow(hwnd);
    return 0;
  }

  if (message == WM_DROPFILES) {
    HandleWin32DropFiles(reinterpret_cast<HDROP>(wparam));
    return 0;
  }

  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
