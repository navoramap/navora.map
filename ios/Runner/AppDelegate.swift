import Flutter
import FirebaseAppCheck
import FirebaseCore
import GoogleMaps
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    guard
      let mapsApiKey = Bundle.main.object(forInfoDictionaryKey: "GMSApiKey") as? String,
      !mapsApiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      !mapsApiKey.contains("$(")
    else {
      fatalError(
        "Google Maps iOS API anahtari bulunamadi veya derleme degiskeni olarak okunamadi. ios/Flutter/Local.xcconfig dosyasinda GOOGLE_MAPS_IOS_API_KEY degiskenini ayarlayin ve iOS buildini temizleyip yeniden calistirin."
      )
    }
    GMSServices.provideAPIKey(mapsApiKey)
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)

    let appCheckDebugChannel = FlutterMethodChannel(
      name: "navora/app_check_debug",
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )
    appCheckDebugChannel.setMethodCallHandler { call, result in
      guard call.method == "getDebugToken" else {
        result(FlutterMethodNotImplemented)
        return
      }

      guard
        let firebaseApp = FirebaseApp.app(),
        let debugProvider = AppCheckDebugProvider(app: firebaseApp)
      else {
        result(
          FlutterError(
            code: "app_check_debug_unavailable",
            message: "Firebase App Check debug provider is unavailable.",
            details: nil
          )
        )
        return
      }

      result(debugProvider.currentDebugToken())
    }
  }
}
