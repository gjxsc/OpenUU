import AppKit
import Foundation
import UserNotifications

/// Client-side native macOS notification presenter for forwarded remote app alerts (e.g., WeChat messages).
/// Clicking a notification focuses (or opens) the corresponding remote app window.
@MainActor
final class ClientNotificationManager: NSObject, UNUserNotificationCenterDelegate {
    static let shared = ClientNotificationManager()

    var isEnabled: Bool = true
    var onNotificationClicked: ((_ compositeKey: String, _ fallbackAppName: String) -> Void)? {
        didSet {
            flushPendingClickIfNeeded()
        }
    }
    var onAgentMonitorNotificationClicked: ((_ taskID: String) -> Void)? {
        didSet {
            flushPendingAgentMonitorClickIfNeeded()
        }
    }

    private var hasConfiguredCenter = false
    private var hasRequestedAuthorization = false
    private var pendingClick: (compositeKey: String, fallbackAppName: String)?
    private var pendingAgentMonitorTaskID: String?
    private let iconCacheDir: URL = {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("openuu-notif-icons", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    private var isBundledApp: Bool {
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
    }

    /// Must be called before `applicationDidFinishLaunching(_:)` returns so macOS `usernoted`
    /// always delivers `userNotificationCenter(_:didReceive:withCompletionHandler:)` callbacks.
    func configureDelegateOnLaunch() {
        guard isBundledApp, !hasConfiguredCenter else { return }
        hasConfiguredCenter = true
        UNUserNotificationCenter.current().delegate = self
        OpenUULogger.shared.info("NOTIF", "registered UNUserNotificationCenter delegate at launch")
    }

    func requestPermissionIfNeeded() {
        guard isBundledApp else { return }
        configureDelegateOnLaunch()
        guard !hasRequestedAuthorization else { return }
        hasRequestedAuthorization = true
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { granted, error in
            if let error {
                OpenUULogger.shared.warn("NOTIF", "notification authorization error: \(error.localizedDescription)")
            } else {
                OpenUULogger.shared.info("NOTIF", "notification authorization granted=\(granted)")
            }
        }
    }

    func presentRemoteNotification(
        bundleID: String,
        appName: String,
        rawAppName: String = "",
        title: String,
        subtitle: String,
        body: String,
        icon: NSImage?
    ) {
        guard isEnabled, isBundledApp else { return }
        requestPermissionIfNeeded()

        let content = UNMutableNotificationContent()
        content.title = title.isEmpty ? appName : title
        if !subtitle.isEmpty {
            content.subtitle = subtitle
        } else if !appName.isEmpty && content.title != appName {
            content.subtitle = appName
        }
        content.body = body.isEmpty ? L10n.t("notif.new_message") : body
        content.sound = .default
        content.userInfo = [
            "bundle_id": bundleID,
            "app_name": rawAppName.isEmpty ? appName : rawAppName,
        ]

        if let icon, let attachment = makeIconAttachment(icon: icon, bundleID: bundleID) {
            content.attachments = [attachment]
        }

        let id = "openuu-\(bundleID)-\(UUID().uuidString)"
        let request = UNNotificationRequest(identifier: id, content: content, trigger: nil)
        OpenUULogger.shared.info("NOTIF", "presenting notification key=\(bundleID) app=\(rawAppName.isEmpty ? appName : rawAppName)")
        UNUserNotificationCenter.current().add(request) { error in
            if let error {
                OpenUULogger.shared.warn("NOTIF", "failed to schedule notification key=\(bundleID) err=\(error.localizedDescription)")
            }
        }
    }

    func presentAgentMonitorNotification(
        identifier: String,
        taskID: String,
        title: String,
        subtitle: String,
        body: String,
        icon: NSImage?
    ) {
        guard isEnabled, isBundledApp else { return }
        requestPermissionIfNeeded()

        let content = UNMutableNotificationContent()
        content.title = title
        if !subtitle.isEmpty {
            content.subtitle = subtitle
        }
        content.body = body
        content.sound = .default
        content.userInfo = [
            "agent_monitor_task_id": taskID,
        ]

        if let icon, let attachment = makeIconAttachment(icon: icon, bundleID: "agent-monitor") {
            content.attachments = [attachment]
        }

        let safeID = identifier.replacingOccurrences(of: "/", with: "_")
        let request = UNNotificationRequest(identifier: safeID, content: content, trigger: nil)
        OpenUULogger.shared.info("NOTIF", "presenting agent monitor notification id=\(safeID) task=\(taskID)")
        UNUserNotificationCenter.current().add(request) { error in
            if let error {
                OpenUULogger.shared.warn("NOTIF", "failed to schedule agent monitor notification id=\(safeID) err=\(error.localizedDescription)")
            }
        }
    }

    private func flushPendingClickIfNeeded() {
        guard let handler = onNotificationClicked, let pending = pendingClick else { return }
        pendingClick = nil
        handler(pending.compositeKey, pending.fallbackAppName)
    }

    private func flushPendingAgentMonitorClickIfNeeded() {
        guard let handler = onAgentMonitorNotificationClicked,
              let taskID = pendingAgentMonitorTaskID else { return }
        pendingAgentMonitorTaskID = nil
        handler(taskID)
    }

    private func handleClickedNotification(compositeKey: String, fallbackAppName: String) {
        guard !compositeKey.isEmpty else { return }
        OpenUULogger.shared.info("NOTIF", "notification clicked key=\(compositeKey) app=\(fallbackAppName)")
        if let handler = onNotificationClicked {
            handler(compositeKey, fallbackAppName)
        } else {
            pendingClick = (compositeKey, fallbackAppName)
        }
    }

    private func handleClickedAgentMonitorNotification(taskID: String) {
        guard !taskID.isEmpty else { return }
        OpenUULogger.shared.info("NOTIF", "agent monitor notification clicked task=\(taskID)")
        if let handler = onAgentMonitorNotificationClicked {
            handler(taskID)
        } else {
            pendingAgentMonitorTaskID = taskID
        }
    }

    private func makeIconAttachment(icon: NSImage, bundleID: String) -> UNNotificationAttachment? {
        guard let tiff = icon.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else {
            return nil
        }
        let safe = bundleID.replacingOccurrences(of: "/", with: "_")
        let url = iconCacheDir.appendingPathComponent("\(safe)-\(UUID().uuidString).png")
        do {
            try png.write(to: url)
            return try UNNotificationAttachment(identifier: "icon", url: url, options: nil)
        } catch {
            return nil
        }
    }

    // MARK: - UNUserNotificationCenterDelegate

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound, .list])
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        if response.actionIdentifier == UNNotificationDismissActionIdentifier {
            completionHandler()
            return
        }
        let userInfo = response.notification.request.content.userInfo
        let agentMonitorTaskID = userInfo["agent_monitor_task_id"] as? String ?? ""
        let compositeKey = userInfo["bundle_id"] as? String ?? ""
        let fallbackAppName = userInfo["app_name"] as? String ?? ""
        if !agentMonitorTaskID.isEmpty || !compositeKey.isEmpty {
            // Synchronously mark the click on the XPC callback thread so `applicationDidBecomeActive`
            // / `applicationShouldHandleReopen` on the main thread immediately suppress OpenUU's main window.
            MainPanelCoordinator.noteNotificationClickReceivedNonisolated()
        }
        nonisolated(unsafe) let finish = completionHandler
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                if !agentMonitorTaskID.isEmpty {
                    self?.handleClickedAgentMonitorNotification(taskID: agentMonitorTaskID)
                } else if !compositeKey.isEmpty {
                    self?.handleClickedNotification(compositeKey: compositeKey, fallbackAppName: fallbackAppName)
                }
                finish()
            }
        }
    }
}
