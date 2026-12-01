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
