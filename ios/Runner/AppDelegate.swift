import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate,
  UIDocumentPickerDelegate {
  private var exportResult: FlutterResult?

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    let files = FlutterMethodChannel(
      name: "de.noter/files", binaryMessenger: engineBridge.applicationRegistrar.messenger())
    files.setMethodCallHandler { [weak self] call, result in
      guard call.method == "exportFile" else {
        result(FlutterMethodNotImplemented)
        return
      }
      guard let self, let path = call.arguments as? String else {
        result(FlutterError(code: "invalid_export", message: "Invalid export file.", details: nil))
        return
      }
      self.exportFile(at: path, result: result)
    }
  }

  private func exportFile(at path: String, result: @escaping FlutterResult) {
    guard exportResult == nil,
      let scene = UIApplication.shared.connectedScenes
        .compactMap({ $0 as? UIWindowScene })
        .first(where: { $0.activationState == .foregroundActive }),
      var presenter = scene.windows.first(where: { $0.isKeyWindow })?.rootViewController
    else {
      result(FlutterError(code: "export_busy", message: "The file exporter is unavailable.", details: nil))
      return
    }
    while let presented = presenter.presentedViewController {
      presenter = presented
    }
    let picker = UIDocumentPickerViewController(forExporting: [URL(fileURLWithPath: path)], asCopy: true)
    picker.delegate = self
    exportResult = result
    presenter.present(picker, animated: true)
  }

  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    finishExport(saved: !urls.isEmpty)
  }

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    finishExport(saved: false)
  }

  private func finishExport(saved: Bool) {
    let result = exportResult
    exportResult = nil
    result?(saved)
  }
}
