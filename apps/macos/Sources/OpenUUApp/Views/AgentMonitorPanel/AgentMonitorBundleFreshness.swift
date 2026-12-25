import Foundation

struct AgentMonitorExecutableIdentity: Equatable, Sendable {
    let path: String
    let modificationTime: TimeInterval
    let fileSize: UInt64
    let fileNumber: UInt64
}

enum AgentMonitorBundleFreshness {
    static let processLaunchExecutable: AgentMonitorExecutableIdentity? =
        executableIdentity(atPath: Bundle.main.executableURL?.path ?? CommandLine.arguments.first ?? "")

    static func captureProcessLaunchExecutable() {
        _ = processLaunchExecutable
    }

    static func executableIdentity(
        atPath path: String
    ) -> AgentMonitorExecutableIdentity? {
        guard !path.isEmpty,
              let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              let modificationDate = attributes[.modificationDate] as? Date,
              let fileSize = attributes[.size] as? NSNumber,
              let fileNumber = attributes[.systemFileNumber] as? NSNumber else {
            return nil
        }
        return AgentMonitorExecutableIdentity(
            path: path,
            modificationTime: modificationDate.timeIntervalSinceReferenceDate,
            fileSize: fileSize.uint64Value,
            fileNumber: fileNumber.uint64Value
        )
    }

    static func hasChanged(
        from launch: AgentMonitorExecutableIdentity?,
        to current: AgentMonitorExecutableIdentity?
    ) -> Bool {
        guard let launch, let current else {
            return false
        }
        return launch != current
    }

    static func installedExecutableChangedSinceLaunch() -> Bool {
        guard let launch = processLaunchExecutable else {
            return false
        }
        return hasChanged(
            from: launch,
            to: executableIdentity(atPath: launch.path)
        )
    }
}
