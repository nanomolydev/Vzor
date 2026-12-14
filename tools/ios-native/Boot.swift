import Flutter
import UIKit

/// Started from the library's constructor (boot.c): once the app's Flutter screen is up, the
/// native parts built here (see build.sh) put their channels on its messenger. The app's own
/// AppDelegate does the same in a full build; whichever comes last answers, both the same code.
@_cdecl("vzor_native_boot")
public func vzorNativeBoot() {
  DispatchQueue.main.async {
    var done = false
    func attach() {
      guard !done else { return }
      let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap { $0.windows }
      guard let vc = windows.compactMap({ $0.rootViewController as? FlutterViewController }).first else { return }
      done = true
      let channel = FlutterMethodChannel(name: "vzor/pip", binaryMessenger: vc.binaryMessenger)
      VzorPip.shared.channel = channel
      channel.setMethodCallHandler { call, result in VzorPip.shared.handle(call, result) }
      NSLog("vzor-native: attached")
    }
    for name in [UIScene.didActivateNotification, UIApplication.didBecomeActiveNotification] {
      NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in attach() }
    }
    attach()
  }
}
