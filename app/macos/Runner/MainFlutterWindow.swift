import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  private var channel: FlutterMethodChannel?
  private var playerOpen = false

  /// The window as it was before the app's own full screen; nil when it is not on.
  private var before: (frame: NSRect, style: NSWindow.StyleMask, shadow: Bool)?

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)

    let channel = FlutterMethodChannel(name: "vzor/window", binaryMessenger: flutterViewController.engine.binaryMessenger)
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else { return result(false) }
      switch call.method {
      case "player":
        self.playerOpen = call.arguments as? Bool ?? false
        self.bars()
        result(nil)
      case "enter":
        result(self.enterWhole())
      case "leave":
        result(self.leaveWhole())
      case "close":
        result(true)
        self.leaveWhole()
        self.performClose(nil)
      case "minimize":
        result(true)
        // As an ordinary window, for the Dock to be there; back from it whole again.
        self.minimized = self.leaveWhole(quiet: true)
        self.miniaturize(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    self.channel = channel
    NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
      guard let self = self, self.before != nil, let screen = self.screen else { return }
      self.setFrame(Self.cover(screen), display: true)
      self.tell()
    }
    // The system's full screen all the same (macOS brings it back at launch): out of it and into ours.
    NotificationCenter.default.addObserver(forName: NSWindow.didEnterFullScreenNotification, object: self, queue: .main) { [weak self] _ in
      guard let self = self, Self.notched(self.screen) else { return }
      self.converting = true
      DispatchQueue.main.async { self.leaveSystem() }
    }
    NotificationCenter.default.addObserver(forName: NSWindow.didExitFullScreenNotification, object: self, queue: .main) { [weak self] _ in
      guard let self = self, self.converting else { return }
      self.converting = false
      DispatchQueue.main.async { _ = self.enterWhole() }
    }

    NotificationCenter.default.addObserver(forName: NSWindow.didDeminiaturizeNotification, object: self, queue: .main) { [weak self] _ in
      guard let self = self, self.minimized else { return }
      self.minimized = false
      if !self.enterWhole() { self.tell() }
    }

    super.awakeFromNib()
  }

  private var converting = false
  private var minimized = false

  /// The screen and a point above it: pushed to the very top, the pointer counted as outside the
  /// window, and the player's buttons and the pointer came and went.
  private static func cover(_ s: NSScreen) -> NSRect {
    NSRect(x: s.frame.minX, y: s.frame.minY, width: s.frame.width, height: s.frame.height + 1)
  }

  private func leaveSystem() {
    if styleMask.contains(.fullScreen) { super.toggleFullScreen(nil) }
  }

  /// How high the strip beside the notch is while the app covers it, 0 when it does not.
  private func tell() {
    channel?.invokeMethod("whole", arguments: before == nil ? 0.0 : Double(screen?.safeAreaInsets.top ?? 0))
  }

  // MARK: the app's full screen on a Mac with a camera notch. The system's one keeps windows
  // below the notch, a black strip at the top of the picture; this one covers the screen whole.

  private static func notched(_ s: NSScreen?) -> Bool { (s?.safeAreaInsets.top ?? 0) > 0 }

  /// Over a film the menu bar stays away: it slid down over the player's buttons when the pointer
  /// went to them, and the way out was under it. While browsing it comes at the top edge.
  private func bars() {
    guard before != nil else { return }
    NSApp.presentationOptions = playerOpen ? [.hideDock, .hideMenuBar] : [.autoHideDock, .autoHideMenuBar]
  }

  private func enterWhole() -> Bool {
    if before != nil { return true }
    guard !styleMask.contains(.fullScreen), let screen = self.screen, Self.notched(screen) else { return false }
    let focused = firstResponder
    before = (frame, styleMask, hasShadow)
    bars()
    styleMask.remove(.titled)
    hasShadow = false
    setFrame(Self.cover(screen), display: true)
    makeKeyAndOrderFront(nil)
    makeFirstResponder(focused)
    tell()
    return true
  }

  @discardableResult
  private func leaveWhole(quiet: Bool = false) -> Bool {
    guard let was = before else { return false }
    let focused = firstResponder
    before = nil
    NSApp.presentationOptions = []
    styleMask = was.style
    hasShadow = was.shadow
    setFrame(was.frame, display: true)
    makeKeyAndOrderFront(nil)
    makeFirstResponder(focused)
    if !quiet { tell() }
    return true
  }

  // The green button and the menu: the app's own full screen, through the player while it is open.
  override func toggleFullScreen(_ sender: Any?) {
    if before != nil || (!styleMask.contains(.fullScreen) && Self.notched(screen)) {
      if playerOpen {
        channel?.invokeMethod("toggle", arguments: nil)
      } else if !leaveWhole() {
        _ = enterWhole()
      }
    } else {
      super.toggleFullScreen(sender)
    }
  }

  override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
    before != nil ? frameRect : super.constrainFrameRect(frameRect, to: screen)
  }

  // Without a title bar a window takes no keys by default.
  override var canBecomeKey: Bool { before != nil || super.canBecomeKey }
  override var canBecomeMain: Bool { before != nil || super.canBecomeMain }
}
