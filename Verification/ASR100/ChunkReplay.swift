import Foundation

// Audio.swift from the pinned release supplies AudioStream and Microphone.file.
let now = { ProcessInfo.processInfo.systemUptime }
struct VoiceError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

@main
enum ChunkReplay {
    struct Input: Decodable { let tag: String; let file: String }
    struct Part: Encodable { let start: Int; let frames: Int; let voiced: Bool }
    struct Result: Encodable { let tag: String; let parts: [Part] }

    static func main() throws {
        let list = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
        let inputs = try JSONDecoder().decode([Input].self, from: list)
        var results: [Result] = []
        for input in inputs {
            let samples = try Microphone.file(URL(fileURLWithPath: input.file))
            let stream = AudioStream()
            var parts: [Part] = []
            var offset = 0
            func record(_ chunk: [Float]?) {
                guard let chunk, !chunk.isEmpty else { return }
                // Session.enqueue discards <100 ms and samples below its voice threshold.
                let voiced = chunk.count >= 1600 && chunk.contains { abs($0) > 0.003 }
                parts.append(Part(start: offset, frames: chunk.count, voiced: voiced))
                offset += chunk.count
            }
            samples.withUnsafeBufferPointer { buffer in
                // 24 meter callbacks at 60 Hz correspond to 6400 samples at 16 kHz.
                for start in stride(from: 0, to: samples.count, by: 6400) {
                    let end = min(start + 6400, samples.count)
                    stream.append(UnsafeBufferPointer(rebasing: buffer[start..<end]))
                    if end - start == 6400 { record(stream.chunk(final: false)) }
                }
            }
            record(stream.chunk(final: true))
            precondition(offset == samples.count)
            results.append(Result(tag: input.tag, parts: parts))
        }
        FileHandle.standardOutput.write(try JSONEncoder().encode(results))
    }
}
