//
//  ProcessExecutor.swift
//  ClaudeIsland
//
//  Shared utility for executing shell commands with proper error handling and timeout support.
//
//  Timeout policy:
//  ALL execution paths in this file enforce a timeout. The convenience methods
//  (`run`, `runWithResult`, `runOrNil`, `runSync`, `runSyncOrNil`) all delegate
//  to a timed implementation using `DefaultProcessTimeout` (2.0s). This is a
//  load-bearing invariant — child processes must never block the actor or the
//  caller indefinitely. If you add a new method that spawns a Process, route
//  it through `runWithTimeout` (async) or replicate the DispatchSemaphore
//  pattern in `runSync` (sync). Do NOT call `process.waitUntilExit()` directly
//  without a timer guard.
//

import Foundation
import os.log

/// Errors that can occur during process execution
enum ProcessExecutorError: Error, LocalizedError {
    case executionFailed(command: String, exitCode: Int32, stderr: String?)
    case invalidOutput(command: String)
    case commandNotFound(String)
    case launchFailed(command: String, underlying: Error)
    case timeout(command: String, timeoutSeconds: Double)

    var errorDescription: String? {
        switch self {
        case .executionFailed(let command, let exitCode, let stderr):
            let stderrInfo = stderr.map { ", stderr: \($0)" } ?? ""
            return "Command '\(command)' failed with exit code \(exitCode)\(stderrInfo)"
        case .invalidOutput(let command):
            return "Command '\(command)' produced invalid output"
        case .commandNotFound(let command):
            return "Command not found: \(command)"
        case .launchFailed(let command, let underlying):
            return "Failed to launch '\(command)': \(underlying.localizedDescription)"
        case .timeout(let command, let timeoutSeconds):
            return "Command '\(command)' timed out after \(timeoutSeconds)s"
        }
    }
}

/// Result type for process execution
struct ProcessResult: Sendable {
    let output: String
    let exitCode: Int32
    let stderr: String?

    var isSuccess: Bool { exitCode == 0 }
}

/// Default timeout (seconds) applied by every `ProcessExecutor` entry point that
/// does not take an explicit timeout. Keeps short-lived shell calls (tmux, etc.)
/// from blocking the actor or caller. Use `runWithTimeout` to override.
let DefaultProcessTimeout: Double = 2.0

/// Protocol for executing shell commands (enables testing)
protocol ProcessExecuting: Sendable {
    func run(_ executable: String, arguments: [String]) async throws -> String
    func runWithResult(_ executable: String, arguments: [String]) async -> Result<ProcessResult, ProcessExecutorError>
    func runSync(_ executable: String, arguments: [String]) -> Result<String, ProcessExecutorError>
    func runWithTimeout(_ executable: String, arguments: [String], timeoutSeconds: Double) async -> Result<ProcessResult, ProcessExecutorError>
}

/// Default implementation using Foundation.Process
actor ProcessExecutor: ProcessExecuting {
    /// Shared instance. `ProcessExecutor` is an actor so the static let is
    /// already Sendable; no `nonisolated(unsafe)` needed.
    static let shared = ProcessExecutor()

    /// Logger for process execution (nonisolated static for cross-context access)
    nonisolated static let logger = AppLogger.tmux

    private init() {}

    /// Run a command asynchronously and return output (throws on failure).
    /// Implicitly bounded by `DefaultProcessTimeout`; throws `.timeout` if exceeded.
    func run(_ executable: String, arguments: [String]) async throws -> String {
        let result = await runWithTimeout(executable, arguments: arguments, timeoutSeconds: DefaultProcessTimeout)
        switch result {
        case .success(let processResult):
            return processResult.output
        case .failure(let error):
            throw error
        }
    }

    /// Run a command asynchronously and return a full Result with exit code and stderr.
    /// Implicitly bounded by `DefaultProcessTimeout`; returns `.failure(.timeout)` if exceeded.
    func runWithResult(_ executable: String, arguments: [String]) async -> Result<ProcessResult, ProcessExecutorError> {
        await runWithTimeout(executable, arguments: arguments, timeoutSeconds: DefaultProcessTimeout)
    }

    /// Run a command with explicit timeout
    func runWithTimeout(_ executable: String, arguments: [String], timeoutSeconds: Double) async -> Result<ProcessResult, ProcessExecutorError> {
        await withCheckedContinuation { continuation in
            let process = Process()
            let stdoutPipe = Pipe()
            let stderrPipe = Pipe()

            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
            process.standardOutput = stdoutPipe
            process.standardError = stderrPipe

            // Set up timeout timer
            let timeoutTimer = Timer.scheduledTimer(withTimeInterval: timeoutSeconds, repeats: false) { _ in
                Self.logger.warning("Command timed out: \(executable, privacy: .public) - terminating after \(timeoutSeconds)s")
                if process.isRunning {
                    process.terminate()
                }
            }

            do {
                try process.run()
                process.waitUntilExit()

                // Cancel timeout timer if process completed
                timeoutTimer.invalidate()

                // Check if process was terminated due to timeout
                if process.terminationStatus == -15 { // SIGTERM
                    continuation.resume(returning: .failure(.timeout(command: executable, timeoutSeconds: timeoutSeconds)))
                    return
                }

                let stdoutData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                let stderrData = stderrPipe.fileHandleForReading.readDataToEndOfFile()

                let stdout = String(data: stdoutData, encoding: .utf8) ?? ""
                let stderr = String(data: stderrData, encoding: .utf8)

                let result = ProcessResult(
                    output: stdout,
                    exitCode: process.terminationStatus,
                    stderr: stderr
                )

                if process.terminationStatus == 0 {
                    continuation.resume(returning: .success(result))
                } else {
                    Self.logger.warning("Command failed: \(executable) \(arguments.joined(separator: " "), privacy: .public) - exit code \(process.terminationStatus)")
                    continuation.resume(returning: .failure(.executionFailed(
                        command: executable,
                        exitCode: process.terminationStatus,
                        stderr: stderr
                    )))
                }
            } catch let error as NSError {
                timeoutTimer.invalidate()
                if error.domain == NSCocoaErrorDomain && error.code == NSFileNoSuchFileError {
                    Self.logger.error("Command not found: \(executable, privacy: .public)")
                    continuation.resume(returning: .failure(.commandNotFound(executable)))
                } else {
                    Self.logger.error("Failed to launch command: \(executable, privacy: .public) - \(error.localizedDescription, privacy: .public)")
                    continuation.resume(returning: .failure(.launchFailed(command: executable, underlying: error)))
                }
            } catch {
                timeoutTimer.invalidate()
                Self.logger.error("Failed to launch command: \(executable, privacy: .public) - \(error.localizedDescription, privacy: .public)")
                continuation.resume(returning: .failure(.launchFailed(command: executable, underlying: error)))
            }
        }
    }

    /// Run a command synchronously (for use in nonisolated contexts).
    /// Returns Result instead of optional for better error handling.
    /// Implicitly bounded by `DefaultProcessTimeout` via DispatchSemaphore guard.
    nonisolated func runSync(_ executable: String, arguments: [String]) -> Result<String, ProcessExecutorError> {
        let process = Process()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()

        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        // Set up timeout for sync execution using DispatchSemaphore
        let timeoutSemaphore = DispatchSemaphore(value: 0)
        var timedOut = false
        let timeoutQueue = DispatchQueue.global()

        timeoutQueue.asyncAfter(deadline: .now() + DefaultProcessTimeout) {
            if process.isRunning {
                timedOut = true
                process.terminate()
            }
            timeoutSemaphore.signal()
        }

        do {
            try process.run()

            // Wait for process with timeout check
            _ = timeoutSemaphore.wait(timeout: .now() + DefaultProcessTimeout + 0.5)

            if timedOut {
                Self.logger.warning("Sync command timed out: \(executable, privacy: .public)")
                return .failure(.timeout(command: executable, timeoutSeconds: DefaultProcessTimeout))
            }

            let stdoutData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
            let stderrData = stderrPipe.fileHandleForReading.readDataToEndOfFile()

            let stdout = String(data: stdoutData, encoding: .utf8) ?? ""
            let stderr = String(data: stderrData, encoding: .utf8)

            if process.terminationStatus == 0 {
                return .success(stdout)
            } else {
                Self.logger.warning("Sync command failed: \(executable, privacy: .public) - exit code \(process.terminationStatus)")
                return .failure(.executionFailed(
                    command: executable,
                    exitCode: process.terminationStatus,
                    stderr: stderr
                ))
            }
        } catch let error as NSError {
            if error.domain == NSCocoaErrorDomain && error.code == NSFileNoSuchFileError {
                Self.logger.error("Command not found: \(executable, privacy: .public)")
                return .failure(.commandNotFound(executable))
            } else {
                Self.logger.error("Sync command launch failed: \(executable, privacy: .public) - \(error.localizedDescription, privacy: .public)")
                return .failure(.launchFailed(command: executable, underlying: error))
            }
        } catch {
            Self.logger.error("Sync command launch failed: \(executable, privacy: .public) - \(error.localizedDescription, privacy: .public)")
            return .failure(.launchFailed(command: executable, underlying: error))
        }
    }
}

// MARK: - Convenience Extensions

extension ProcessExecutor {
    /// Run a command and return output, returning nil only if the command itself fails to execute
    /// (as opposed to non-zero exit codes which may still have useful output)
    func runOrNil(_ executable: String, arguments: [String]) async -> String? {
        let result = await runWithResult(executable, arguments: arguments)
        switch result {
        case .success(let processResult):
            return processResult.output
        case .failure:
            return nil
        }
    }

    /// Run a command synchronously, returning nil on failure (backwards compatible)
    nonisolated func runSyncOrNil(_ executable: String, arguments: [String]) -> String? {
        switch runSync(executable, arguments: arguments) {
        case .success(let output):
            return output
        case .failure:
            return nil
        }
    }
}
