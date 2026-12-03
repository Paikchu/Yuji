import Foundation

/// Members trained on different topic groups must agree before an utterance can bypass the Writer.
struct DictationRouter: Decodable {
  struct Member: Decodable {
    let bias: Double
    let threshold: Double
    let weights: [String: Double]

    func accepts(_ features: [String]) -> Bool {
      features.reduce(bias) { $0 + (weights[$1] ?? 0) } >= threshold
    }
  }

  let version: Int
  let models: [Member]

  static let bundled: Self? = {
    guard let url = Bundle.main.url(forResource: "DictationRouter", withExtension: "json"),
      let data = try? Data(contentsOf: url),
      let model = try? JSONDecoder().decode(Self.self, from: data),
      model.version == 4, !model.models.isEmpty
    else { return nil }
    return model
  }()

  func allowsDirect(_ transcript: String, hints: String) -> Bool {
    // Only the Writer can apply personal spelling and style instructions.
    guard hints.isEmpty else { return false }
    let normalized = transcript.precomposedStringWithCompatibilityMapping.lowercased()
    let words = normalized.unicodeScalars.split(whereSeparator: {
      CharacterSet.whitespacesAndNewlines.contains($0)
    })
    let text = words.map(String.init).joined(separator: " ")
    let scalars = Array(text.unicodeScalars)
    guard !scalars.isEmpty else { return false }

    var shape: [String] = []
    switch scalars.count {
    case ...12: shape.append("#len<=12")
    case ...32: shape.append("#len13-32")
    case ...64: shape.append("#len33-64")
    default: shape.append("#len65+")
    }
    let clauses = text.unicodeScalars.split(whereSeparator: { Self.separators.contains($0) })
      .filter { $0.contains(where: { $0 != " " }) }
      .map { Self.tokens(in: $0) }
    switch clauses.count {
    case 0, 1: shape.append("#parts1")
    case 2: shape.append("#parts2")
    default: shape.append("#parts3+")
    }
    let tokens = clauses.flatMap { $0 }
    let hasHan = tokens.contains { $0.first?.isASCII == false }
    let hasLatin = tokens.contains { $0.first?.isASCII == true }
    switch (hasHan, hasLatin) {
    case (true, true): shape.append("#scriptMixed")
    case (true, false): shape.append("#scriptHan")
    case (false, true): shape.append("#scriptLatin")
    case (false, false): return false
    }
    if zip(clauses, clauses.dropFirst()).contains(where: { left, right in
      left.count >= 2 && right.count >= 2 && left.first == right.first
    }) { shape.append("#restart") }
    if Self.hasNearbyEcho(tokens) { shape.append("#nearEcho") }
    let repeats = Self.maxRepetitions(tokens)
    if repeats >= 2 { shape.append("#repeat2") }
    if repeats >= 3 { shape.append("#repeat3") }

    var features = shape
    var seen = Set<String>()
    for start in scalars.indices {
      var gram = ""
      for scalar in scalars[start..<min(start + 3, scalars.count)] {
        gram.unicodeScalars.append(scalar)
        if seen.insert(gram).inserted { features.append(gram) }
      }
    }
    return models.allSatisfy { $0.accepts(features) }
  }

  private static let separators = CharacterSet(charactersIn: ",.;:!?、。…—")

  /// Use one token per Han scalar or contiguous ASCII word, matching the trainer.
  private static func tokens(in clause: String.UnicodeScalarView.SubSequence) -> [String] {
    var tokens: [String] = [], word = ""
    for scalar in clause {
      if (97...122).contains(scalar.value) {
        word.unicodeScalars.append(scalar)
      } else {
        if !word.isEmpty {
          tokens.append(word)
          word = ""
        }
        if (0x3400...0x9fff).contains(scalar.value) { tokens.append(String(scalar)) }
      }
    }
    if !word.isEmpty { tokens.append(word) }
    return tokens
  }

  private static func hasNearbyEcho(_ tokens: [String]) -> Bool {
    for i in tokens.indices {
      for gap in 3...5 where i + gap + 1 < tokens.count {
        if tokens[i] == tokens[i + gap] && tokens[i + 1] == tokens[i + gap + 1] { return true }
      }
    }
    return false
  }

  private static func maxRepetitions(_ tokens: [String]) -> Int {
    var maximum = 1
    for width in 1...8 where width * 2 <= tokens.count {
      for start in 0...(tokens.count - width * 2) {
        let next = start + width
        let end = next + width
        let block = tokens[start..<next]
        if block.elementsEqual(tokens[next..<end]) {
          if end + width <= tokens.count, block.elementsEqual(tokens[end..<end + width]) { return 3 }
          maximum = 2
        }
      }
    }
    return maximum
  }
}
