import AVFoundation
import AVKit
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
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "VzorPip") {
      let channel = FlutterMethodChannel(name: "vzor/pip", binaryMessenger: registrar.messenger())
      VzorPip.shared.channel = channel
      channel.setMethodCallHandler { call, result in VzorPip.shared.handle(call, result) }
    }
  }
}

/// Picture in picture on the iPhone (see lib/core/pip.dart), as in YouTube: leaving the app while
/// a video plays puts it into the small window by itself. That window shows only Apple's player,
/// so while the app's player plays, an AVPlayer keeps pace with it quietly (sound off, the lowest
/// quality) in a tiny layer of the window, and iOS takes that one along when the app goes. Then it
/// gets the sound and full quality and the app's player waits; back in the app, the window closes
/// and the app's player goes on from where it got to.
final class VzorPip: NSObject, AVPictureInPictureControllerDelegate {
  static let shared = VzorPip()
  var channel: FlutterMethodChannel?

  private var player: AVPlayer?
  private var host: UIView?
  private var pip: AVPictureInPictureController?
  private var statusObservation: NSKeyValueObservation?
  private var possibleObservation: NSKeyValueObservation?
  private var wantPlaying = false
  private var ready = false
  private var pendingSeek: Double?
  private var activeObserver: NSObjectProtocol?
  private static let quietBitRate = 400_000.0

  func handle(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    let a = call.arguments as? [String: Any] ?? [:]
    switch call.method {
    case "arm":
      guard let link = a["url"] as? String else {
        result(FlutterError(code: "args", message: "нет ссылки", details: nil))
        return
      }
      result(arm(
        link: link,
        headers: a["headers"] as? [String: String] ?? [:],
        at: (a["position"] as? NSNumber)?.doubleValue ?? 0,
        playing: a["playing"] as? Bool ?? false))
    case "control":
      if let playing = a["playing"] as? Bool { wantPlaying = playing }
      if let p = (a["position"] as? NSNumber)?.doubleValue { follow(p) }
      applyRate()
      result(nil)
    case "disarm":
      if pip?.isPictureInPictureActive == true { pip?.stopPictureInPicture() }
      teardown()
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func keyWindow() -> UIWindow? {
    let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap { $0.windows }
    return windows.first { $0.isKeyWindow } ?? windows.first
  }

  private func log(_ event: String, _ data: [String: Any] = [:]) {
    var d = data
    d["event"] = event
    channel?.invokeMethod("log", arguments: d)
  }

  /// Gets Apple's player ready with [link] at [at]: nil when it is (or why not).
  private func arm(link: String, headers: [String: String], at: Double, playing: Bool) -> String? {
    teardown()
    guard AVPictureInPictureController.isPictureInPictureSupported() else { return "этот iPhone не умеет окошко" }
    guard let window = keyWindow() else { return "нет окна приложения" }
    guard let url = link.hasPrefix("/") ? URL(fileURLWithPath: link) : URL(string: link) else { return "ссылка не читается" }
    let session = AVAudioSession.sharedInstance()
    // A voice call keeps its own category (the microphone stays on).
    if session.category != .playAndRecord {
      try? session.setCategory(.playback, mode: .moviePlayback)
    }
    try? session.setActive(true)

    let asset = AVURLAsset(url: url, options: headers.isEmpty ? nil : ["AVURLAssetHTTPHeaderFieldsKey": headers])
    let item = AVPlayerItem(asset: asset)
    item.preferredPeakBitRate = Self.quietBitRate
    let player = AVPlayer(playerItem: item)
    player.isMuted = true
    player.preventsDisplaySleepDuringVideoPlayback = false
    // Seen by iOS, not by the eye: a corner of the window under the status bar.
    let view = UIView(frame: CGRect(x: 0, y: 0, width: 2, height: 2))
    view.isUserInteractionEnabled = false
    let layer = AVPlayerLayer(player: player)
    layer.frame = view.bounds
    view.layer.addSublayer(layer)
    window.addSubview(view)
    guard let controller = AVPictureInPictureController(playerLayer: layer) else {
      view.removeFromSuperview()
      return "окошко не создалось"
    }
    controller.delegate = self
    if #available(iOS 14.2, *) {
      controller.canStartPictureInPictureAutomaticallyFromInline = true
    }
    self.player = player
    self.host = view
    self.pip = controller
    self.wantPlaying = playing
    self.ready = false
    self.pendingSeek = at

    statusObservation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
      DispatchQueue.main.async {
        guard let self = self, self.player === player else { return }
        if item.status == .failed {
          self.log("failed", ["error": item.error?.localizedDescription ?? "видео не открылось"])
          self.teardown()
        } else if item.status == .readyToPlay && !self.ready {
          self.ready = true
          self.log("ready")
          if let p = self.pendingSeek { self.pendingSeek = nil; self.follow(p, force: true) }
          self.applyRate()
        }
      }
    }
    possibleObservation = controller.observe(\.isPictureInPicturePossible, options: [.new]) { [weak self] c, _ in
      DispatchQueue.main.async { self?.log("possible", ["value": c.isPictureInPicturePossible]) }
    }
    if activeObserver == nil {
      // Back in the app: the small window goes, the app's own player goes on (as in YouTube).
      activeObserver = NotificationCenter.default.addObserver(
        forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
      ) { [weak self] _ in
        guard let pip = self?.pip, pip.isPictureInPictureActive else { return }
        pip.stopPictureInPicture()
      }
    }
    return nil
  }

  private func follow(_ position: Double, force: Bool = false) {
    guard let player = player else { return }
    guard ready else { pendingSeek = position; return }
    let now = player.currentTime().seconds
    // Small differences are left alone: a jump stutters more than they show.
    if force || !now.isFinite || abs(now - position) > 1.5 {
      player.seek(to: CMTime(seconds: position, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }
  }

  private func applyRate() {
    guard ready, let player = player else { return }
    if wantPlaying { player.play() } else { player.pause() }
  }

  private func teardown() {
    statusObservation?.invalidate()
    possibleObservation?.invalidate()
    statusObservation = nil
    possibleObservation = nil
    player?.pause()
    player = nil
    pip?.delegate = nil
    pip = nil
    host?.removeFromSuperview()
    host = nil
    ready = false
  }

  func pictureInPictureControllerWillStartPictureInPicture(_ controller: AVPictureInPictureController) {
    // Now it is the one seen and heard.
    player?.isMuted = false
    player?.currentItem?.preferredPeakBitRate = 0
    let position = player?.currentTime().seconds ?? 0
    channel?.invokeMethod("started", arguments: ["position": position.isFinite ? position : 0])
  }

  func pictureInPictureController(_ controller: AVPictureInPictureController, failedToStartPictureInPictureWithError error: Error) {
    log("start-failed", ["error": error.localizedDescription])
  }

  func pictureInPictureController(
    _ controller: AVPictureInPictureController,
    restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
  ) {
    completionHandler(true)
  }

  func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
    let position = player?.currentTime().seconds ?? 0
    let playing = (player?.rate ?? 0) > 0
    // Quiet again, ready for the next time the app is left.
    player?.isMuted = true
    player?.currentItem?.preferredPeakBitRate = Self.quietBitRate
    wantPlaying = playing
    channel?.invokeMethod("ended", arguments: ["position": position.isFinite ? position : 0, "playing": playing])
  }
}
