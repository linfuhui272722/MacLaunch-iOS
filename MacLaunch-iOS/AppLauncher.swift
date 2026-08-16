import UIKit

// LSApplicationWorkspace is a private SpringBoard/BackBoardServices class that
// lets a privileged (TrollStore / jailbroken) process launch another app by
// bundle identifier. We declare the minimal surface we need so the project
// compiles without its private headers while still using it at runtime.
@objc protocol LSApplicationWorkspaceProtocol {
    func openApplication(withBundleIdentifier bundleIdentifier: String) -> Bool
    @objc optional func applicationIsInstalled(_ bundleIdentifier: String) -> Bool
}

@objc(LSApplicationWorkspaceStub)
final class LSApplicationWorkspaceStub: NSObject {
    static func defaultWorkspace() -> LSApplicationWorkspaceProtocol? {
        let className = "LSApplicationWorkspace"
        guard let cls = NSClassFromString(className) as? NSObject.Type else {
            return nil
        }
        let instance = cls.init()
        let selector = NSSelectorFromString("defaultWorkspace")
        guard instance.responds(to: selector) else {
            return nil
        }
        let workspace = instance.perform(selector)?.takeUnretainedValue()
        return workspace as? LSApplicationWorkspaceProtocol
    }
}

@MainActor
enum AppLauncher {
    /// Launch an installed app. Priority:
    /// 1. LSApplicationWorkspace.openApplication(withBundleIdentifier:) when the
    ///    runtime exposes it (requires lsd entitlements). No confirmation dialog.
    /// 2. The `open` command-line tool on a jailbroken device (rootless path
    ///    /var/jb/usr/bin/open, falls back to system /usr/bin/open). No
    ///    entitlements needed; the tool itself calls LSApplicationWorkspace.
    /// Both paths launch directly without the "MacLaunch wants to open xxx"
    /// confirmation that UIApplication.shared.open(url) triggers, so we never
    /// fall back to that.
    static func open(_ app: InstalledApp, completion: @escaping (Bool) -> Void) {
        CrashLogger.log("AppLauncher.open: \(app.name) bundleID=\(app.bundleIdentifier ?? "nil") path=\(app.url.path)")

        // 1. LSApplicationWorkspace.openApplication(by bundle id) — no prompt.
        if let bundleID = app.bundleIdentifier {
            if let workspace = LSApplicationWorkspaceStub.defaultWorkspace() {
                CrashLogger.trace("AppLauncher: have LSApplicationWorkspace, calling openApplication")
                if workspace.openApplication(withBundleIdentifier: bundleID) {
                    CrashLogger.log("AppLauncher: LSApplicationWorkspace opened \(bundleID)")
                    completion(true)
                    return
                }
                CrashLogger.log("AppLauncher: LSApplicationWorkspace.openApplication returned false for \(bundleID)")
            } else {
                CrashLogger.trace("AppLauncher: LSApplicationWorkspace class unavailable")
            }
        }

        // 2. `open` command (rootless /var/jb/usr/bin/open first). Accepts a
        //    bundle id or a .app path. The tool calls LSApplicationWorkspace
        //    internally, so there is no "wants to open" prompt.
        let openArg = app.bundleIdentifier ?? app.url.path
        if openViaCommandLine(arg: openArg) {
            CrashLogger.log("AppLauncher: open command spawned with \(openArg)")
            completion(true)
            return
        }
        CrashLogger.log("AppLauncher: all launch paths failed for \(app.name)")

        completion(false)
    }

    /// Try launching via the `open` tool present on jailbroken devices.
    /// Uses posix_spawn (Process/NSTask is unavailable to iOS apps).
    /// `arg` may be a bundle identifier or a .app path.
    private static func openViaCommandLine(arg: String) -> Bool {
        let candidates = [
            "/var/jb/usr/bin/open",
            "/usr/bin/open",
        ]
        for tool in candidates {
            guard FileManager.default.isExecutableFile(atPath: tool) else { continue }
            var pid: pid_t = 0
            let argv: [UnsafeMutablePointer<CChar>?] = [
                strdup(tool),
                strdup(arg),
                nil,
            ]
            let result = posix_spawn(&pid, tool, nil, nil, argv, nil)
            for p in argv where p != nil { free(p) }
            CrashLogger.log("AppLauncher: posix_spawn(\(tool) \(arg)) = \(result) pid=\(pid)")
            return result == 0
        }
        CrashLogger.trace("AppLauncher: no open binary found in candidate paths")
        return false
    }

    static func revealInSystemApp(_ app: InstalledApp) {
        // iOS has no Finder. On a jailbroken device we surface the bundle path
        // through the document interaction controller so the user can open it
        // with a file-capable app, mirroring "在 Finder 中显示" as closely as
        // the platform allows.
        let url = app.url
        DispatchQueue.main.async {
            guard let scene = UIApplication.shared.connectedScenes
                .compactMap({ $0 as? UIWindowScene })
                .first(where: { $0.activationState == .foregroundActive }),
                  let root = scene.keyWindow?.rootViewController else {
                return
            }
            let interaction = UIDocumentInteractionController(url: url)
            interaction.presentOpenInMenu(from: .zero, in: root.view, animated: true)
        }
    }
}
