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

/// Picture in picture on the iPhone (see lib/core/pip.dart). Its small window shows only Apple's
/// player, so the video (the same link, from the same second) is opened in an AVPlayer whose layer
/// sits unseen in the window, and that goes into the small window. When it closes, the app is told
/// where it got to.
final class VzorPip: NSObject, AVPictureInPictureControllerDelegate {
  static let shared = VzorPip()
  var channel: FlutterMethodChannel?

  private var player: AVPlayer?
  private var host: UIView?
  private var pip: AVPictureInPictureController?
  private var statusObservation: NSKeyValueObservation?
  private var possibleObservation: NSKeyValueObservation?
  private var pending: FlutterResult?
  private var seeked = false
  private var playWhenUp = true

  func handle(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    switch call.method {
    case "start":
      guard let a = call.arguments as? [String: Any], let link = a["url"] as? String else {
        result(FlutterError(code: "args", message: "нет ссылки", details: nil))
        return
      }
      start(
        link: link,
        headers: a["headers"] as? [String: String] ?? [:],
        at: (a["position"] as? NSNumber)?.doubleValue ?? 0,
        playing: a["playing"] as? Bool ?? true,
        result: result)
    case "control":
      let a = call.arguments as? [String: Any] ?? [:]
      if let p = (a["position"] as? NSNumber)?.doubleValue, let player = player {
        let now = player.currentTime().seconds
        // Small differences are left alone: a jump stutters more than they show.
        if !now.isFinite || abs(now - p) > 1.5 {
          player.seek(to: CMTime(seconds: p, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        }
      }
      if let playing = a["playing"] as? Bool {
        if playing { player?.play() } else { player?.pause() }
      }
      result(nil)
    case "stop":
      pip?.stopPictureInPicture()
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func keyWindow() -> UIWindow? {
    let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap { $0.windows }
    return windows.first { $0.isKeyWindow } ?? windows.first
  }

  private func start(link: String, headers: [String: String], at: Double, playing: Bool, result: @escaping FlutterResult) {
    finish(nil)
    teardown()
    guard AVPictureInPictureController.isPictureInPictureSupported() else {
      result(FlutterError(code: "unsupported", message: "этот iPhone не умеет окошко", details: nil))
      return
    }
    guard let window = keyWindow() else {
      result(FlutterError(code: "window", message: "нет окна приложения", details: nil))
      return
    }
    let url = link.hasPrefix("/") ? URL(fileURLWithPath: link) : URL(string: link)
    guard let url = url else {
      result(FlutterError(code: "url", message: "ссылка не читается", details: nil))
      return
    }
    let session = AVAudioSession.sharedInstance()
    // A voice call keeps its own category (the microphone stays on).
    if session.category != .playAndRecord {
      try? session.setCategory(.playback, mode: .moviePlayback)
    }
    try? session.setActive(true)

    let asset = AVURLAsset(url: url, options: headers.isEmpty ? nil : ["AVURLAssetHTTPHeaderFieldsKey": headers])
    let item = AVPlayerItem(asset: asset)
    let player = AVPlayer(playerItem: item)
    let view = UIView(frame: CGRect(x: 0, y: 0, width: 2, height: 2))
    view.isUserInteractionEnabled = false
    let layer = AVPlayerLayer(player: player)
    layer.frame = view.bounds
    view.layer.addSublayer(layer)
    window.addSubview(view)
    guard let controller = AVPictureInPictureController(playerLayer: layer) else {
      view.removeFromSuperview()
      result(FlutterError(code: "pip", message: "окошко не создалось", details: nil))
      return
    }
    controller.delegate = self
    if #available(iOS 14.2, *) {
      controller.canStartPictureInPictureAutomaticallyFromInline = true
    }
    self.player = player
    self.host = view
    self.pip = controller
    self.pending = result
    self.seeked = false
    self.playWhenUp = playing

    statusObservation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
      DispatchQueue.main.async {
        guard let self = self, self.player === player else { return }
        if item.status == .failed {
          self.finish(item.error?.localizedDescription ?? "видео не открылось")
          self.teardown()
        } else if item.status == .readyToPlay && !self.seeked {
          player.seek(to: CMTime(seconds: at, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { _ in
            DispatchQueue.main.async {
              self.seeked = true
              self.tryStart()
            }
          }
        }
      }
    }
    possibleObservation = controller.observe(\.isPictureInPicturePossible, options: [.new]) { [weak self] _, _ in
      DispatchQueue.main.async { self?.tryStart() }
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in
      guard let self = self, self.player === player, self.pending != nil else { return }
      self.finish("видео долго открывается")
      self.teardown()
    }
  }

  private func tryStart() {
    guard pending != nil, seeked, let pip = pip, pip.isPictureInPicturePossible, !pip.isPictureInPictureActive else { return }
    // Playing first: the window comes up for a player that plays.
    if playWhenUp { player?.play() }
    pip.startPictureInPicture()
  }

  /// Answers the waiting "start": nil when the window is up, else why not.
  private func finish(_ error: String?) {
    guard let r = pending else { return }
    pending = nil
    r(error == nil ? true : FlutterError(code: "failed", message: error, details: nil))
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
  }

  func pictureInPictureControllerDidStartPictureInPicture(_ controller: AVPictureInPictureController) {
    finish(nil)
  }

  func pictureInPictureController(_ controller: AVPictureInPictureController, failedToStartPictureInPictureWithError error: Error) {
    finish(error.localizedDescription)
    teardown()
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
    channel?.invokeMethod("ended", arguments: ["position": position.isFinite ? position : 0, "playing": playing])
    teardown()
  }
}
