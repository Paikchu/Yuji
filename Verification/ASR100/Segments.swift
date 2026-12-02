import Foundation

let now = { ProcessInfo.processInfo.systemUptime }
struct VoiceError: Error { init(_ message: String) {} }

@main enum Segments {
  struct Input: Decodable { let tag: String; let file: String }
  struct Part: Encodable { let start: Int; let end: Int; let polledAt: Int; let reason: String }
  struct Result: Encodable { let id: String; let frames: Int; let parts: [Part] }

  static func main() throws {
    let inputs = try JSONDecoder().decode([Input].self, from: Data(contentsOf:
      URL(fileURLWithPath: CommandLine.arguments[1])))
    for input in inputs {
      let samples = try Microphone.file(URL(fileURLWithPath: input.file))
      let stream = AudioStream()
      var parts: [Part] = []
      func record(_ data: [Float], start: Int, clock: Int, reason: String) {
        let end = start + data.count
        precondition(samples[start..<end].elementsEqual(data))
        parts.append(Part(start: start, end: end, polledAt: clock, reason: reason))
      }
      let block = AudioStream.sampleRate / 10
      for start in stride(from: 0, to: samples.count, by: block) {
        let end = min(start + block, samples.count)
        samples[start..<end].withUnsafeBufferPointer { stream.append($0) }
        if end < samples.count, let audio = stream.chunk(final: false) {
          record(audio, start: stream.benchmarkRemoved - audio.count, clock: end, reason: "pause")
        }
      }
      if let audio = stream.chunk(final: true) {
        record(audio, start: stream.benchmarkRemoved, clock: samples.count, reason: "tail")
      }
      let result = Result(id: input.tag, frames: samples.count, parts: parts)
      print(String(decoding: try JSONEncoder().encode(result), as: UTF8.self))
    }
  }
}
