import Foundation

enum UsageRefreshOutput {
    /// Account updates precede the final usage JSON. Older collectors only emit the latter.
    static func read(from pipe: FileHandle, onQuota: (Data) -> Void) -> Data {
        let prefix = Data("antigravity\t".utf8)
        var line = Data()
        var result = Data()
        func acceptLine() {
            if line.starts(with: prefix) {
                onQuota(Data(line.dropFirst(prefix.count)))
            } else {
                result.append(line)
                result.append(0x0A)
            }
            line.removeAll(keepingCapacity: true)
        }
        while true {
            let chunk = pipe.availableData
            if chunk.isEmpty { break }
            var start = chunk.startIndex
            while start < chunk.endIndex {
                // The final JSON object can be large. Forward its bytes without making a second line buffer.
                if line.isEmpty && chunk[start] == 0x7B {
                    result.append(contentsOf: chunk[start...])
                    result.append(pipe.readDataToEndOfFile())
                    return result
                }
                guard let newline = chunk[start...].firstIndex(of: 0x0A) else {
                    line.append(contentsOf: chunk[start...])
                    break
                }
                line.append(contentsOf: chunk[start..<newline])
                acceptLine()
                start = chunk.index(after: newline)
            }
        }
        if !line.isEmpty { acceptLine() }
        return result
    }
}

/// Drain stderr while the caller consumes streaming stdout. Either OS pipe can fill first.
final class CollectorPipeReader: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.tokei.collector.stderr", qos: .utility)
    private var bytes = Data()

    private init(stderr handle: FileHandle) {
        queue.async { self.bytes = handle.readDataToEndOfFile() }
    }

    static func read(stdout: FileHandle, stderr: FileHandle, readOutput: ((FileHandle) -> Data)? = nil)
        -> (stdout: Data, stderr: Data) {
        let errors = CollectorPipeReader(stderr: stderr)
        let output = readOutput?(stdout) ?? stdout.readDataToEndOfFile()
        return (output, errors.queue.sync { errors.bytes })
    }
}
