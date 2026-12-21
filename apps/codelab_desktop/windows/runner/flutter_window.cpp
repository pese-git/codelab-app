#include "flutter_window.h"

#include <optional>

#ifdef _DEBUG
#include <flutter/standard_method_codec.h>
#endif

#include "flutter/generated_plugin_registrant.h"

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
#ifdef _DEBUG
  RegisterE2eWindowChannel();
#endif
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

#ifdef _DEBUG
// Канал, которым e2e-тесты задают настоящий размер окна.
//
// Почему: тестам нужна широкая раскладка (сайдбар и док колонками), а подмена
// `physicalSize` вида в Dart расходится с поверхностью окна. Окно по умолчанию
// мало и относится к классу `narrow`, где сайдбар уходит в выдвижное меню.
//
// Для чего: `integration_test/flutter_test_config.dart` перед каждым тестом
// вызывает `setContentSize` с логическим размером; окно меняет размер, а
// Flutter получает новые метрики обычным путём. Это Windows-пара реализации
// `macos/Runner/MainFlutterWindow.swift`.
//
// Как использовать: только debug-сборка (`_DEBUG`); в release канала нет.
// Аргументы — `{"width": double, "height": double}` в логических пикселях
// (размер клиентской области); иначе `NotImplemented`. Логические пиксели
// пересчитываются в физические по DPI окна, как делает Flutter.
void FlutterWindow::RegisterE2eWindowChannel() {
  e2e_window_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "codelab/e2e_window",
          &flutter::StandardMethodCodec::GetInstance());
  e2e_window_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        const auto* args =
            std::get_if<flutter::EncodableMap>(call.arguments());
        if (call.method_name() != "setContentSize" || args == nullptr) {
          result->NotImplemented();
          return;
        }
        const auto width_it = args->find(flutter::EncodableValue("width"));
        const auto height_it = args->find(flutter::EncodableValue("height"));
        if (width_it == args->end() || height_it == args->end()) {
          result->NotImplemented();
          return;
        }
        const double* width = std::get_if<double>(&width_it->second);
        const double* height = std::get_if<double>(&height_it->second);
        if (width == nullptr || height == nullptr) {
          result->NotImplemented();
          return;
        }

        const HWND hwnd = GetHandle();
        const UINT dpi = GetDpiForWindow(hwnd);
        const double scale = dpi / 96.0;
        RECT rect = {0, 0, static_cast<LONG>(*width * scale),
                     static_cast<LONG>(*height * scale)};
        // Из размера клиентской области — в размер окна с рамкой и заголовком.
        AdjustWindowRectExForDpi(&rect, GetWindowLong(hwnd, GWL_STYLE), FALSE,
                                 GetWindowLong(hwnd, GWL_EXSTYLE), dpi);
        SetWindowPos(hwnd, nullptr, 0, 0, rect.right - rect.left,
                     rect.bottom - rect.top,
                     SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE);
        result->Success();
      });
}
#endif

void FlutterWindow::OnDestroy() {
#ifdef _DEBUG
  e2e_window_channel_ = nullptr;
#endif
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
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
