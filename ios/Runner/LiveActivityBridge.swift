import CoreLocation
import Flutter
import Foundation
import UIKit
import UserNotifications
#if canImport(ActivityKit)
import ActivityKit
#endif

/// Flutter channel `app.netcatty.mobile/live_activity`:
///   sync(payload) – start or update the Dynamic Island / Lock Screen activity;
///                   with `alert: true` the update expands the island and plays
///                   a sound (Catty finished or needs approval)
///   end()         – remove it
///   notify(…)     – Catty alert as a notification when the island cannot
///                   update
///   requestNotifications() / clearNotifications()
///   requestLocation() – "while using" location permission
///   cattyKeepAlive(on, delay) – background location while Catty works
enum LiveActivityBridge {
  /// The SSH keep-alive audio (AppDelegate.swift).
  static weak var keepAliveAudio: KeepAliveAudioControl?

  static func register(messenger: FlutterBinaryMessenger) -> FlutterMethodChannel {
    let channel = FlutterMethodChannel(
      name: "app.netcatty.mobile/live_activity",
      binaryMessenger: messenger
    )
    channel.setMethodCallHandler { call, result in
      switch call.method {
      case "notify":
        CattyNotifications.post(
          arguments: call.arguments as? [String: Any] ?? [:],
          completion: result
        )
        return
      case "requestNotifications":
        CattyNotifications.requestAuthorization(completion: result)
        return
      case "clearNotifications":
        CattyNotifications.clear()
        result(nil)
        return
      case "requestLocation":
        CattyLocationKeeper.shared.requestPermission(completion: result)
        return
      case "cattyKeepAlive":
        let arguments = call.arguments as? [String: Any] ?? [:]
        if arguments["on"] as? Bool ?? false {
          result(CattyLocationKeeper.shared.start())
        } else {
          CattyLocationKeeper.shared.stop(
            after: (arguments["delay"] as? NSNumber)?.doubleValue ?? 0
          )
          result(nil)
        }
        return
      default:
        break
      }
      guard #available(iOS 16.2, *) else {
        result(nil)
        return
      }
      switch call.method {
      case "sync":
        guard let arguments = call.arguments as? [String: Any] else {
          result(FlutterError(code: "bad_args", message: "Missing payload", details: nil))
          return
        }
        let state = NetcattyLiveActivityManager.contentState(from: arguments)
        let alert = (arguments["alert"] as? Bool ?? false) && !state.alertKind.isEmpty
        Task { @MainActor in
          NetcattyLiveActivityManager.shared.sync(state, alert: alert, completion: result)
        }
      case "end":
        Task { @MainActor in
          NetcattyLiveActivityManager.shared.end { result(nil) }
        }
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    // Tell Dart about background / foreground directly, so Catty's state
    // reaches the Dynamic Island even if a Flutter lifecycle event is missed.
    let center = NotificationCenter.default
    center.addObserver(
      forName: UIApplication.didEnterBackgroundNotification,
      object: nil,
      queue: .main
    ) { _ in
      channel.invokeMethod("background", arguments: nil)
    }
    center.addObserver(
      forName: UIApplication.willEnterForegroundNotification,
      object: nil,
      queue: .main
    ) { _ in
      channel.invokeMethod("foreground", arguments: nil)
    }
    if #available(iOS 16.2, *) {
      // Nothing is connected right after launch: drop activities left behind
      // when the previous process was killed.
      Task { @MainActor in
        NetcattyLiveActivityManager.shared.end {}
      }
    }
    return channel
  }

  /// Best effort on termination; the process may exit before this finishes.
  static func endAllBlocking() {
    guard #available(iOS 16.2, *) else { return }
    let semaphore = DispatchSemaphore(value: 0)
    Task.detached {
      for activity in Activity<NetcattyActivityAttributes>.activities {
        await activity.end(nil, dismissalPolicy: .immediate)
      }
      semaphore.signal()
    }
    _ = semaphore.wait(timeout: .now() + 1)
  }
}

@available(iOS 16.2, *)
@MainActor
final class NetcattyLiveActivityManager {
  static let shared = NetcattyLiveActivityManager()

  /// Without an update for this long the activity is shown as stale (grey),
  /// e.g. after iOS killed the app in the background.
  private static let staleAfter: TimeInterval = 10 * 60

  private var current: Activity<NetcattyActivityAttributes>?
  /// Serializes operations so two quick syncs can never request two
  /// activities while the first one is still being created.
  private var tail: Task<Void, Never>?

  private func enqueue(_ operation: @escaping @MainActor () async -> Void) {
    let previous = tail
    tail = Task { @MainActor in
      await previous?.value
      await operation()
    }
  }

  nonisolated static func contentState(
    from arguments: [String: Any]
  ) -> NetcattyActivityAttributes.ContentState {
    let sessions = (arguments["sessions"] as? [[String: Any]] ?? []).map { item in
      NetcattySessionSummary(
        name: item["name"] as? String ?? "",
        distro: item["distro"] as? String ?? "linux",
        connected: item["connected"] as? Bool ?? true
      )
    }
    let since = (arguments["connectedSince"] as? NSNumber)?.doubleValue
    return NetcattyActivityAttributes.ContentState(
      lang: arguments["lang"] as? String ?? "zh",
      activeId: arguments["activeId"] as? String ?? "",
      activeName: arguments["activeName"] as? String ?? "",
      activeDistro: arguments["activeDistro"] as? String ?? "linux",
      activeConnected: arguments["activeConnected"] as? Bool ?? true,
      activeAddress: arguments["activeAddress"] as? String ?? "",
      command: arguments["command"] as? String ?? "",
      connectedSince: since.map { Date(timeIntervalSince1970: $0 / 1000) } ?? Date(),
      count: arguments["count"] as? Int ?? sessions.count,
      sessions: sessions,
      alertKind: arguments["alertKind"] as? String ?? "",
      alertTitle: arguments["alertTitle"] as? String ?? "",
      alertBody: arguments["alertBody"] as? String ?? "",
      alertSessionId: arguments["alertSessionId"] as? String ?? ""
    )
  }

  /// Answers nil, or "live" when the app runs for location, so iOS applies
  /// the update even in the background (see CattyLocationKeeper).
  func sync(
    _ state: NetcattyActivityAttributes.ContentState,
    alert: Bool = false,
    completion: @escaping FlutterResult
  ) {
    enqueue { [weak self] in
      guard let self else { return }
      let content = ActivityContent(
        state: state,
        staleDate: Date().addingTimeInterval(Self.staleAfter)
      )
      if let activity = self.liveActivity() {
        let live = CattyLocationKeeper.shared.isRunning
        if alert {
          // Expands the Dynamic Island (or lights the Lock Screen) with sound.
          let configuration = AlertConfiguration(
            title: LocalizedStringResource("\(state.alertTitle)"),
            body: LocalizedStringResource("\(state.alertBody)"),
            sound: .default
          )
          await activity.update(content, alertConfiguration: configuration)
        } else {
          await activity.update(content)
        }
        completion(live ? "live" : nil)
        return
      }
      if alert {
        // Activities cannot be started from the background; Dart falls back
        // to a notification.
        completion(FlutterError(code: "no_activity", message: nil, details: nil))
        return
      }
      guard ActivityAuthorizationInfo().areActivitiesEnabled else {
        completion(FlutterError(
          code: "disabled",
          message: "Live Activities are turned off for Netcatty",
          details: nil
        ))
        return
      }
      do {
        self.current = try Activity.request(
          attributes: NetcattyActivityAttributes(),
          content: content,
          pushType: nil
        )
        completion(nil)
      } catch {
        // Usually: requested while the app is in the background.
        completion(FlutterError(
          code: "request_failed",
          message: error.localizedDescription,
          details: nil
        ))
      }
    }
  }

  func end(completion: @escaping () -> Void) {
    enqueue { [weak self] in
      self?.current = nil
      for activity in Activity<NetcattyActivityAttributes>.activities {
        await activity.end(nil, dismissalPolicy: .immediate)
      }
      completion()
    }
  }

  /// The running activity, adopting one created earlier in this process and
  /// ending any duplicates.
  private func liveActivity() -> Activity<NetcattyActivityAttributes>? {
    if let current, current.activityState == .active || current.activityState == .stale {
      return current
    }
    current = Activity<NetcattyActivityAttributes>.activities.first {
      $0.activityState == .active || $0.activityState == .stale
    }
    return current
  }
}

/// Implemented by the silent keep-alive audio in AppDelegate.swift.
///
/// iOS drops Live Activity updates from an app that stays running in the
/// background by playing `.playback` audio (FB11683922, FB11781760): the
/// update call succeeds, but the Dynamic Island keeps its old state until
/// the app is opened again. Pausing the audio for a moment around each
/// update does not help on current iOS; an app running for location may
/// update it. So while background location keeps the app running for
/// Catty, the audio stops, and it resumes when location stops.
protocol KeepAliveAudioControl: AnyObject {
  /// Stops (true) or resumes (false) the silent audio for [reason]; it
  /// plays again once no reason is left, retrying under a background task.
  func setSuspended(_ suspend: Bool, reason: String)
}

/// Catty alerts as local notifications, for when the Dynamic Island cannot
/// show them (Live Activities off, older iOS, or the app in the background
/// without location, where iOS ignores Live Activity updates). Never prompts by itself: permission is asked for while
/// the app is in the foreground.
enum CattyNotifications {
  private static let identifiers = ["catty-done", "catty-failed", "catty-approval"]

  static func requestAuthorization(completion: @escaping FlutterResult) {
    UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, _ in
      DispatchQueue.main.async { completion(granted) }
    }
  }

  static func post(arguments: [String: Any], completion: @escaping FlutterResult) {
    let center = UNUserNotificationCenter.current()
    center.getNotificationSettings { settings in
      let allowed = settings.authorizationStatus == .authorized
        || settings.authorizationStatus == .provisional
      guard allowed else {
        DispatchQueue.main.async { completion(false) }
        return
      }
      let content = UNMutableNotificationContent()
      content.title = arguments["title"] as? String ?? ""
      content.body = arguments["body"] as? String ?? ""
      content.sound = .default
      if let session = arguments["sessionId"] as? String {
        content.userInfo = ["sessionId": session]
      }
      // One notification per kind: a newer one replaces the older.
      let kind = arguments["kind"] as? String ?? "done"
      let request = UNNotificationRequest(
        identifier: "catty-\(kind)",
        content: content,
        trigger: nil
      )
      center.add(request) { error in
        DispatchQueue.main.async { completion(error == nil) }
      }
    }
  }

  static func clear() {
    let center = UNUserNotificationCenter.current()
    center.removeDeliveredNotifications(withIdentifiers: identifiers)
    center.removePendingNotificationRequests(withIdentifiers: identifiers)
  }
}

/// Keeps the app running with low-accuracy background location while Catty
/// works (opt-in). Unlike silent audio, an app running for location may
/// update its Live Activity from the background. Updates must start in the
/// foreground with "while using" permission; the system shows the location
/// indicator. Locations are ignored.
final class CattyLocationKeeper: NSObject, CLLocationManagerDelegate {
  static let shared = CattyLocationKeeper()

  private let manager = CLLocationManager()
  private(set) var isRunning = false
  private var pendingStop: DispatchWorkItem?
  private var permissionCompletions: [FlutterResult] = []

  private override init() {
    super.init()
    manager.delegate = self
    manager.desiredAccuracy = kCLLocationAccuracyThreeKilometers
    manager.distanceFilter = kCLDistanceFilterNone
    manager.pausesLocationUpdatesAutomatically = false
    manager.activityType = .other
  }

  private var authorization: CLAuthorizationStatus {
    if #available(iOS 14.0, *) { return manager.authorizationStatus }
    return CLLocationManager.authorizationStatus()
  }

  private var status: String {
    switch authorization {
    case .authorizedAlways, .authorizedWhenInUse: return "authorized"
    case .denied: return "denied"
    case .restricted: return "restricted"
    case .notDetermined: return "undetermined"
    @unknown default: return "unknown"
    }
  }

  func requestPermission(completion: @escaping FlutterResult) {
    guard authorization == .notDetermined else {
      completion(status)
      return
    }
    permissionCompletions.append(completion)
    manager.requestWhenInUseAuthorization()
  }

  func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
    authorizationChanged()
  }

  func locationManager(
    _ manager: CLLocationManager,
    didChangeAuthorization status: CLAuthorizationStatus
  ) {
    authorizationChanged()
  }

  private func authorizationChanged() {
    guard authorization != .notDetermined else { return }
    let completions = permissionCompletions
    permissionCompletions.removeAll()
    completions.forEach { $0(status) }
  }

  /// Answers "started", or why not ("denied", "undetermined", …).
  func start() -> String {
    pendingStop?.cancel()
    pendingStop = nil
    guard status == "authorized" else { return status }
    if !isRunning {
      isRunning = true
      manager.allowsBackgroundLocationUpdates = true
      manager.showsBackgroundLocationIndicator = true
      manager.startUpdatingLocation()
    }
    LiveActivityBridge.keepAliveAudio?.setSuspended(true, reason: "location")
    return "started"
  }

  /// Stops after [delay] seconds, so a last Dynamic Island update (answer
  /// done, waiting for approval) is still applied; a new start cancels it.
  func stop(after delay: Double) {
    pendingStop?.cancel()
    pendingStop = nil
    guard isRunning else { return }
    guard delay > 0 else {
      stop()
      return
    }
    let work = DispatchWorkItem { [weak self] in self?.stop() }
    pendingStop = work
    DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
  }

  private func stop() {
    pendingStop = nil
    guard isRunning else { return }
    isRunning = false
    manager.stopUpdatingLocation()
    manager.allowsBackgroundLocationUpdates = false
    LiveActivityBridge.keepAliveAudio?.setSuspended(false, reason: "location")
  }

  func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {}

  func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}
}
