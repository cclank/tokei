import Foundation

enum ProjectTrailOutput {
    /// The first line is the project list. An older collector includes its ports in that list.
    static func readPorts(from output: FileHandle, receiveRows: (Data) -> Void) -> Data {
        var rows = Data()
        while true {
            let chunk = output.availableData
            if chunk.isEmpty {
                if !rows.isEmpty { receiveRows(rows) }
                return Data()
            }
            if let newline = chunk.firstIndex(of: 0x0A) {
                rows.append(contentsOf: chunk[..<newline])
                receiveRows(rows)
                var ports = Data(chunk.suffix(from: chunk.index(after: newline)))
                ports.append(output.readDataToEndOfFile())
                return ports
            }
            rows.append(chunk)
        }
    }
}
