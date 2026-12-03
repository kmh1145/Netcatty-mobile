import BackgroundTasks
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
///   notify(…)     – Catty alert as a notification when no activity runs
///   requestNotifications() / clearNotifications()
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
      case "cattyWorkBegin":
        let arguments = call.arguments as? [String: Any] ?? [:]
        result(CattyBackgroundWork.shared.begin(
          title: arguments["title"] as? String ?? "Catty",
          subtitle: arguments["subtitle"] as? String ?? "",
          useLocation: arguments["location"] as? Bool ?? false
        ))
        return
      case "requestLocation":
        CattyLocationKeeper.shared.requestPermission(completion: result)
        return
      case "cattyWorkProgress":
        let arguments = call.arguments as? [String: Any] ?? [:]
        CattyBackgroundWork.shared.progress(
          title: arguments["title"] as? String ?? "Catty",
          subtitle: arguments["subtitle"] as? String ?? ""
        )
        result(nil)
        return
      case "cattyWorkEnd":
        CattyBackgroundWork.shared.endSoon()
        result(nil)
        return
      case "backgroundTimeRemaining":
        let remaining = UIApplication.shared.backgroundTimeRemaining
        result(remaining > 1e9 ? -1 : remaining)
        return
      case "keepAliveAudio":
        result(LiveActivityBridge.keepAliveAudio?.keepAliveState ?? "none")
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

  /// Answers nil, or "paused" when the keep-alive audio was paused during
  /// the update (see KeepAliveAudioControl).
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
        let paused = LiveActivityBridge.keepAliveAudio?.keepAliveState == "paused"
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
        completion(paused ? "paused" : nil)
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
/// update did not help on iOS 26+. Updates from apps running a Background
/// Tasks task are supported, so while Catty's continued-processing task
/// keeps the app running the audio stops, and resumes when the task ends.
protocol KeepAliveAudioControl: AnyObject {
  /// Stops (true) or resumes (false) the silent audio for [reason]; it
  /// plays again once no reason is left, retrying under a background task.
  func setSuspended(_ suspend: Bool, reason: String)
  /// "playing", "paused", "stopped" or "off", for the Catty alert log.
  var keepAliveState: String { get }
}

/// Catty alerts as local notifications, for when the Dynamic Island cannot
/// show them (Live Activities off, older iOS, or an update iOS ignored in
/// the background). Never prompts by itself: permission is asked for while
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
      // Silent when the Dynamic Island already played the alert sound.
      let silent = arguments["silent"] as? Bool ?? false
      content.sound = silent ? nil : UNNotificationSound.default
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

/// Keeps the app running while Catty works after the user leaves the app.
/// iOS no longer reliably keeps a silent-audio app alive, so a Catty run
/// started in the foreground asks for a continued-processing task (iOS 26+,
/// made for user-initiated work; the system shows its progress) and falls
/// back to the usual ~30 s background task.
final class CattyBackgroundWork {
  static let shared = CattyBackgroundWork()

  private var task: AnyObject?
  private var pendingIdentifier: String?
  private var fallback: UIBackgroundTaskIdentifier = .invalid
  private var completed: Int64 = 0
  private var pendingEnd: DispatchWorkItem?

  /// Task identifiers must start with the app's actual bundle id and match
  /// an entry of BGTaskSchedulerPermittedIdentifiers in Info.plist. A
  /// re-signed app (Sideloadly appends the team id to the bundle id) only
  /// matches the broader `$(PRODUCT_BUNDLE_IDENTIFIER).*`, so the actual
  /// bundle id is tried first, then the one the app was built with.
  private var prefixes: [String] {
    var result = ["\(Bundle.main.bundleIdentifier ?? "app").catty."]
    let permitted = Bundle.main.object(
      forInfoDictionaryKey: "BGTaskSchedulerPermittedIdentifiers"
    ) as? [String] ?? []
    for entry in permitted where entry.hasSuffix(".catty.*") {
      let prefix = String(entry.dropLast())
      if !result.contains(prefix) { result.append(prefix) }
    }
    return result
  }

  /// Returns what was obtained, for the Catty alert log.
  func begin(title: String, subtitle: String, useLocation: Bool) -> String {
    end()
    let location = useLocation ? "; location \(CattyLocationKeeper.shared.start())" : ""
    completed = 0
    var status = "ios<26"
    if #available(iOS 26.0, *) {
      let permitted = Bundle.main.object(
        forInfoDictionaryKey: "BGTaskSchedulerPermittedIdentifiers"
      ) as? [String] ?? []
      status = "register refused (\(Bundle.main.bundleIdentifier ?? "?"); "
        + "permitted: \(permitted.joined(separator: ", ")))"
      for prefix in prefixes {
        let identifier = prefix + UUID().uuidString
        let registered = BGTaskScheduler.shared.register(
          forTaskWithIdentifier: identifier,
          using: .main
        ) { [weak self] task in
          guard let self, let work = task as? BGContinuedProcessingTask,
                self.pendingIdentifier == identifier else {
            task.setTaskCompleted(success: true)
            return
          }
          self.task = work
          work.progress.totalUnitCount = 100
          work.progress.completedUnitCount = self.completed
          // The task keeps the app running now; without the keep-alive
          // audio, its Live Activity updates reach the Dynamic Island.
          LiveActivityBridge.keepAliveAudio?.setSuspended(true, reason: "task")
          work.expirationHandler = { [weak self, weak work] in
            if let self, self.task === work {
              self.task = nil
              LiveActivityBridge.keepAliveAudio?.setSuspended(false, reason: "task")
            }
            work?.setTaskCompleted(success: false)
          }
        }
        guard registered else { continue }
        let request = BGContinuedProcessingTaskRequest(
          identifier: identifier,
          title: title,
          subtitle: subtitle
        )
        request.strategy = .fail
        do {
          try BGTaskScheduler.shared.submit(request)
          pendingIdentifier = identifier
          return "continued" + location
        } catch {
          status = "submit: \(error.localizedDescription)"
          break
        }
      }
    }
    fallback = UIApplication.shared.beginBackgroundTask(withName: "Catty") { [weak self] in
      self?.endFallback()
    }
    return (fallback == .invalid ? status : "\(status); background task") + location
  }

  func progress(title: String, subtitle: String) {
    completed = min(completed + 5, 95)
    if #available(iOS 26.0, *), let work = task as? BGContinuedProcessingTask {
      work.updateTitle(title, subtitle: subtitle)
      work.progress.completedUnitCount = completed
    }
  }

  /// Ends a few seconds later, so the final Dynamic Island update (answer
  /// done, failed) is still made while the task runs.
  func endSoon() {
    pendingEnd?.cancel()
    let work = DispatchWorkItem { [weak self] in self?.end() }
    pendingEnd = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: work)
  }

  func end() {
    pendingEnd?.cancel()
    pendingEnd = nil
    pendingIdentifier = nil
    LiveActivityBridge.keepAliveAudio?.setSuspended(false, reason: "task")
    CattyLocationKeeper.shared.stop()
    if #available(iOS 26.0, *), let work = task as? BGContinuedProcessingTask {
      work.progress.completedUnitCount = work.progress.totalUnitCount
      work.setTaskCompleted(success: true)
    }
    task = nil
    endFallback()
  }

  private func endFallback() {
    guard fallback != .invalid else { return }
    UIApplication.shared.endBackgroundTask(fallback)
    fallback = .invalid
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
  private var running = false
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
    guard status == "authorized" else { return status }
    if !running {
      running = true
      manager.allowsBackgroundLocationUpdates = true
      manager.showsBackgroundLocationIndicator = true
      manager.startUpdatingLocation()
    }
    LiveActivityBridge.keepAliveAudio?.setSuspended(true, reason: "location")
    return "started"
  }

  func stop() {
    guard running else { return }
    running = false
    manager.stopUpdatingLocation()
    manager.allowsBackgroundLocationUpdates = false
    LiveActivityBridge.keepAliveAudio?.setSuspended(false, reason: "location")
  }

  func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {}

  func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}
}
