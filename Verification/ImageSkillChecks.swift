import Foundation
import ImageIO
import UniformTypeIdentifiers
import CryptoKit

struct VoiceError: LocalizedError {
  let message: String
  init(_ message: String) { self.message = message }
  var errorDescription: String? { message }
}

@main struct ImageSkillChecks {
  static func fixture() -> Data {
    let width = 1800, height = 1200
    let cg = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
      bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    let pixels = cg.data!.bindMemory(to: UInt32.self, capacity: width * height)
    var seed: UInt32 = 42
    for i in 0..<(width * height) {
      seed = seed &* 1664525 &+ 1013904223
      pixels[i] = seed | 0xff000000
    }
    let data = NSMutableData()
    let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, cg.makeImage()!, nil)
    precondition(CGImageDestinationFinalize(dest))
    return data as Data
  }

  static func main() async throws {
    let request = "压缩图片大小到150kb一下，格式调整为jpg"
    let script = try ImageScript("jpeg(150)", instruction: request)
    let resized = try ImageScript("resize(400)\njpeg(80)", instruction: "最长边400像素，80 KB以下")
    precondition(script.code == "jpeg(150)" && resized.maxEdge == 400)
    precondition((try? ImageScript("resize(800)\njpeg(80)", instruction: "长边400px，80KB")) == nil)
    for code in ["", "unsupported", "jpeg(0)", "jpeg(151)", "jpeg()", "jpeg(-1)", "jpeg(5000000000)",
      "jpeg(150); delete()", "jpeg(150)\nnetwork()", "jpeg(150, '/tmp/out')", "resize(0)\njpeg(150)",
      "resize(1)\nresize(2)\njpeg(150)", "exec('x')", "jpeg(150)\u{0}"] {
      precondition((try? ImageScript(code, instruction: request)) == nil, code)
    }
    let manager = FileManager.default
    let dir = manager.temporaryDirectory.appendingPathComponent("Yuji-Image-\(UUID())", isDirectory: true)
    try manager.createDirectory(at: dir, withIntermediateDirectories: false)
    defer { try? manager.removeItem(at: dir) }
    let input = dir.appendingPathComponent("测试 # 1.png")
    let data = fixture()
    let hash = SHA256.hash(data: data)
    try data.write(to: input)
    try manager.setAttributes([.posixPermissions: 0o400], ofItemAtPath: input.path)
    let before = try manager.attributesOfItem(atPath: input.path)
    let source = ImageSource(path: input.path)
    let collision = dir.appendingPathComponent("测试 # 1 - 处理后.jpg")
    let link = dir.appendingPathComponent("测试 # 1 - 处理后 2.jpg")
    try Data("kept".utf8).write(to: collision)
    try manager.createSymbolicLink(at: link, withDestinationURL: input)
    let result = try await source.process(script)
    let bytes = try Data(contentsOf: result.url)
    precondition(bytes.count == result.bytes && bytes.count < 150000 && data.count > 150000)
    precondition(result.url.lastPathComponent == "测试 # 1 - 处理后 3.jpg")
    let jpg = CGImageSourceCreateWithData(bytes as CFData, nil)!
    precondition(CGImageSourceGetType(jpg) as String? == UTType.jpeg.identifier)
    let image = CGImageSourceCreateImageAtIndex(jpg, 0, nil)!
    precondition(abs(image.width * 2 - image.height * 3) <= 2)
    let second = try await source.process(resized)
    let small = CGImageSourceCreateWithURL(second.url as CFURL, nil)!
    let smallImage = CGImageSourceCreateImageAtIndex(small, 0, nil)!
    precondition(smallImage.width <= 400 && second.bytes < 80000 && result.url != second.url)
    let reencoded = try await ImageSource(path: result.url.path).process(resized)
    let intact = try Data(contentsOf: result.url)
    precondition(reencoded.url != result.url && reencoded.bytes < 80000 && intact == bytes)
    let after = try manager.attributesOfItem(atPath: input.path)
    let original = try Data(contentsOf: input)
    let prior = try Data(contentsOf: collision)
    let destination = try manager.destinationOfSymbolicLink(atPath: link.path)
    precondition(hash == SHA256.hash(data: original) && prior == Data("kept".utf8) && destination == input.path)
    for key: FileAttributeKey in [.modificationDate, .systemFileNumber, .posixPermissions] {
      precondition((after[key] as! NSObject).isEqual(before[key]))
    }
    print("PASS PNG \(data.count) bytes -> JPG \(bytes.count) bytes, \(image.width)x\(image.height), SHA-256 and original metadata unchanged")
    print("PASS repeated execution, resize, existing files, symbolic link destinations")

    let bad = dir.appendingPathComponent("corrupted.jpg")
    try Data("not an image".utf8).write(to: bad)
    let replaced = dir.appendingPathComponent("changed.png")
    try data.write(to: replaced)
    let old = ImageSource(path: replaced.path)
    try data.write(to: replaced, options: .atomic)
    let originalNames = try manager.contentsOfDirectory(atPath: dir.path).sorted()
    for invalid in [ImageSource(path: dir.path), ImageSource(path: link.path), ImageSource(path: bad.path), old] {
      do { _ = try await invalid.process(script); fatalError("Unexpected export for \(invalid.url)") }
      catch is VoiceError {}
    }
    let cancelled = Task { try await source.process(script) }
    cancelled.cancel()
    do { _ = try await cancelled.value; fatalError("Cancelled export succeeded") }
    catch is CancellationError {}
    let finalNames = try manager.contentsOfDirectory(atPath: dir.path).sorted()
    precondition(finalNames == originalNames && finalNames.allSatisfy { !$0.hasPrefix(".yuji-") })
    print("PASS unsafe scripts, wrong budgets, links, folders, corrupt images, replacement and cancellation rejected")
  }
}
