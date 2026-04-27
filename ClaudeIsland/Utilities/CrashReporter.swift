//
//  CrashReporter.swift
//  ClaudeIsland
//
//  Lightweight local crash recorder. No external dependency (no
//  PLCrashReporter / Sentry) — installs Foundation's uncaught-exception
//  handler plus a few signal handlers and writes a short report to
//  ~/Library/Logs/VibeNotch/CrashReports/<timestamp>.log.
//
//  This is NOT a full mach-port-based crash reporter. It catches:
//  - NSException uncaught (typical Swift/ObjC crashes)
//  - SIGABRT, SIGILL, SIGSEGV, SIGFPE, SIGBUS, SIGTRAP signals
//
//  It does NOT catch async memory corruption that leaves the signal handler
//  itself broken. For production telemetry, swap to PLCrashReporter later.
//

import Darwin
import Foundation

enum CrashReporter {
    /// Install handlers. Idempotent — second call is a no-op.
    static func install() {
        guard !installed else { return }
        installed = true

        ensureCrashDirExists()

        NSSetUncaughtExceptionHandler { exception in
            CrashReporter.write(
                kind: "NSException",
                summary: "\(exception.name.rawValue): \(exception.reason ?? "<no reason>")",
                stack: exception.callStackSymbols
            )
        }

        for sig in trappedSignals {
            signal(sig) { signo in
                CrashReporter.write(
                    kind: "Signal",
                    summary: "Fatal signal \(signo) (\(CrashReporter.name(for: signo)))",
                    stack: Thread.callStackSymbols
                )
                // Re-raise with default handler so the OS still produces its
                // own crash report and the app actually terminates.
                signal(signo, SIG_DFL)
                raise(signo)
            }
        }
    }

    // MARK: - Internals

    private static var installed = false
    private static let trappedSignals: [Int32] = [SIGABRT, SIGILL, SIGSEGV, SIGFPE, SIGBUS, SIGTRAP]

    private static var crashDir: URL {
        FileManager.default
            .urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Logs/VibeNotch/CrashReports", isDirectory: true)
    }

    private static func ensureCrashDirExists() {
        try? FileManager.default.createDirectory(at: crashDir, withIntermediateDirectories: true)
    }

    private static func write(kind: String, summary: String, stack: [String]) {
        let timestamp = ISO8601DateFormatter().string(from: Date())
        let bundleVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let osVersion = Foundation.ProcessInfo.processInfo.operatingSystemVersionString

        var body = "Vibe Notch crash report\n"
        body += "Timestamp:   \(timestamp)\n"
        body += "App version: \(bundleVersion)\n"
        body += "macOS:       \(osVersion)\n"
        body += "Kind:        \(kind)\n"
        body += "Summary:     \(summary)\n\n"
        body += "Stack:\n"
        for line in stack { body += "  \(line)\n" }

        let file = crashDir.appendingPathComponent("\(timestamp.replacingOccurrences(of: ":", with: "-")).log")
        try? body.write(to: file, atomically: true, encoding: .utf8)
    }

    private static func name(for signo: Int32) -> String {
        switch signo {
        case SIGABRT: return "SIGABRT"
        case SIGILL: return "SIGILL"
        case SIGSEGV: return "SIGSEGV"
        case SIGFPE: return "SIGFPE"
        case SIGBUS: return "SIGBUS"
        case SIGTRAP: return "SIGTRAP"
        default: return "?"
        }
    }
}
