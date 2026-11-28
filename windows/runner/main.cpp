#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <flutter_windows.h>
#include <windows.h>

#include <string>
#include <vector>

#include "flutter_window.h"
#include "utils.h"

namespace {

constexpr const wchar_t kMutexName[] = L"FastShare.SingleInstance.Mutex";
constexpr const wchar_t kWindowTitle[] = L"FastShare";

// Om FastShare redan körs: skicka argumenten (t.ex. filer från "Skicka
// till") till den körande appen och avsluta.
bool ForwardToRunningInstance(const std::vector<std::string>& args) {
  HWND existing = nullptr;
  for (int attempt = 0; attempt < 20 && existing == nullptr; ++attempt) {
    existing = ::FindWindowW(FlutterWindow::kWindowClassName, kWindowTitle);
    if (existing == nullptr) {
      ::Sleep(150);
    }
  }
  if (existing == nullptr) {
    return false;
  }
  std::string payload;
  for (const auto& arg : args) {
    if (arg == "--hidden") {
      continue;
    }
    if (!payload.empty()) {
      payload.push_back('\n');
    }
    payload += arg;
  }
  DWORD pid = 0;
  ::GetWindowThreadProcessId(existing, &pid);
  if (pid != 0) {
    ::AllowSetForegroundWindow(pid);
  }
  COPYDATASTRUCT data;
  data.dwData = FlutterWindow::kCopyDataOpenFiles;
  data.cbData = static_cast<DWORD>(payload.size());
  data.lpData = payload.empty() ? nullptr : payload.data();
  DWORD_PTR result = 0;
  ::SendMessageTimeoutW(existing, WM_COPYDATA, 0,
                        reinterpret_cast<LPARAM>(&data), SMTO_ABORTIFHUNG,
                        5000, &result);
  return true;
}

}  // namespace

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();

  // Bara en FastShare åt gången.
  HANDLE mutex = ::CreateMutexW(nullptr, TRUE, kMutexName);
  if (mutex != nullptr && ::GetLastError() == ERROR_ALREADY_EXISTS) {
    if (ForwardToRunningInstance(command_line_arguments)) {
      ::CloseHandle(mutex);
      return EXIT_SUCCESS;
    }
  }

  bool start_hidden = false;
  for (const auto& arg : command_line_arguments) {
    if (arg == "--hidden") {
      start_hidden = true;
    }
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  flutter::DartProject project(L"data");
  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project, start_hidden);

  // Placera fönstret mitt på huvudskärmen.
  const LONG width = 440;
  const LONG height = 700;
  RECT work_area{0, 0, 1280, 720};
  ::SystemParametersInfoW(SPI_GETWORKAREA, 0, &work_area, 0);
  HMONITOR monitor = ::MonitorFromPoint(POINT{0, 0}, MONITOR_DEFAULTTOPRIMARY);
  const double scale = FlutterDesktopGetDpiForMonitor(monitor) / 96.0;
  const LONG area_left = static_cast<LONG>(work_area.left / scale);
  const LONG area_top = static_cast<LONG>(work_area.top / scale);
  const LONG area_width =
      static_cast<LONG>((work_area.right - work_area.left) / scale);
  const LONG area_height =
      static_cast<LONG>((work_area.bottom - work_area.top) / scale);
  const LONG x = area_left + (area_width > width ? (area_width - width) / 2 : 0);
  const LONG y =
      area_top + (area_height > height ? (area_height - height) / 2 : 0);

  Win32Window::Point origin(static_cast<unsigned int>(x),
                            static_cast<unsigned int>(y));
  Win32Window::Size size(static_cast<unsigned int>(width),
                         static_cast<unsigned int>(height));
  if (!window.Create(kWindowTitle, origin, size)) {
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  ::CoUninitialize();
  if (mutex != nullptr) {
    ::ReleaseMutex(mutex);
    ::CloseHandle(mutex);
  }
  return EXIT_SUCCESS;
}
