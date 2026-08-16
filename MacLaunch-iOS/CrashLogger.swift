import Foundation
import UIKit

// Minimal runtime logger that writes a trace to the device filesystem so we can
// diagnose launch crashes on jailbroken/TrollStore devices where the system
// crash reporter (os_log / .ips) often does not produce a report for the app.
//
// We pick a writable path from several candidates (rootless jailbreak overlay,
// TrollStore container, /tmp) and append a single line per event, flushed
// immediately. We also install an uncaught-exception handler and a set of
// signal handlers so a fatal abort still writes the frame before dying.

enum CrashLogger {
    private static let lock = NSLock()
    private static var path: String = ""

    static func logFileURL() -> URL? {
        let candidates: [String] = [
            // rootless jailbreak (Dopamine/Procursus): /var/jb -> procursus overlay
            "/var/jb/var/mobile/maclaunch.log",
            "/private/var/mobile/maclaunch.log",
            // sandbox container Documents (TrollStore apps have a container)
            NSHomeDirectory() + "/Documents/maclaunch.log",
            NSTemporaryDirectory() + "maclaunch.log",
        ]
        for candidate in candidates {
            let url = URL(fileURLWithPath: candidate)
            // try to create/truncate-test writability
            if ensureWritable(url) {
                return url
            }
        }
        return nil
    }

    private static func ensureWritable(_ url: URL) -> Bool {
        // Make parent dir if needed.
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // touch: open for appending, close. If it throws, not writable.
        guard FileManager.default.createFile(atPath: url.path, contents: nil, attributes: nil) else {
            // may already exist; check writability by appending empty
            if let h = try? FileHandle(forWritingTo: url) {
                h.closeFile()
                return true
            }
            return false
        }
        return true
    }

    static func setup() {
        lock.lock(); defer { lock.unlock() }
        if let url = logFileURL() {
            path = url.path
        }
        appendLine("=== MacLaunch log start ===", flush: true)
        appendLine("pid=\(ProcessInfo.processInfo.processIdentifier) uid=\(getuid()) home=\(NSHomeDirectory())", flush: true)
        appendLine("log file = \(path)", flush: true)

        installHandlers()
    }

    static func log(_ message: String) {
        appendLine(message, flush: true)
    }

    static func mark(_ message: String) {
        appendLine("[mark] \(message)", flush: true)
    }

    private static func appendLine(_ message: String, flush: Bool) {
        guard !path.isEmpty else { return }
        let stamp = ISO8601DateFormatter().string(from: Date())
        let line = "\(stamp) \(message)\n"
        if let data = line.data(using: .utf8) {
            if let h = try? FileHandle(forWritingTo: URL(fileURLWithPath: path)) {
                h.seekToEndOfFile()
                h.write(data)
                if flush { try? h.synchronize() }
                h.closeFile()
            }
        }
    }

    private static func installHandlers() {
        NSSetUncaughtExceptionHandler { exc in
            CrashLogger.log("UNCAUGHT EXCEPTION: \(exc.name.rawValue)")
            CrashLogger.log("reason: \(exc.reason ?? "")")
            let symbols = exc.callStackSymbols.joined(separator: "\n")
            CrashLogger.log("stack:\n\(symbols)")
        }
        for sig in [SIGABRT, SIGSEGV, SIGBUS, SIGILL, SIGTRAP, SIGFPE, SIGPIPE] {
            signal(sig) { s in
                CrashLogger.log("SIGNAL \(s) received — aborting")
                // Reset and re-raise so the default handler still produces a core/terminates.
                signal(s, SIG_DFL)
                raise(s)
            }
        }
        CrashLogger.log("handlers installed")
    }
}

// Entry trace markers called from app launch points.
extension CrashLogger {
    static func trace(_ name: String) {
        log("TRACE: \(name)")
    }
}
