import AppKit

// Approval bridge hook mode: `OpenUU --agent-approval-hook` runs only the
// bounded stdin/stdout bridge and never starts the application UI.
if let hookExitCode = AgentMonitorApprovalHookClient.runIfRequested() {
    exit(hookExitCode)
}
if let monitorHookExitCode = AgentMonitorHookEventBridgeClient.runIfRequested() {
    exit(monitorHookExitCode)
}

// Entry point: if launched as a lightweight `--dock-proxy` helper, run pure AppKit Dock icon mode;
// otherwise run the main OpenUU application with deterministic AppKit window & menu-bar lifecycle.
if !DockProxyRunner.runIfRequested() {
    OpenUUApplicationRunner.runMain()
}
