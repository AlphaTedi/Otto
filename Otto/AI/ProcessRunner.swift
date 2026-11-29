import Foundation

/// Runs one command to completion off the main actor: stdin in, stdout and
/// stderr out, killed at `timeout` or when the calling task is cancelled.
enum ProcessRunner {
    struct Result: Sendable {
        var status: Int32
        var stdout: String
        var stderr: String
        var timedOut = false
    }

    nonisolated static func run(_ path: String, _ arguments: [String], stdin: String? = nil,
                                directory: URL? = nil, timeout: TimeInterval) async -> Result {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        if let directory { process.currentDirectoryURL = directory }
        let input = Pipe(), output = Pipe(), errors = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors

        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Result, Never>) in
                // Both pipes are drained as they fill: a tool that writes more
                // than a pipe buffer would otherwise never exit.
                let group = DispatchGroup()
                let out = DataBox(), err = DataBox()
                group.enter()
                DispatchQueue.global().async { out.data = output.fileHandleForReading.readDataToEndOfFile(); group.leave() }
                group.enter()
                DispatchQueue.global().async { err.data = errors.fileHandleForReading.readDataToEndOfFile(); group.leave() }

                let timedOut = LockedFlag()
                process.terminationHandler = { finished in
                    group.notify(queue: .global()) {
                        continuation.resume(returning: Result(
                            status: finished.terminationStatus,
                            stdout: String(decoding: out.data, as: UTF8.self),
                            stderr: String(decoding: err.data, as: UTF8.self),
                            timedOut: timedOut.value))
                    }
                }
                do {
                    try process.run()
                } catch {
                    try? output.fileHandleForWriting.close()
                    try? errors.fileHandleForWriting.close()
                    group.notify(queue: .global()) {
                        continuation.resume(returning: Result(status: -1, stdout: "", stderr: error.localizedDescription))
                    }
                    return
                }
                if let stdin { input.fileHandleForWriting.write(Data(stdin.utf8)) }
                try? input.fileHandleForWriting.close()
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                    guard process.isRunning else { return }
                    timedOut.set()
                    process.terminate()
                }
            }
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
    }
}

/// Written once by its reader, read after the group is done.
private final class DataBox: @unchecked Sendable { var data = Data() }

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false
    var value: Bool { lock.lock(); defer { lock.unlock() }; return flag }
    func set() { lock.lock(); flag = true; lock.unlock() }
}
