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
    ///    runtime exposes it (requires lsd entitlements, often unavailable).
    /// 2. The `open` command-line tool on a jailbroken device (rootless path
    ///    /var/jb/usr/bin/open, falls back to system /usr/bin/open). No
    ///    entitlements needed.
    /// 3. The bundle's own URL schemes resolved through UIApplication.open.
    /// 4. Give up.
    static func open(_ app: InstalledApp, completion: @escaping (Bool) -> Void) {
        if let bundleID = app.bundleIdentifier,
           let workspace = LSApplicationWorkspaceStub.defaultWorkspace(),
           workspace.openApplication(withBundleIdentifier: bundleID) {
            completion(true)
            return
        }

        if let bundleID = app.bundleIdentifier, openViaCommandLine(bundleID: bundleID) {
            completion(true)
            return
        }

        if let scheme = primaryURLScheme(for: app.url),
           let url = URL(string: scheme + "://"),
           UIApplication.shared.canOpenURL(url) {
            UIApplication.shared.open(url, options: [:]) { success in
                completion(success)
            }
            return
        }

        completion(false)
    }

    /// Try launching via the `open` tool present on jailbroken devices.
    /// Uses posix_spawn (Process/NSTask is unavailable to iOS apps).
    private static func openViaCommandLine(bundleID: String) -> Bool {
        let candidates = [
            "/var/jb/usr/bin/open",
            "/usr/bin/open",
        ]
        guard let tool = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            return false
        }
        var pid: pid_t = 0
        let argv: [UnsafeMutablePointer<CChar>?] = [
            strdup(tool),
            strdup(bundleID),
            nil,
        ]
        let result = posix_spawn(&pid, tool, nil, nil, argv, nil)
        for p in argv where p != nil { free(p) }
        return result == 0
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

    private static func primaryURLScheme(for appURL: URL) -> String? {
        guard let bundle = Bundle(url: appURL),
              let info = bundle.infoDictionary else {
            return nil
        }

        if let types = info["CFBundleURLTypes"] as? [[String: Any]] {
            for type in types {
                if let schemes = type["CFBundleURLSchemes"] as? [String],
                   let scheme = schemes.first {
                    return scheme
                }
            }
        }
        return nil
    }
}
