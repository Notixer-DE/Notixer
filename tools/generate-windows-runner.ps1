$ErrorActionPreference = 'Stop'
$utf8 = [System.Text.UTF8Encoding]::new($false)

function Replace-RunnerText([string] $source, [string] $before, [string] $after) {
    if ($source.Contains($after)) { return $source }
    if (-not $source.Contains($before)) {
        throw "Unexpected Flutter Windows runner template. Missing: $before"
    }
    return $source.Replace($before, $after)
}

Push-Location (Join-Path $PSScriptRoot '..')
try {
    flutter create --platforms=windows --project-name notixer .
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

    # path_provider and flutter_secure_storage use ProductName for existing files.
    $resource = (Resolve-Path 'windows/runner/Runner.rc').Path
    $versionInfo = [IO.File]::ReadAllText($resource)
    $versionInfo = Replace-RunnerText $versionInfo 'VALUE "ProductName", "notixer"' 'VALUE "ProductName", "noter"'
    [IO.File]::WriteAllText($resource, $versionInfo, $utf8)

    $main = (Resolve-Path 'windows/runner/main.cpp').Path
    $entrypoint = [IO.File]::ReadAllText($main)
    $entrypoint = Replace-RunnerText $entrypoint 'window.Create(L"notixer",' 'window.Create(L"Notixer",'
    [IO.File]::WriteAllText($main, $entrypoint, $utf8)

    $header = (Resolve-Path 'windows/runner/flutter_window.h').Path
    $declarations = [IO.File]::ReadAllText($header)
    $declarations = Replace-RunnerText $declarations '#include <flutter/flutter_view_controller.h>' @'
#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
'@
    $declarations = Replace-RunnerText $declarations '  flutter::DartProject project_;' @'
  flutter::DartProject project_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> close_channel_;
  bool close_pending_ = false;
'@
    [IO.File]::WriteAllText($header, $declarations, $utf8)

    $implementation = (Resolve-Path 'windows/runner/flutter_window.cpp').Path
    $source = [IO.File]::ReadAllText($implementation)
    $source = Replace-RunnerText $source '#include <optional>' @'
#include <optional>
#include <flutter/method_result_functions.h>
'@
    $source = Replace-RunnerText $source 'FlutterWindow::FlutterWindow(' @'
namespace {
constexpr UINT kPreparedClose = WM_APP + 0x4E;
}

FlutterWindow::FlutterWindow(
'@
    $source = Replace-RunnerText $source '  RegisterPlugins(flutter_controller_->engine());' @'
  RegisterPlugins(flutter_controller_->engine());
  close_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "de.noter/files",
          &flutter::StandardMethodCodec::GetInstance());
'@
    $source = Replace-RunnerText $source 'void FlutterWindow::OnDestroy() {' @'
void FlutterWindow::OnDestroy() {
  close_channel_.reset();
'@
    $source = Replace-RunnerText $source '  // Give Flutter, including plugins, an opportunity to handle window messages.' @'
  // Ask Dart to save before processing WM_CLOSE. Repeated clicks share the
  // same request. Post the result to the window queue so the messenger remains
  // alive until its response callback returns.
  if (message == WM_CLOSE && close_channel_) {
    if (!close_pending_) {
      close_pending_ = true;
      using flutter::EncodableValue;
      using flutter::MethodResultFunctions;
      const auto cancel = [hwnd]() {
        PostMessage(hwnd, kPreparedClose, FALSE, 0);
      };
      close_channel_->InvokeMethod(
          "prepareClose", nullptr,
          std::make_unique<MethodResultFunctions<EncodableValue>>(
              [hwnd](const EncodableValue* response) {
                const bool* allowed = response ? std::get_if<bool>(response) : nullptr;
                PostMessage(hwnd, kPreparedClose, allowed && *allowed, 0);
              },
              [cancel](const std::string&, const std::string&, const EncodableValue*) {
                cancel();
              },
              cancel));
    }
    return 0;
  }
  if (message == kPreparedClose) {
    close_pending_ = false;
    if (wparam) DestroyWindow(hwnd);
    return 0;
  }

  // Give Flutter, including plugins, an opportunity to handle window messages.
'@
    [IO.File]::WriteAllText($implementation, $source, $utf8)
}
finally {
    Pop-Location
}
