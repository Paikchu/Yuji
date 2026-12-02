import AVFoundation
import Accelerate
import AudioToolbox
import SoundAnalysis

final class SpeechActivity: NSObject, SNResultsObserving {
  private let (detections, continuation) = AsyncThrowingStream<Void, Error>.makeStream(
    bufferingPolicy: .bufferingOldest(1))

  static func containsSpeech(in samples: [Float]) async throws -> Bool {
    guard samples.count >= 1600 else { return false }
    let peak = vDSP.maximumMagnitude(samples)
    guard peak > 0.003 else { return false }

    let sampleRate = 16_000
    let window = sampleRate / 2
    let hop = window / 2
    let request = try SNClassifySoundRequest(classifierIdentifier: .version1)
    request.windowDuration = CMTime(value: Int64(window), timescale: Int32(sampleRate))
    request.overlapFactor = 0.5

    // A short word at either end still needs a complete classifier window.
    let length = max(window, (samples.count + hop - 1) / hop * hop)
    let format = AVAudioFormat(standardFormatWithSampleRate: Double(sampleRate), channels: 1)!
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(length))!
    buffer.frameLength = buffer.frameCapacity
    let channel = buffer.floatChannelData![0]
    // Boost quiet microphones for the classifier only. ASR receives the original samples.
    var gain = max(1, 0.1 / peak)
    vDSP_vsmul(samples, 1, &gain, channel, 1, vDSP_Length(samples.count))
    channel.advanced(by: samples.count).initialize(repeating: 0, count: length - samples.count)

    let analyzer = SNAudioStreamAnalyzer(format: format)
    let observer = SpeechActivity()
    try analyzer.add(request, withObserver: observer)
    defer { withExtendedLifetime(observer) { analyzer.removeAllRequests() } }
    analyzer.analyze(buffer, atAudioFramePosition: 0)
    analyzer.completeAnalysis()
    var results = observer.detections.makeAsyncIterator()
    return try await results.next() != nil
  }

  func request(_ request: SNRequest, didProduce result: SNResult) {
    guard let result = result as? SNClassificationResult else { return }
    for label in ["speech", "whispering", "shout"] {
      if let voice = result.classification(forIdentifier: label), voice.confidence >= 0.5 {
        continuation.yield(())
        continuation.finish()
        return
      }
    }
  }

  func requestDidComplete(_ request: SNRequest) { continuation.finish() }
  func request(_ request: SNRequest, didFailWithError error: Error) {
    continuation.finish(throwing: error)
  }
}

final class AudioStream {
  private let lock = NSLock()
  private var samples: [Float] = []
  private var peak: Float = 0
  private var enabled = true
  private(set) var firstBuffer: Double?
  func append(_ values: UnsafeBufferPointer<Float>) {
    var rms: Float = 0
    if let ptr = values.baseAddress { vDSP_rmsqv(ptr, 1, &rms, vDSP_Length(values.count)) }
    lock.lock()
    defer { lock.unlock() }
    guard enabled else { return }
    if firstBuffer == nil { firstBuffer = now() }
    samples.append(contentsOf: values)
    peak = max(0, min(1, (20 * log10(max(rms, 0.00001)) + 55) / 46))
  }
  func firstTime() -> Double? {
    lock.lock()
    defer { lock.unlock() }
    return firstBuffer
  }
  func level() -> Float {
    lock.lock()
    defer { lock.unlock() }
    return peak
  }
  func chunk(final: Bool) -> [Float]? {
    lock.lock()
    defer { lock.unlock() }
    if final {
      enabled = false
      let result = samples
      samples = []
      return result
    }
    let n = samples.count
    guard n >= 16_000 * 12 else { return nil }
    // Cut at the quietest 160 ms in the latest 2.5 s; keep the following syllable for the next pass.
    var best = n
    var quiet: Float = 1
    samples.withUnsafeBufferPointer { b in
      for i in stride(from: n - 40000, through: n - 2560, by: 800) {
        var rms: Float = 0
        vDSP_rmsqv(b.baseAddress! + i, 1, &rms, 2560)
        if rms < quiet {
          quiet = rms
          best = i + 1280
        }
      }
    }
    guard quiet < 0.007 || n >= 16_000 * 26 else { return nil }
    let prefix = Array(samples[..<best])
    samples.removeFirst(best)
    return prefix
  }
}
final class Microphone {
  private let deviceQueue = DispatchQueue(label: "local.yuji.microphone", qos: .userInteractive)
  private let targetLock = NSLock()
  private var target: AudioStream?
  private var queue: AudioQueueRef?
  private var buffers: [AudioQueueBufferRef] = []
  private var rate: Double = 16000
  func prepare() { deviceQueue.async { try? self.prepareDevice() } }
  private func prepareDevice() throws {
    if queue != nil { return }
    var format = AudioStreamBasicDescription(
      mSampleRate: rate, mFormatID: kAudioFormatLinearPCM,
      mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked, mBytesPerPacket: 4,
      mFramesPerPacket: 1, mBytesPerFrame: 4, mChannelsPerFrame: 1, mBitsPerChannel: 32,
      mReserved: 0)
    let status = AudioQueueNewInput(
      &format,
      { context, queue, buffer, _, _, _ in
        let mic = Unmanaged<Microphone>.fromOpaque(context!).takeUnretainedValue()
        mic.targetLock.lock()
        let stream = mic.target
        mic.targetLock.unlock()
        if let stream {
          let samples = buffer.pointee.mAudioData.assumingMemoryBound(to: Float.self)
          stream.append(
            UnsafeBufferPointer(start: samples, count: Int(buffer.pointee.mAudioDataByteSize) / 4))
          AudioQueueEnqueueBuffer(queue, buffer, 0, nil)
        }
      }, Unmanaged.passUnretained(self).toOpaque(), nil, nil, 0, &queue)
    guard status == noErr, let queue else { throw VoiceError("无法打开麦克风（\(status)）。") }
    for _ in 0..<3 {
      var buffer: AudioQueueBufferRef?
      guard AudioQueueAllocateBuffer(queue, 640, &buffer) == noErr, let buffer else {
        dispose()
        throw VoiceError("无法准备录音缓冲区。")
      }
      buffers.append(buffer)
    }
  }
  func begin(_ stream: AudioStream, _ completion: @escaping (Error?) -> Void) {
    deviceQueue.async {
      do {
        try self.prepareDevice()
        guard let queue = self.queue else { throw VoiceError("麦克风不可用。") }
        self.targetLock.lock()
        self.target = stream
        self.targetLock.unlock()
        for b in self.buffers {
          guard AudioQueueEnqueueBuffer(queue, b, 0, nil) == noErr else {
            throw VoiceError("无法开始麦克风采集。")
          }
        }
        guard AudioQueueStart(queue, nil) == noErr else { throw VoiceError("未能启动麦克风，请检查系统权限。") }
        completion(nil)
      } catch {
        self.dispose()
        completion(error)
      }
    }
  }
  func end(_ completion: @escaping () -> Void = {}) {
    deviceQueue.async {
      self.targetLock.lock()
      self.target = nil
      self.targetLock.unlock()
      if let queue = self.queue {
        AudioQueueStop(queue, true)
        AudioQueueReset(queue)
      }
      completion()
    }
  }
  private func dispose() {
    targetLock.lock()
    target = nil
    targetLock.unlock()
    if let queue { AudioQueueDispose(queue, true) }
    queue = nil
    buffers.removeAll()
  }
  deinit { dispose() }
  static func file(_ url: URL) throws -> [Float] {
    let file = try AVAudioFile(forReading: url)
    let input = file.processingFormat
    let dest = AVAudioFormat(
      commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)!
    guard let converter = AVAudioConverter(from: input, to: dest),
      let buffer = AVAudioPCMBuffer(
        pcmFormat: input, frameCapacity: AVAudioFrameCount(file.length)),
      let out = AVAudioPCMBuffer(
        pcmFormat: dest,
        frameCapacity: AVAudioFrameCount(Double(file.length) * 16000 / input.sampleRate) + 128)
    else { throw VoiceError("音频格式不受支持。") }
    try file.read(into: buffer)
    var fed = false
    var err: NSError?
    _ = converter.convert(to: out, error: &err) { _, s in
      if fed {
        s.pointee = .endOfStream
        return nil
      }
      fed = true
      s.pointee = .haveData
      return buffer
    }
    if let err { throw err }
    return Array(UnsafeBufferPointer(start: out.floatChannelData![0], count: Int(out.frameLength)))
  }
}
