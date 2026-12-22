import Cocoa
import FlutterMacOS

@main
class AppDelegate: FlutterAppDelegate {
  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    // Unless the music should go on with the window closed.
    return !OpenedFiles.shared.keepRunning
  }

  /// A click on the Dock icon brings a closed window back.
  override func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
    if !flag { mainFlutterWindow?.makeKeyAndOrderFront(nil) }
    return true
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }

  /// Finder's "Open With" and double-clicks. app_links passes on web and
  /// arion: links but drops files, so they are taken here. (It notices this
  /// method and keeps receiving the other links itself.)
  override func application(_ application: NSApplication, open urls: [URL]) {
    let paths = urls.filter { $0.isFileURL }.map { $0.path }
    if !paths.isEmpty {
      OpenedFiles.shared.add(paths)
      mainFlutterWindow?.makeKeyAndOrderFront(nil)
    }
  }
}

/// Files Arion was asked to open, kept until Dart asks for them: the file that
/// started the app arrives before Dart is running.
final class OpenedFiles {
  static let shared = OpenedFiles()
  private var waiting: [String] = []
  private var channel: FlutterMethodChannel?
  private var listening = false
  private(set) var keepRunning = false

  func attach(_ messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "arion/openfile", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      if let self = self, call.method == "keepRunning" {
        self.keepRunning = call.arguments as? Bool ?? false
        result(nil)
        return
      }
      guard let self = self, call.method == "take" else {
        result(FlutterMethodNotImplemented)
        return
      }
      self.listening = true
      result(self.waiting)
      self.waiting = []
    }
    self.channel = channel
  }

  func add(_ paths: [String]) {
    if listening {
      channel?.invokeMethod("opened", arguments: paths)
    } else {
      waiting += paths
    }
  }
}
