import Flutter
import UIKit
import UniformTypeIdentifiers

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private static let channelName = "booking_agent/picker"

  /// Strong reference: UIDocumentPickerViewController's delegate is unowned,
  /// so we must keep our handler alive until the picker reports back.
  private var pickerHandler: PickerHandler?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)

    guard let registrar = engineBridge.pluginRegistry
      .registrar(forPlugin: "BookingAgentPickerBridge") else {
      return
    }
    let channel = FlutterMethodChannel(
      name: AppDelegate.channelName,
      binaryMessenger: registrar.messenger()
    )
    channel.setMethodCallHandler {
      [weak self] (call: FlutterMethodCall, result: @escaping FlutterResult) in
      switch call.method {
      case "pickGGUF":
        self?.handlePickGGUF(result: result)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private func handlePickGGUF(result: @escaping FlutterResult) {
    let handler = PickerHandler { [weak self] path, error in
      // Release strong ref once the picker has reported back.
      self?.pickerHandler = nil
      if let error = error {
        result(FlutterError(
          code: error.code,
          message: error.message,
          details: nil
        ))
      } else {
        result(path)
      }
    }
    self.pickerHandler = handler
    handler.present()
  }
}

/// Minimal wrapper around UIDocumentPickerViewController that:
///   1. Lets the user pick any file (we filter for *.gguf in Dart).
///   2. Copies the picked file into the app's Documents directory.
///   3. Reports back the new path or an error.
class PickerHandler: NSObject, UIDocumentPickerDelegate {
  struct PickError {
    let code: String
    let message: String
  }

  /// Called once with either a path or an error. Cancellation is reported as
  /// path = nil with no error.
  private let completion: (String?, PickError?) -> Void
  private var didReport = false

  init(completion: @escaping (String?, PickError?) -> Void) {
    self.completion = completion
    super.init()
  }

  func present() {
    DispatchQueue.main.async {
      let types: [UTType]
      // Custom .gguf type isn't registered on iOS, so we accept any data file
      // and rely on the Dart side to validate the extension.
      types = [.data, .item]

      let picker = UIDocumentPickerViewController(forOpeningContentTypes: types)
      picker.delegate = self
      picker.allowsMultipleSelection = false
      picker.shouldShowFileExtensions = true

      guard let rootVC = self.findRootViewController() else {
        self.report(path: nil, error: PickError(
          code: "NO_ROOT_VC",
          message: "Could not find a root view controller to present the picker."
        ))
        return
      }
      rootVC.present(picker, animated: true)
    }
  }

  private func findRootViewController() -> UIViewController? {
    let scene = UIApplication.shared.connectedScenes
      .first { $0.activationState == .foregroundActive } as? UIWindowScene
    let rootVC = scene?.windows.first(where: { $0.isKeyWindow })?.rootViewController
    // Walk presented chain — if a dialog is open, present from the topmost.
    var top = rootVC
    while let presented = top?.presentedViewController {
      top = presented
    }
    return top
  }

  // MARK: UIDocumentPickerDelegate

  func documentPicker(
    _ controller: UIDocumentPickerViewController,
    didPickDocumentsAt urls: [URL]
  ) {
    guard let url = urls.first else {
      report(path: nil, error: nil)
      return
    }

    // Picking from outside the app sandbox requires security-scoped access.
    let accessing = url.startAccessingSecurityScopedResource()
    defer {
      if accessing { url.stopAccessingSecurityScopedResource() }
    }

    do {
      let docs = FileManager.default.urls(
        for: .documentDirectory, in: .userDomainMask
      ).first!
      let dest = docs.appendingPathComponent(url.lastPathComponent)

      // Overwrite any prior copy with the same name.
      if FileManager.default.fileExists(atPath: dest.path) {
        try FileManager.default.removeItem(at: dest)
      }
      try FileManager.default.copyItem(at: url, to: dest)
      report(path: dest.path, error: nil)
    } catch {
      report(path: nil, error: PickError(
        code: "COPY_FAILED",
        message: "Failed to copy picked file: \(error.localizedDescription)"
      ))
    }
  }

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    report(path: nil, error: nil)
  }

  // MARK: helpers

  private func report(path: String?, error: PickError?) {
    guard !didReport else { return }
    didReport = true
    completion(path, error)
  }
}
