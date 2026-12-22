import Foundation

extension FileHandle {
    /// Lines from a pipe, read on a thread of their own. `FileHandle.bytes` is unsafe here: all of its readers share
    /// one actor and block it, so the endless now-playing pipe would starve every other pipe in the app.
    func lineStream() -> AsyncStream<String> {
        AsyncStream { out in
            Thread.detachNewThread {
                var buffer = Data()
                while case let chunk = self.availableData, !chunk.isEmpty {
                    buffer.append(chunk)
                    while let end = buffer.firstIndex(of: 0x0A) {
                        out.yield(String(decoding: buffer[buffer.startIndex..<end], as: UTF8.self))
                        buffer = Data(buffer[(end + 1)...])
                    }
                }
                out.finish()
            }
        }
    }
}
