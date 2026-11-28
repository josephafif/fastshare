#include "flutter_window.h"

#include <dwmapi.h>
#include <flutter/standard_method_codec.h>
#include <flutter_windows.h>

#include <optional>
#include <sstream>

#include "flutter/generated_plugin_registrant.h"
#include "resource.h"

namespace {

constexpr UINT kTrayCallbackMessage = WM_APP + 1;
constexpr UINT kTrayIconId = 1;
constexpr const wchar_t kRunKey[] =
    L"Software\\Microsoft\\Windows\\CurrentVersion\\Run";
constexpr const wchar_t kRunValue[] = L"FastShare";

#ifndef DWMWA_USE_IMMERSIVE_DARK_MODE
#define DWMWA_USE_IMMERSIVE_DARK_MODE 20
#endif
#ifndef DWMWA_BORDER_COLOR
#define DWMWA_BORDER_COLOR 34
#endif
#ifndef DWMWA_CAPTION_COLOR
#define DWMWA_CAPTION_COLOR 35
#endif

std::wstring Utf16FromUtf8(const std::string& utf8) {
  if (utf8.empty()) {
    return std::wstring();
  }
  int length = ::MultiByteToWideChar(CP_UTF8, 0, utf8.data(),
                                     static_cast<int>(utf8.size()), nullptr, 0);
  if (length <= 0) {
    return std::wstring();
  }
  std::wstring result(length, L'\0');
  ::MultiByteToWideChar(CP_UTF8, 0, utf8.data(), static_cast<int>(utf8.size()),
                        result.data(), length);
  return result;
}

const flutter::EncodableValue* FindArg(const flutter::EncodableMap& map,
                                       const char* key) {
  auto it = map.find(flutter::EncodableValue(key));
  if (it == map.end()) {
    return nullptr;
  }
  return &it->second;
}

std::string GetString(const flutter::EncodableMap& map, const char* key) {
  const auto* value = FindArg(map, key);
  if (value == nullptr) {
    return std::string();
  }
  if (const auto* s = std::get_if<std::string>(value)) {
    return *s;
  }
  return std::string();
}

bool GetBool(const flutter::EncodableMap& map, const char* key) {
  const auto* value = FindArg(map, key);
  if (value == nullptr) {
    return false;
  }
  if (const auto* b = std::get_if<bool>(value)) {
    return *b;
  }
  return false;
}

int64_t GetInt(const flutter::EncodableMap& map, const char* key) {
  const auto* value = FindArg(map, key);
  if (value == nullptr) {
    return 0;
  }
  if (const auto* i = std::get_if<int32_t>(value)) {
    return *i;
  }
  if (const auto* l = std::get_if<int64_t>(value)) {
    return *l;
  }
  return 0;
}

}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project,
                             bool start_hidden)
    : project_(project), start_hidden_(start_hidden) {}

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

  channel_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      flutter_controller_->engine()->messenger(), "fastshare/windows",
      &flutter::StandardMethodCodec::GetInstance());
  channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) { HandleMethodCall(call, std::move(result)); });

  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  // Vid start med --hidden (autostart) visas bara ikonen i aktivitetsfältet.
  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    if (!start_hidden_) {
      this->Show();
    }
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  taskbar_created_message_ = ::RegisterWindowMessageW(L"TaskbarCreated");
  AddTrayIcon();

  return true;
}

void FlutterWindow::OnDestroy() {
  RemoveTrayIcon();
  channel_ = nullptr;
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

void FlutterWindow::AddTrayIcon() {
  HWND hwnd = GetHandle();
  if (hwnd == nullptr || tray_added_) {
    return;
  }
  HINSTANCE instance = ::GetModuleHandle(nullptr);
  tray_data_ = {};
  tray_data_.cbSize = sizeof(NOTIFYICONDATAW);
  tray_data_.hWnd = hwnd;
  tray_data_.uID = kTrayIconId;
  tray_data_.uFlags = NIF_ICON | NIF_MESSAGE | NIF_TIP | NIF_SHOWTIP;
  tray_data_.uCallbackMessage = kTrayCallbackMessage;
  tray_data_.hIcon = static_cast<HICON>(::LoadImageW(
      instance, MAKEINTRESOURCEW(IDI_APP_ICON), IMAGE_ICON,
      ::GetSystemMetrics(SM_CXSMICON), ::GetSystemMetrics(SM_CYSMICON),
      LR_DEFAULTCOLOR));
  wcscpy_s(tray_data_.szTip, L"FastShare");
  if (::Shell_NotifyIconW(NIM_ADD, &tray_data_)) {
    tray_data_.uVersion = NOTIFYICON_VERSION_4;
    ::Shell_NotifyIconW(NIM_SETVERSION, &tray_data_);
    tray_added_ = true;
  }
}

void FlutterWindow::RemoveTrayIcon() {
  if (!tray_added_) {
    return;
  }
  ::Shell_NotifyIconW(NIM_DELETE, &tray_data_);
  tray_added_ = false;
}

void FlutterWindow::ShowTrayMenu() {
  HWND hwnd = GetHandle();
  HMENU menu = ::CreatePopupMenu();
  if (menu == nullptr) {
    return;
  }
  if (tray_menu_.empty()) {
    ::AppendMenuW(menu, MF_STRING, 1, L"Öppna FastShare");
    ::AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
    ::AppendMenuW(menu, MF_STRING, 99, L"Avsluta");
  }
  for (const auto& item : tray_menu_) {
    if (item.separator) {
      ::AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
    } else {
      ::AppendMenuW(menu, MF_STRING | (item.checked ? MF_CHECKED : 0),
                    static_cast<UINT_PTR>(item.id), item.label.c_str());
    }
  }
  POINT cursor;
  ::GetCursorPos(&cursor);
  // Krävs för att menyn ska stängas när man klickar utanför den.
  ::SetForegroundWindow(hwnd);
  UINT flags = TPM_RETURNCMD | TPM_NONOTIFY | TPM_RIGHTBUTTON;
  flags |= ::GetSystemMetrics(SM_MENUDROPALIGNMENT) ? TPM_RIGHTALIGN
                                                     : TPM_LEFTALIGN;
  int command =
      ::TrackPopupMenuEx(menu, flags, cursor.x, cursor.y, hwnd, nullptr);
  ::PostMessage(hwnd, WM_NULL, 0, 0);
  ::DestroyMenu(menu);
  if (command == 0) {
    return;
  }
  if (tray_menu_.empty()) {
    if (command == 1) {
      ShowAndFocus();
    } else if (command == 99) {
      quitting_ = true;
      ::PostMessage(hwnd, WM_CLOSE, 0, 0);
    }
    return;
  }
  SendToDart("trayMenu", std::make_unique<flutter::EncodableValue>(command));
}

void FlutterWindow::ShowNotification(const std::wstring& title,
                                     const std::wstring& body) {
  if (!tray_added_) {
    AddTrayIcon();
  }
  NOTIFYICONDATAW data = tray_data_;
  data.uFlags = NIF_INFO;
  wcsncpy_s(data.szInfoTitle, title.c_str(), _TRUNCATE);
  wcsncpy_s(data.szInfo, body.c_str(), _TRUNCATE);
  data.dwInfoFlags = NIIF_USER | NIIF_LARGE_ICON;
  data.hBalloonIcon = static_cast<HICON>(::LoadImageW(
      ::GetModuleHandle(nullptr), MAKEINTRESOURCEW(IDI_APP_ICON), IMAGE_ICON,
      ::GetSystemMetrics(SM_CXICON), ::GetSystemMetrics(SM_CYICON),
      LR_DEFAULTCOLOR));
  ::Shell_NotifyIconW(NIM_MODIFY, &data);
}

void FlutterWindow::ShowAndFocus() {
  HWND hwnd = GetHandle();
  if (hwnd == nullptr) {
    return;
  }
  if (::IsIconic(hwnd)) {
    ::ShowWindow(hwnd, SW_RESTORE);
  } else {
    ::ShowWindow(hwnd, SW_SHOW);
  }
  ::SetForegroundWindow(hwnd);
  SendToDart("windowVisibility", std::make_unique<flutter::EncodableValue>(true));
}

void FlutterWindow::HideWindow() {
  HWND hwnd = GetHandle();
  if (hwnd == nullptr) {
    return;
  }
  ::ShowWindow(hwnd, SW_HIDE);
  SendToDart("windowVisibility",
             std::make_unique<flutter::EncodableValue>(false));
}

void FlutterWindow::SendToDart(const std::string& method,
                               std::unique_ptr<flutter::EncodableValue> args) {
  if (channel_) {
    channel_->InvokeMethod(method, std::move(args));
  }
}

bool FlutterWindow::SetAutostart(bool enabled) {
  HKEY key = nullptr;
  if (::RegOpenKeyExW(HKEY_CURRENT_USER, kRunKey, 0, KEY_SET_VALUE, &key) !=
      ERROR_SUCCESS) {
    return false;
  }
  LSTATUS status;
  if (enabled) {
    wchar_t path[MAX_PATH * 2];
    DWORD length = ::GetModuleFileNameW(nullptr, path, MAX_PATH * 2);
    std::wstring value =
        L"\"" + std::wstring(path, length) + L"\" --hidden";
    status = ::RegSetValueExW(
        key, kRunValue, 0, REG_SZ, reinterpret_cast<const BYTE*>(value.c_str()),
        static_cast<DWORD>((value.size() + 1) * sizeof(wchar_t)));
  } else {
    status = ::RegDeleteValueW(key, kRunValue);
    if (status == ERROR_FILE_NOT_FOUND) {
      status = ERROR_SUCCESS;
    }
  }
  ::RegCloseKey(key);
  return status == ERROR_SUCCESS;
}

bool FlutterWindow::GetAutostart() {
  DWORD size = 0;
  return ::RegGetValueW(HKEY_CURRENT_USER, kRunKey, kRunValue, RRF_RT_REG_SZ,
                        nullptr, nullptr, &size) == ERROR_SUCCESS;
}

void FlutterWindow::SetCaptionColor(int argb, bool dark) {
  HWND hwnd = GetHandle();
  if (hwnd == nullptr) {
    return;
  }
  BOOL dark_mode = dark ? TRUE : FALSE;
  ::DwmSetWindowAttribute(hwnd, DWMWA_USE_IMMERSIVE_DARK_MODE, &dark_mode,
                          sizeof(dark_mode));
  COLORREF color = RGB((argb >> 16) & 0xFF, (argb >> 8) & 0xFF, argb & 0xFF);
  ::DwmSetWindowAttribute(hwnd, DWMWA_CAPTION_COLOR, &color, sizeof(color));
  ::DwmSetWindowAttribute(hwnd, DWMWA_BORDER_COLOR, &color, sizeof(color));
}

void FlutterWindow::HandleMethodCall(
    const flutter::MethodCall<flutter::EncodableValue>& call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  const std::string& method = call.method_name();
  const auto* map = std::get_if<flutter::EncodableMap>(call.arguments());
  static const flutter::EncodableMap kEmpty;
  const flutter::EncodableMap& args = map != nullptr ? *map : kEmpty;

  if (method == "ready") {
    dart_ready_ = true;
    flutter::EncodableList files;
    for (const auto& f : pending_files_) {
      files.push_back(flutter::EncodableValue(f));
    }
    pending_files_.clear();
    result->Success(flutter::EncodableValue(files));
  } else if (method == "show") {
    ShowAndFocus();
    result->Success();
  } else if (method == "hide") {
    HideWindow();
    result->Success();
  } else if (method == "quit") {
    quitting_ = true;
    ::PostMessage(GetHandle(), WM_CLOSE, 0, 0);
    result->Success();
  } else if (method == "isVisible") {
    result->Success(flutter::EncodableValue(
        static_cast<bool>(::IsWindowVisible(GetHandle()) &&
                          !::IsIconic(GetHandle()))));
  } else if (method == "setTrayMenu") {
    tray_menu_.clear();
    const auto* items = FindArg(args, "items");
    if (items != nullptr) {
      if (const auto* list = std::get_if<flutter::EncodableList>(items)) {
        for (const auto& entry : *list) {
          const auto* item = std::get_if<flutter::EncodableMap>(&entry);
          if (item == nullptr) {
            continue;
          }
          TrayMenuItem menu_item;
          menu_item.id = static_cast<int>(GetInt(*item, "id"));
          menu_item.label = Utf16FromUtf8(GetString(*item, "label"));
          menu_item.checked = GetBool(*item, "checked");
          menu_item.separator = GetBool(*item, "separator");
          tray_menu_.push_back(menu_item);
        }
      }
    }
    result->Success();
  } else if (method == "setTrayTooltip") {
    std::wstring tip = Utf16FromUtf8(GetString(args, "text"));
    if (tray_added_) {
      NOTIFYICONDATAW data = tray_data_;
      data.uFlags = NIF_TIP | NIF_SHOWTIP;
      wcsncpy_s(data.szTip, tip.c_str(), _TRUNCATE);
      ::Shell_NotifyIconW(NIM_MODIFY, &data);
    }
    result->Success();
  } else if (method == "notify") {
    ShowNotification(Utf16FromUtf8(GetString(args, "title")),
                     Utf16FromUtf8(GetString(args, "body")));
    result->Success();
  } else if (method == "setAutostart") {
    result->Success(
        flutter::EncodableValue(SetAutostart(GetBool(args, "enabled"))));
  } else if (method == "getAutostart") {
    result->Success(flutter::EncodableValue(GetAutostart()));
  } else if (method == "setCaptionColor") {
    SetCaptionColor(static_cast<int>(GetInt(args, "color")),
                    GetBool(args, "dark"));
    result->Success();
  } else if (method == "flash") {
    FLASHWINFO info{};
    info.cbSize = sizeof(FLASHWINFO);
    info.hwnd = GetHandle();
    info.dwFlags = FLASHW_ALL | FLASHW_TIMERNOFG;
    info.uCount = 3;
    ::FlashWindowEx(&info);
    result->Success();
  } else {
    result->NotImplemented();
  }
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  if (taskbar_created_message_ != 0 && message == taskbar_created_message_) {
    // Utforskaren startades om: lägg tillbaka ikonen.
    tray_added_ = false;
    AddTrayIcon();
    return 0;
  }

  switch (message) {
    case kTrayCallbackMessage: {
      const UINT event = LOWORD(lparam);
      switch (event) {
        case NIN_SELECT:
        case NIN_KEYSELECT:
        case WM_LBUTTONUP:
          ShowAndFocus();
          SendToDart("trayClick");
          break;
        case WM_CONTEXTMENU:
        case WM_RBUTTONUP:
          ShowTrayMenu();
          break;
        case NIN_BALLOONUSERCLICK:
          ShowAndFocus();
          SendToDart("notificationClick");
          break;
        default:
          break;
      }
      return 0;
    }
    case WM_COPYDATA: {
      const auto* data = reinterpret_cast<const COPYDATASTRUCT*>(lparam);
      if (data != nullptr && data->dwData == kCopyDataOpenFiles) {
        std::vector<std::string> files;
        if (data->lpData != nullptr && data->cbData > 0) {
          std::string payload(static_cast<const char*>(data->lpData),
                              data->cbData);
          std::stringstream stream(payload);
          std::string line;
          while (std::getline(stream, line, '\n')) {
            if (!line.empty()) {
              files.push_back(line);
            }
          }
        }
        ShowAndFocus();
        if (dart_ready_) {
          flutter::EncodableList list;
          for (const auto& f : files) {
            list.push_back(flutter::EncodableValue(f));
          }
          SendToDart("openFiles",
                     std::make_unique<flutter::EncodableValue>(list));
        } else {
          pending_files_.insert(pending_files_.end(), files.begin(),
                                files.end());
        }
        return TRUE;
      }
      break;
    }
    case WM_CLOSE:
      // Krysset stänger bara fönstret; appen fortsätter i bakgrunden.
      if (!quitting_) {
        HideWindow();
        return 0;
      }
      break;
    case WM_ENDSESSION:
      // Windows stängs av, eller installationsprogrammet vill uppdatera.
      if (wparam) {
        quitting_ = true;
        ::PostMessage(hwnd, WM_CLOSE, 0, 0);
      }
      return 0;
    case WM_GETMINMAXINFO: {
      auto* info = reinterpret_cast<MINMAXINFO*>(lparam);
      const UINT dpi = FlutterDesktopGetDpiForHWND(hwnd);
      info->ptMinTrackSize.x = ::MulDiv(360, dpi, 96);
      info->ptMinTrackSize.y = ::MulDiv(500, dpi, 96);
      return 0;
    }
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
