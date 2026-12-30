import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  private var channel: FlutterMethodChannel?
  private var playerOpen = false

  /// The window as it was before the player's own full screen; nil when it is not on.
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
        if !self.playerOpen { self.leaveWhole() }
        result(nil)
      case "enter":
        result(self.enterWhole())
      case "leave":
        result(self.leaveWhole())
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    self.channel = channel
    NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
      guard let self = self, self.before != nil, let screen = self.screen else { return }
      self.setFrame(screen.frame, display: true)
    }

    super.awakeFromNib()
  }

  // MARK: the player's full screen on a Mac with a camera notch. The system's one keeps windows
  // below the notch, a black strip at the top of the picture; this one covers the screen whole.

  private static func notched(_ s: NSScreen?) -> Bool { (s?.safeAreaInsets.top ?? 0) > 0 }

  private func enterWhole() -> Bool {
    if before != nil { return true }
    guard !styleMask.contains(.fullScreen), let screen = self.screen, Self.notched(screen) else { return false }
    let focused = firstResponder
    before = (frame, styleMask, hasShadow)
    NSApp.presentationOptions = [.autoHideDock, .autoHideMenuBar]
    styleMask.remove(.titled)
    hasShadow = false
    setFrame(screen.frame, display: true)
    makeKeyAndOrderFront(nil)
    makeFirstResponder(focused)
    return true
  }

  @discardableResult
  private func leaveWhole() -> Bool {
    guard let was = before else { return false }
    let focused = firstResponder
    before = nil
    NSApp.presentationOptions = []
    styleMask = was.style
    hasShadow = was.shadow
    setFrame(was.frame, display: true)
    makeKeyAndOrderFront(nil)
    makeFirstResponder(focused)
    return true
  }

  // The green button and the menu while the player is open: the player's own full screen too.
  override func toggleFullScreen(_ sender: Any?) {
    if sender != nil, playerOpen, !styleMask.contains(.fullScreen), Self.notched(screen) {
      channel?.invokeMethod("toggle", arguments: nil)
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
