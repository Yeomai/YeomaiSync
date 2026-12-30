#include "flutter_window.h"
#include "mic_output.h"

#include <commctrl.h>
#include <shellapi.h>
#include <flutter/standard_method_codec.h>

#include <optional>
#include <string>
#include <utility>
#include <variant>

#include "flutter/generated_plugin_registrant.h"
#include "utils.h"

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
  RegisterMicOutput(flutter_controller_->engine()->messenger());
  flutter_view_handle_ = flutter_controller_->view()->GetNativeWindow();
  SetChildContent(flutter_view_handle_);
  windows_file_drop_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(),
          "site.yeomai.yeomaiSync/windows_file_drop",
          &flutter::StandardMethodCodec::GetInstance());
  native_paste_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(),
          "site.yeomai.yeomaiSync/native_paste",
          &flutter::StandardMethodCodec::GetInstance());
  native_paste_channel_->SetMethodCallHandler(
      [this](const auto& call, auto result) {
        if (call.method_name() != "setEnabled") {
          result->NotImplemented();
          return;
        }
        const auto* enabled = std::get_if<bool>(call.arguments());
        if (!enabled) {
          result->Error("invalid_argument", "enabled must be a boolean");
          return;
        }
        native_paste_enabled_ = *enabled;
        result->Success();
      });
  DragAcceptFiles(GetHandle(), TRUE);
  DragAcceptFiles(flutter_view_handle_, TRUE);
  SetWindowSubclass(flutter_view_handle_, FlutterViewSubclassProc, 1,
                    reinterpret_cast<DWORD_PTR>(this));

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
  if (flutter_view_handle_) {
    RemoveWindowSubclass(flutter_view_handle_, FlutterViewSubclassProc, 1);
    DragAcceptFiles(flutter_view_handle_, FALSE);
    flutter_view_handle_ = nullptr;
  }
  if (GetHandle()) {
    DragAcceptFiles(GetHandle(), FALSE);
  }
  if (native_paste_channel_) {
    native_paste_channel_->SetMethodCallHandler(nullptr);
  }
  native_paste_channel_.reset();
  windows_file_drop_channel_.reset();
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  if (message == WM_KEYDOWN && ShouldInterceptPaste(wparam)) {
    NotifyNativePaste();
    return 0;
  }

  if (message == WM_DROPFILES) {
    HandleDroppedFiles(wparam);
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

LRESULT CALLBACK FlutterWindow::FlutterViewSubclassProc(
    HWND window, UINT message, WPARAM wparam, LPARAM lparam,
    UINT_PTR subclass_id, DWORD_PTR ref_data) noexcept {
  auto* self = reinterpret_cast<FlutterWindow*>(ref_data);
  if (self && message == WM_KEYDOWN && self->ShouldInterceptPaste(wparam)) {
    self->NotifyNativePaste();
    return 0;
  }
  if (message == WM_DROPFILES) {
    if (self) {
      self->HandleDroppedFiles(wparam);
    } else {
      DragFinish(reinterpret_cast<HDROP>(wparam));
    }
    return 0;
  }
  return DefSubclassProc(window, message, wparam, lparam);
}

bool FlutterWindow::ShouldInterceptPaste(WPARAM wparam) const {
  if (!native_paste_enabled_ || wparam != 'V') return false;
  const auto held = [](int key) { return (GetKeyState(key) & 0x8000) != 0; };
  return held(VK_CONTROL) && !held(VK_SHIFT) && !held(VK_MENU);
}

void FlutterWindow::NotifyNativePaste() {
  if (native_paste_channel_) {
    native_paste_channel_->InvokeMethod("paste", nullptr);
  }
}

void FlutterWindow::HandleDroppedFiles(WPARAM wparam) {
  const auto drop = reinterpret_cast<HDROP>(wparam);
  if (!drop) return;

  const UINT count = DragQueryFileW(drop, 0xFFFFFFFF, nullptr, 0);
  flutter::EncodableList paths;
  for (UINT index = 0; index < count; ++index) {
    const UINT length = DragQueryFileW(drop, index, nullptr, 0);
    if (length == 0) continue;
    std::wstring path(length + 1, L'\0');
    const UINT copied =
        DragQueryFileW(drop, index, path.data(), length + 1);
    path.resize(copied);
    paths.emplace_back(Utf8FromUtf16(path.c_str()));
  }
  DragFinish(drop);

  if (count > 0) {
    OutputDebugStringW(
        (L"YeomaiSync received " + std::to_wstring(count) +
         L" dropped file(s).\n")
            .c_str());
  }
  if (!paths.empty() && windows_file_drop_channel_) {
    windows_file_drop_channel_->InvokeMethod(
        "filesDropped",
        std::make_unique<flutter::EncodableValue>(std::move(paths)));
  }
}
