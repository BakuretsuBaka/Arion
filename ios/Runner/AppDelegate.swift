import AVFAudio
import AVKit
import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    YtDlp.selfTestIfAsked()
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    YtDlp.register(with: engineBridge.applicationRegistrar.messenger())
    AudioOutputs.register(with: engineBridge.applicationRegistrar.messenger())
    AppIcons.register(with: engineBridge.applicationRegistrar.messenger())
  }
}

/// The player's devices button: iOS's own list of speakers and headphones, and
/// which of them the sound goes to.
enum AudioOutputs {
  // Stays in the window: the list it opens belongs to it.
  private static let picker = AVRoutePickerView(frame: .zero)

  static func register(with messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "arion/output", binaryMessenger: messenger)
    channel.setMethodCallHandler { call, result in
      switch call.method {
      case "show": result(show())
      case "current": result(current())
      default: result(FlutterMethodNotImplemented)
      }
    }
    // Sent from another thread.
    NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { _ in
      channel.invokeMethod("changed", arguments: current())
    }
  }

  /// What the sound goes to, nil for the phone's own speaker.
  private static func current() -> [String: String]? {
    guard let port = AVAudioSession.sharedInstance().currentRoute.outputs.first else { return nil }
    let kind: String
    switch port.portType {
    case .builtInSpeaker, .builtInReceiver: return nil
    case .headphones: kind = "wired"
    case .airPlay: kind = "airplay"
    case .carAudio: kind = "car"
    // Hearing aids have a type of their own that iOS gives no constant for.
    default: kind = port.portType.rawValue.contains("Bluetooth") ? "bluetooth" : "other"
    }
    return ["kind": kind, "name": port.portName]
  }

  private static func show() -> Bool {
    let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap { $0.windows }
    guard let window = windows.first(where: { $0.isKeyWindow }) else { return false }
    if picker.superview !== window { window.addSubview(picker) }
    // The list only opens from the picker's own button.
    guard let button = picker.subviews.compactMap({ $0 as? UIButton }).first else { return false }
    button.sendActions(for: .touchUpInside)
    return true
  }
}

/// The seahorse's colour on the home screen. Red is the app's own icon, the
/// others are the AppIcon-… sets in the asset catalogue.
enum AppIcons {
  static func register(with messenger: FlutterBinaryMessenger) {
    FlutterMethodChannel(name: "arion/icon", binaryMessenger: messenger).setMethodCallHandler { call, result in
      guard call.method == "set", let color = (call.arguments as? [String: Any])?["color"] as? String else {
        result(FlutterMethodNotImplemented)
        return
      }
      set(color) { error in
        result(error.map { FlutterError(code: "icon", message: $0, details: nil) })
      }
    }
  }

  /// Calls [done] on the main thread, with what went wrong if anything did.
  static func set(_ color: String, done: @escaping (String?) -> Void) {
    let app = UIApplication.shared
    let name = color == "red" ? nil : "AppIcon-\(color)"
    // iOS shows its message even when nothing changes.
    if app.alternateIconName == name { return done(nil) }
    guard app.supportsAlternateIcons else { return done("Not supported") }
    app.setAlternateIconName(name) { error in
      DispatchQueue.main.async { done(error.map { "\($0 as NSError)" }) }
    }
  }
}

/// The iOS side of the `arion/ytdlp` channel, as AppActivity.kt is Android's.
enum YtDlp {
  private static let queue = DispatchQueue(label: "arion.ytdlp", qos: .userInitiated, attributes: .concurrent)
  // Cancelling and starting up must not wait behind the searches they concern.
  private static let control = DispatchQueue(label: "arion.ytdlp.control", qos: .userInitiated)
  private static var ready = false

  private static func folder(_ directory: FileManager.SearchPathDirectory, _ name: String) -> String {
    FileManager.default.urls(for: directory, in: .userDomainMask)[0].appendingPathComponent(name).path
  }

  private static func call(_ method: String, _ request: [String: Any]) -> [String: Any] {
    guard let data = try? JSONSerialization.data(withJSONObject: request),
          let json = String(data: data, encoding: .utf8) else { return ["error": "Bad request"] }
    let answer = ArionPython.call(method, json: json)
    let parsed = try? JSONSerialization.jsonObject(with: Data(answer.utf8))
    return parsed as? [String: Any] ?? ["error": "Bad answer"]
  }

  /// Runs on [control]: the first call loads the interpreter and yt-dlp.
  private static func start() -> [String: Any] {
    let answer = call("init", ["support": folder(.applicationSupportDirectory, "yt-dlp-py")])
    ready = answer["error"] == nil
    return answer
  }

  static func perform(_ method: String, args: [String], processId: String?) -> [String: Any] {
    let started = control.sync { ready ? [:] : start() }
    if started["error"] != nil { return started }
    switch method {
    case "init": return control.sync { start() }
    case "update": return call("update", ["support": folder(.applicationSupportDirectory, "yt-dlp-py")])
    case "run":
      var request: [String: Any] = ["args": args, "cache": folder(.cachesDirectory, "yt-dlp")]
      if let processId { request["processId"] = processId }
      return call("run", request)
    default: return ["error": "Unknown method"]
    }
  }

  static func register(with messenger: FlutterBinaryMessenger) {
    FlutterMethodChannel(name: "arion/ytdlp", binaryMessenger: messenger).setMethodCallHandler { call, result in
      let arguments = call.arguments as? [String: Any]
      let processId = arguments?["processId"] as? String
      if call.method == "cancel" {
        control.async {
          if let processId { _ = self.call("cancel", ["processId": processId]) }
          DispatchQueue.main.async { result(nil) }
        }
        return
      }
      guard ["init", "update", "run"].contains(call.method) else {
        result(FlutterMethodNotImplemented)
        return
      }
      queue.async {
        let answer = perform(call.method, args: arguments?["args"] as? [String] ?? [], processId: processId)
        DispatchQueue.main.async {
          if let error = answer["error"] as? String {
            result(FlutterError(code: "ytdlp", message: error, details: nil))
          } else {
            result(answer["value"] as? String)
          }
        }
      }
    }
  }

  /// For the build's simulator check: resolves the given pages, changes the
  /// icon and prints what came of each. Does nothing unless the variable is set.
  static func selfTestIfAsked() {
    guard let pages = ProcessInfo.processInfo.environment["ARION_YTDLP_SELFTEST"] else { return }
    queue.async {
      func report(_ name: String, _ answer: [String: Any]) {
        let text = (answer["error"] as? String).map { "FAIL \($0)" } ?? "OK \(answer["value"] as? String ?? "")"
        print("SELFTEST \(name): \(text.prefix(600))")
        fflush(stdout)
      }
      report("init", perform("init", args: [], processId: nil))
      for page in pages.split(separator: " ") {
        report(String(page), perform("run", args: [
          "--no-playlist", "-f", "ba[ext=m4a]/ba[ext=mp3]/ba[protocol^=http]/ba",
          "--print", "%(title)s | %(format_id)s | %(protocol)s | %(url).80s", "--", String(page),
        ], processId: "selftest"))  // with an id, as when a song is played
      }
      // A few times: a simulator that has only just started may refuse.
      func changeIcon(tries: Int) {
        AppIcons.set("blue") { error in
          report("icon", error.map { ["error": $0] } ?? ["value": UIApplication.shared.alternateIconName ?? "none"])
          if error != nil, tries > 1 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 10) { changeIcon(tries: tries - 1) }
            return
          }
          print("SELFTEST done")
          fflush(stdout)
        }
      }
      DispatchQueue.main.async { changeIcon(tries: 5) }
    }
  }
}
