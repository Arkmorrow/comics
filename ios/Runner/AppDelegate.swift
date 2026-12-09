import Flutter
import Security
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
    let channel = FlutterMethodChannel(
      name: "comics/copymanga-account",
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )
    channel.setMethodCallHandler(handleAccountKeychain)
  }

  private func handleAccountKeychain(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "comics") + ".copymanga",
      kSecAttrAccount as String: "session"
    ]
    var status: OSStatus
    switch call.method {
    case "read":
      var readQuery = query
      readQuery[kSecReturnData as String] = true
      var item: CFTypeRef?
      status = SecItemCopyMatching(readQuery as CFDictionary, &item)
      if status == errSecItemNotFound { result(nil); return }
      if status == errSecSuccess, let data = item as? Data,
         let token = String(data: data, encoding: .utf8) {
        result(token)
        return
      }
    case "write":
      guard let token = call.arguments as? String, !token.isEmpty else {
        result(FlutterError(code: "invalid_session", message: "会话无效", details: nil))
        return
      }
      let attributes: [String: Any] = [
        kSecValueData as String: Data(token.utf8),
        kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
      ]
      status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
      if status == errSecItemNotFound {
        status = SecItemAdd(query.merging(attributes) { _, new in new } as CFDictionary, nil)
      }
      if status == errSecSuccess { result(nil); return }
    case "delete":
      status = SecItemDelete(query as CFDictionary)
      if status == errSecSuccess || status == errSecItemNotFound { result(nil); return }
    default:
      result(FlutterMethodNotImplemented)
      return
    }
    result(FlutterError(code: "keychain", message: "无法访问系统钥匙串", details: Int(status)))
  }
}
