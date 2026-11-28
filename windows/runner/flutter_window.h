#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/encodable_value.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>
#include <windows.h>
#include <shellapi.h>

#include <memory>
#include <string>
#include <vector>

#include "win32_window.h"

// Fönstret som visar Flutter-appen. Hanterar också ikonen i
// aktivitetsfältet (system tray), notiser och att appen bara körs en gång.
class FlutterWindow : public Win32Window {
 public:
  static constexpr const wchar_t kWindowClassName[] =
      L"FLUTTER_RUNNER_WIN32_WINDOW";
  static constexpr ULONG_PTR kCopyDataOpenFiles = 0xF5A7;

  FlutterWindow(const flutter::DartProject& project, bool start_hidden);
  virtual ~FlutterWindow();

 protected:
  // Win32Window:
  bool OnCreate() override;
  void OnDestroy() override;
  LRESULT MessageHandler(HWND window, UINT const message, WPARAM const wparam,
                         LPARAM const lparam) noexcept override;

 private:
  struct TrayMenuItem {
    int id;
    std::wstring label;
    bool checked;
    bool separator;
  };

  void HandleMethodCall(
      const flutter::MethodCall<flutter::EncodableValue>& call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);
  void AddTrayIcon();
  void RemoveTrayIcon();
  void ShowTrayMenu();
  void ShowNotification(const std::wstring& title, const std::wstring& body);
  void ShowAndFocus();
  void HideWindow();
  void SendToDart(const std::string& method,
                  std::unique_ptr<flutter::EncodableValue> args = nullptr);
  bool SetAutostart(bool enabled);
  bool GetAutostart();
  void SetCaptionColor(int argb, bool dark);

  flutter::DartProject project_;
  bool start_hidden_;
  bool quitting_ = false;
  bool tray_added_ = false;
  UINT taskbar_created_message_ = 0;
  NOTIFYICONDATAW tray_data_{};
  std::vector<TrayMenuItem> tray_menu_;
  std::vector<std::string> pending_files_;
  bool dart_ready_ = false;

  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel_;
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
