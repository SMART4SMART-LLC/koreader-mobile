import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)

    // Storage calls from the Dart side (lib/app_services.dart).
    let storage = FlutterMethodChannel(
      name: "epub_reader/storage",
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )
    storage.setMethodCallHandler { call, result in
      switch call.method {
      case "excludeFromBackup":
        // Downloaded dictionaries can be downloaded again, so they are
        // kept out of the iCloud and computer backups.
        guard let path = call.arguments as? String else {
          result(FlutterError(code: "argument", message: "path expected", details: nil))
          return
        }
        var url = URL(fileURLWithPath: path, isDirectory: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        do {
          try url.setResourceValues(values)
          result(nil)
        } catch {
          result(FlutterError(code: "io", message: error.localizedDescription, details: nil))
        }
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }
}
