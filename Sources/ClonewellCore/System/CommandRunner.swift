import Foundation

/// Runs a system tool and collects its output. Used for `hdiutil`, `diskutil`, `tmutil`,
/// `mount_apfs` and `asr`, never with a shell.
public struct CommandResult: Sendable {
    public var status: Int32
    public var output: String
    public var error: String
    public var succeeded: Bool { status == 0 }
}

public enum CommandRunner {
    /// Runs `tool` with `arguments` and waits. `onLine` receives output lines as they arrive.
    @discardableResult
    public static func run(_ tool: String, _ arguments: [String], input: String? = nil,
                           cancel: CancellationFlag? = nil,
                           onLine: (@Sendable (String) -> Void)? = nil) throws -> CommandResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        let out = Pipe()
        let err = Pipe()
        process.standardOutput = out
        process.standardError = err
        let stdin = Pipe()
        process.standardInput = input == nil ? FileHandle.nullDevice : stdin

        let collected = LineCollector(onLine: onLine)
        let errData = LineCollector(onLine: nil)
        try process.run()
        // Each pipe is read to its end on its own thread, in order, so no output is lost or reordered.
        let group = DispatchGroup()
        for (pipe, collector) in [(out, collected), (err, errData)] {
            group.enter()
            DispatchQueue.global(qos: .utility).async {
                let handle = pipe.fileHandleForReading
                while true {
                    let data = handle.availableData
                    if data.isEmpty { break }
                    collector.appendOut(data)
                }
                group.leave()
            }
        }
        if let input {
            stdin.fileHandleForWriting.write(Data(input.utf8))
            try? stdin.fileHandleForWriting.close()
        }
        while process.isRunning {
            if cancel?.isCancelled == true { process.terminate() }
            usleep(50_000)
        }
        process.waitUntilExit()
        group.wait()
        collected.flush()
        return CommandResult(status: process.terminationStatus, output: collected.text, error: errData.text)
    }
}

private final class LineCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = Data()
    private var all = Data()
    private let onLine: (@Sendable (String) -> Void)?

    init(onLine: (@Sendable (String) -> Void)?) { self.onLine = onLine }

    func appendOut(_ data: Data) {
        lock.lock()
        all.append(data)
        buffer.append(data)
        var lines: [String] = []
        while let index = buffer.firstIndex(where: { $0 == 10 || $0 == 13 }) {
            let line = String(decoding: buffer[buffer.startIndex..<index], as: UTF8.self)
            buffer.removeSubrange(buffer.startIndex...index)
            if !line.isEmpty { lines.append(line) }
        }
        lock.unlock()
        if let onLine { lines.forEach(onLine) }
    }

    func flush() {
        lock.lock()
        let rest = String(decoding: buffer, as: UTF8.self)
        buffer.removeAll()
        lock.unlock()
        if !rest.isEmpty { onLine?(rest) }
    }

    var text: String {
        lock.lock()
        defer { lock.unlock() }
        return String(decoding: all, as: UTF8.self)
    }
}
