import UIKit
import Darwin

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
        // The class lives in CoreServices.framework but linking the .tbd stub
        // is not always enough for the runtime to register the ObjC class, so
        // explicitly dlopen the candidate images first.
        let dylibCandidates = [
            "/System/Library/Frameworks/CoreServices.framework/CoreServices",
            "/System/Library/Frameworks/MobileCoreServices.framework/MobileCoreServices",
            "/System/Library/PrivateFrameworks/LSFoundation.framework/LSFoundation",
            "/System/Library/PrivateFrameworks/CoreServices.framework/CoreServices"
        ]
        for path in dylibCandidates {
            if let handle = dlopen(path, RTLD_LAZY | RTLD_NOLOAD) {
                CrashLogger.trace("AppLauncher: \(path) already loaded")
                dlclose(handle)
            } else if let handle = dlopen(path, RTLD_LAZY) {
                CrashLogger.log("AppLauncher: dlopen \(path) ok")
                dlclose(handle)
            }
        }
        if let cls = NSClassFromString(className) as? NSObject.Type {
            CrashLogger.trace("AppLauncher: LSApplicationWorkspace class found")
            let instance = cls.init()
            let selector = NSSelectorFromString("defaultWorkspace")
            if instance.responds(to: selector) {
                let workspace = instance.perform(selector)?.takeUnretainedValue()
                return workspace as? LSApplicationWorkspaceProtocol
            }
            CrashLogger.log("AppLauncher: class found but does not respond to defaultWorkspace")
        } else {
            CrashLogger.log("AppLauncher: LSApplicationWorkspace STILL unavailable after dlopen")
        }
        return nil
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

        guard let bundleID = app.bundleIdentifier else {
            CrashLogger.log("AppLauncher: no bundleID for \(app.name)")
            completion(false)
            return
        }

        // 1. LSApplicationWorkspace.openApplication(by bundle id) — no prompt.
        if let workspace = LSApplicationWorkspaceStub.defaultWorkspace() {
            CrashLogger.trace("AppLauncher: have LSApplicationWorkspace, calling openApplication")
            if workspace.openApplication(withBundleIdentifier: bundleID) {
                CrashLogger.log("AppLauncher: LSApplicationWorkspace opened \(bundleID)")
                completion(true)
                return
            }
            CrashLogger.log("AppLauncher: LSApplicationWorkspace.openApplication returned false for \(bundleID)")
        } else {
            CrashLogger.trace("AppLauncher: LSApplicationWorkspace unavailable")
        }

        // 2. SBSLaunchApplicationWithIdentifier (SpringBoardServices C API).
        if openViaSBS(bundleID: bundleID) {
            CrashLogger.log("AppLauncher: SBS launched \(bundleID)")
            completion(true)
            return
        }

        // 3. `open` command (rootless /var/jb/usr/bin/open first). Accepts a
        //    bundle id or a .app path.
        if openViaCommandLine(arg: bundleID) {
            CrashLogger.log("AppLauncher: open command spawned with \(bundleID)")
            completion(true)
            return
        }
        CrashLogger.log("AppLauncher: all launch paths failed for \(app.name)")

        completion(false)
    }

    /// Launch via SBSLaunchApplicationWithIdentifier (SpringBoardServices).
    /// Returns the C function result (0 on success).
    @discardableResult
    private static func openViaSBS(bundleID: String) -> Bool {
        let sym = "SBSLaunchApplicationWithIdentifier"
        guard let handle = dlopen("/System/Library/PrivateFrameworks/SpringBoardServices.framework/SpringBoardServices", RTLD_LAZY),
              let raw = dlsym(handle, sym) else {
            CrashLogger.log("AppLauncher: SBS symbol \(sym) not found")
            return false
        }
        typealias SBSLaunchFn = @convention(c) (NSString, Bool) -> Int32
        let fn = unsafeBitCast(raw, to: SBSLaunchFn.self)
        let result = fn(bundleID as NSString, false)
        CrashLogger.log("AppLauncher: \(sym)(\(bundleID)) = \(result)")
        return result == 0
    }

    /// Try launching via the `open` tool present on jailbroken devices.
    /// Uses posix_spawn (Process/NSTask is unavailable to iOS apps).
    /// `arg` may be a bundle identifier or a .app path.
    private static func openViaCommandLine(arg: String) -> Bool {
        // Absolute-path candidates first.
        let candidates = [
            "/var/jb/usr/bin/open",
            "/var/jb/bin/open",
            "/usr/bin/open",
            "/usr/local/bin/open"
        ]
        for tool in candidates {
            guard FileManager.default.isExecutableFile(atPath: tool) else { continue }
            if spawnTool(tool, args: [arg]) { return true }
        }
        // Fallback: resolve `open` through the shell's PATH (Dopamine adds
        // /var/jb/usr/bin to PATH for shells). sh -c "open <arg>".
        CrashLogger.trace("AppLauncher: no absolute open path; trying sh -c open")
        return spawnTool("/bin/sh", args: ["-c", "open \(shellQuote(arg))"])
    }

    @discardableResult
    private static func spawnTool(_ tool: String, args: [String]) -> Bool {
        var pid: pid_t = 0
        var argv: [UnsafeMutablePointer<CChar>?] = [strdup(tool)]
        for a in args { argv.append(strdup(a)) }
        argv.append(nil)
        let result = posix_spawn(&pid, tool, nil, nil, argv, nil)
        for p in argv where p != nil { free(p) }
        CrashLogger.log("AppLauncher: posix_spawn(\(tool) \(args.joined(separator: " "))) = \(result) pid=\(pid)")
        return result == 0
    }

    private static func shellQuote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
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
