import Foundation

struct AgentMonitorTaskSessionNode: Identifiable, Equatable, Sendable {
    let id: String
    let sessionAlias: String
    let title: String
    let tasks: [AgentMonitorTask]

    var latestUpdatedAt: Date {
        tasks.map(\.updatedAt).max() ?? .distantPast
    }
}

struct AgentMonitorTaskProjectNode: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let sessions: [AgentMonitorTaskSessionNode]

    var tasks: [AgentMonitorTask] {
        sessions.flatMap(\.tasks)
    }

    var latestUpdatedAt: Date {
        sessions.map(\.latestUpdatedAt).max() ?? .distantPast
    }
}

enum AgentMonitorTaskTreeBuilder {
    static func build(
        tasks: [AgentMonitorTask],
        hostKey: String,
        source: AgentMonitorSource
    ) -> [AgentMonitorTaskProjectNode] {
        var projectOrder: [String] = []
        var projectTitles: [String: String] = [:]
        var projectSessions: [String: [(sessionKey: String, task: AgentMonitorTask)]] = [:]

        for task in tasks {
            let projectTitle = task.displayProjectName
            let projectKey = projectID(
                hostKey: hostKey,
                source: source,
                projectTitle: projectTitle
            )
            if projectTitles[projectKey] == nil {
                projectTitles[projectKey] = projectTitle
                projectOrder.append(projectKey)
            }
            let sessionKey = task.sessionAlias.isEmpty ? task.id : task.sessionAlias
            projectSessions[projectKey, default: []].append((sessionKey, task))
        }

        return projectOrder.compactMap { projectKey in
            guard let title = projectTitles[projectKey],
                  let entries = projectSessions[projectKey] else {
                return nil
            }
            var sessionOrder: [String] = []
            var sessionTitles: [String: String] = [:]
            var sessionTasks: [String: [AgentMonitorTask]] = [:]
            for entry in entries {
                if sessionTitles[entry.sessionKey] == nil {
                    sessionTitles[entry.sessionKey] = entry.task.displayTaskName
                    sessionOrder.append(entry.sessionKey)
                }
                sessionTasks[entry.sessionKey, default: []].append(entry.task)
            }
            let sessions = sessionOrder.compactMap { sessionKey -> AgentMonitorTaskSessionNode? in
                guard let sessionTitle = sessionTitles[sessionKey],
                      let groupedTasks = sessionTasks[sessionKey] else {
                    return nil
                }
                return AgentMonitorTaskSessionNode(
                    id: "\(projectKey)|\(sessionKey)",
                    sessionAlias: sessionKey,
                    title: sessionTitle,
                    tasks: groupedTasks
                )
            }
            return AgentMonitorTaskProjectNode(
                id: projectKey,
                title: title,
                sessions: sessions
            )
        }
    }

    private static func projectID(
        hostKey: String,
        source: AgentMonitorSource,
        projectTitle: String
    ) -> String {
        "\(hostKey)|\(source.rawValue)|\(projectTitle)"
    }
}
