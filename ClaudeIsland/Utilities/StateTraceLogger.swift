//
//  StateTraceLogger.swift
//  ClaudeIsland
//
//  Lightweight file sink for SessionStore phase transitions. Bridges OSLog
//  (which doesn't write a file the user can grep) to a rotating log under
//  ~/Library/Logs/VibeNotch/state.log so we can reconstruct what state the
//  app was in when reproducing a bug.
//

import Foundation
import os.log

/// Append-only file-backed logger for state-machine traces.
/// Thread-safe: a single serial queue guards both the file handle and the
/// rotation check. Mirrored to OSLog so live debugging through Console.app
/// continues to work.
final class StateTraceLogger: @unchecked Sendable {
    static let shared = StateTraceLogger()

    /// Cap a single log at ~2 MB before rotating to .1 (kept) and starting fresh.
    private static let maxBytes: UInt64 = 2 * 1024 * 1024

    private let queue = DispatchQueue(label: "com.claudeisland.statetrace", qos: .utility)
    private let fileURL: URL
    private let rotatedURL: URL
    private let osLog = AppLogger.sessions
    private let dateFormatter: ISO8601DateFormatter
    private var handle: FileHandle?

    private init() {
        let logsDir = FileManager.default
            .urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Logs/VibeNotch", isDirectory: true)
        self.fileURL = logsDir.appendingPathComponent("state.log")
        self.rotatedURL = logsDir.appendingPathComponent("state.log.1")
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        self.dateFormatter = formatter

        try? FileManager.default.createDirectory(at: logsDir, withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: fileURL.path) {
            FileManager.default.createFile(atPath: fileURL.path, contents: nil)
        }
        self.handle = try? FileHandle(forWritingTo: fileURL)
        try? handle?.seekToEnd()
    }

    /// Record a SessionPhase transition. Called from SessionStore.process()
    /// after every event has been applied — see `process` for the diff loop.
    func transition(sessionId: String, from old: String, to new: String, event: String) {
        let line = "[\(dateFormatter.string(from: Date()))] \(sessionId.prefix(8)) \(old) → \(new) (\(event))\n"
        osLog.info("\(sessionId.prefix(8), privacy: .public): \(old, privacy: .public) → \(new, privacy: .public) (\(event, privacy: .public))")
        write(line)
    }

    /// Generic info line — for non-transition events worth keeping in the trace.
    func info(_ message: String) {
        let line = "[\(dateFormatter.string(from: Date()))] \(message)\n"
        osLog.info("\(message, privacy: .public)")
        write(line)
    }

    private func write(_ line: String) {
        queue.async { [weak self] in
            guard let self = self, let data = line.data(using: .utf8) else { return }
            self.rotateIfNeeded()
            try? self.handle?.write(contentsOf: data)
        }
    }

    private func rotateIfNeeded() {
        let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path)
        let size = (attrs?[.size] as? UInt64) ?? 0
        guard size >= Self.maxBytes else { return }

        try? handle?.close()
        try? FileManager.default.removeItem(at: rotatedURL)
        try? FileManager.default.moveItem(at: fileURL, to: rotatedURL)
        FileManager.default.createFile(atPath: fileURL.path, contents: nil)
        handle = try? FileHandle(forWritingTo: fileURL)
    }
}
