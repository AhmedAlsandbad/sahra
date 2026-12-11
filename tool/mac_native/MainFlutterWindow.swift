// Sahra's macOS window. tool/patch_platforms.sh copies this over the file
// that `flutter create` generates (same template plus the bridge below).
import Cocoa
import FlutterMacOS
import IOKit.pwr_mgt
import MediaPlayer

class MainFlutterWindow: NSWindow {
  private var sahraBridge: SahraMacBridge?

  override func awakeFromNib() {
    // The View menu already has our own full-screen item (Ctrl+Cmd+F, which
    // also tells the player). Stop AppKit adding a second "Enter Full Screen".
    UserDefaults.standard.set(false, forKey: "NSFullScreenMenuItemEverywhere")
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)
    sahraBridge = SahraMacBridge(window: self, messenger: flutterViewController.engine.binaryMessenger)

    super.awakeFromNib()
  }
}

/// Native pieces Flutter has no plugin for (Dart side: lib/platform/mac_bridge.dart):
/// Now Playing + media keys, keeping the display awake during playback, and
/// a title bar that blends with the app.
final class SahraMacBridge: NSObject {
  private let channel: FlutterMethodChannel
  private weak var window: NSWindow?
  private var sleepAssertion: IOPMAssertionID = 0
  private var hasAssertion = false
  private var info: [String: Any] = [:]
  private var artworkUrl: String?
  private var commandsInstalled = false

  init(window: NSWindow, messenger: FlutterBinaryMessenger) {
    self.window = window
    channel = FlutterMethodChannel(name: "app.sahra/macos", binaryMessenger: messenger)
    super.init()
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(nil)
        return
      }
      let args = call.arguments as? [String: Any] ?? [:]
      switch call.method {
      case "keepAwake":
        self.setKeepAwake(args["on"] as? Bool ?? false)
        result(nil)
      case "nowPlaying":
        self.updateNowPlaying(args)
        result(nil)
      case "clearNowPlaying":
        self.clearNowPlaying()
        result(nil)
      case "windowChrome":
        result(self.applyWindowChrome(args))
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  deinit {
    setKeepAwake(false)
  }

  // MARK: keep the display awake

  private func setKeepAwake(_ on: Bool) {
    if on && !hasAssertion {
      let status = IOPMAssertionCreateWithName(
        kIOPMAssertionTypeNoDisplaySleep as CFString,
        IOPMAssertionLevel(kIOPMAssertionLevelOn),
        "Sahra is playing video" as CFString,
        &sleepAssertion)
      hasAssertion = status == kIOReturnSuccess
    } else if !on && hasAssertion {
      IOPMAssertionRelease(sleepAssertion)
      hasAssertion = false
    }
  }

  // MARK: Now Playing (media keys, AirPods, Control Center, Touch Bar)

  private var commands: [MPRemoteCommand] {
    let c = MPRemoteCommandCenter.shared()
    return [c.togglePlayPauseCommand, c.playCommand, c.pauseCommand,
            c.nextTrackCommand, c.previousTrackCommand]
  }

  private func installCommands() {
    guard !commandsInstalled else { return }
    commandsInstalled = true
    let c = MPRemoteCommandCenter.shared()
    let names: [(MPRemoteCommand, String)] = [
      (c.togglePlayPauseCommand, "toggle"),
      (c.playCommand, "play"),
      (c.pauseCommand, "pause"),
      (c.nextTrackCommand, "next"),
      (c.previousTrackCommand, "previous"),
    ]
    for (command, name) in names {
      command.addTarget { [weak self] _ in
        self?.send(name)
        return .success
      }
    }
    c.changePlaybackPositionCommand.addTarget { [weak self] event in
      guard let e = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
      self?.send("seek", ["positionMs": Int(e.positionTime * 1000)])
      return .success
    }
  }

  private func send(_ name: String, _ extra: [String: Any] = [:]) {
    var args = extra
    args["name"] = name
    channel.invokeMethod("command", arguments: args)
  }

  private func updateNowPlaying(_ a: [String: Any]) {
    installCommands()
    let live = a["live"] as? Bool ?? false
    let playing = a["playing"] as? Bool ?? false
    var i: [String: Any] = [:]
    i[MPMediaItemPropertyTitle] = (a["title"] as? String) ?? "Sahra"
    if let s = a["subtitle"] as? String, !s.isEmpty {
      i[MPMediaItemPropertyArtist] = s
    }
    i[MPNowPlayingInfoPropertyMediaType] = MPNowPlayingInfoMediaType.video.rawValue
    i[MPNowPlayingInfoPropertyIsLiveStream] = live
    i[MPNowPlayingInfoPropertyPlaybackRate] = playing ? 1.0 : 0.0
    i[MPNowPlayingInfoPropertyDefaultPlaybackRate] = 1.0
    let durationMs = (a["durationMs"] as? NSNumber)?.doubleValue ?? 0
    if !live && durationMs > 0 {
      i[MPMediaItemPropertyPlaybackDuration] = durationMs / 1000
      i[MPNowPlayingInfoPropertyElapsedPlaybackTime] = ((a["positionMs"] as? NSNumber)?.doubleValue ?? 0) / 1000
    }
    let url = a["artwork"] as? String
    if url == artworkUrl, let art = info[MPMediaItemPropertyArtwork] {
      i[MPMediaItemPropertyArtwork] = art
    }
    info = i

    for command in commands { command.isEnabled = true }
    MPRemoteCommandCenter.shared().changePlaybackPositionCommand.isEnabled = !live && durationMs > 0

    let center = MPNowPlayingInfoCenter.default()
    center.nowPlayingInfo = i
    center.playbackState = playing ? .playing : .paused

    if url != artworkUrl {
      artworkUrl = url
      loadArtwork(url)
    }
  }

  private func loadArtwork(_ url: String?) {
    guard let s = url, let u = URL(string: s), u.scheme == "http" || u.scheme == "https" else { return }
    URLSession.shared.dataTask(with: u) { [weak self] data, _, _ in
      guard let data = data, let image = NSImage(data: data) else { return }
      DispatchQueue.main.async {
        guard let self = self, self.artworkUrl == s, !self.info.isEmpty else { return }
        self.info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = self.info
      }
    }.resume()
  }

  private func clearNowPlaying() {
    info = [:]
    artworkUrl = nil
    for command in commands { command.isEnabled = false }
    MPRemoteCommandCenter.shared().changePlaybackPositionCommand.isEnabled = false
    let center = MPNowPlayingInfoCenter.default()
    center.nowPlayingInfo = nil
    center.playbackState = .stopped
  }

  // MARK: window chrome

  /// Dark, transparent title bar without the title text, over a window
  /// background that matches the app, so there is no grey strip on top.
  /// With `fullSize`, the app draws under the see-through title bar, like
  /// Apple TV and Music; returns the title bar height so Flutter can keep
  /// the traffic lights clear.
  private func applyWindowChrome(_ a: [String: Any]) -> Double {
    guard let w = window else { return 0 }
    var light = false
    if let argb = (a["color"] as? NSNumber)?.int64Value {
      let r = CGFloat((argb >> 16) & 0xFF) / 255
      let g = CGFloat((argb >> 8) & 0xFF) / 255
      let b = CGFloat(argb & 0xFF) / 255
      w.backgroundColor = NSColor(srgbRed: r, green: g, blue: b, alpha: 1)
      light = 0.2126 * r + 0.7152 * g + 0.0722 * b > 0.5
    }
    // Light theme gets the light (Aqua) title bar and menus, dark gets Dark Aqua.
    w.appearance = NSAppearance(named: light ? .aqua : .darkAqua)
    w.titlebarAppearsTransparent = true
    w.titleVisibility = .hidden
    if a["fullSize"] as? Bool ?? false {
      w.styleMask.insert(.fullSizeContentView)
      w.isMovableByWindowBackground = false
      let bar = w.frame.height - w.contentLayoutRect.height
      return Double(max(0, bar))
    }
    return 0
  }
}
