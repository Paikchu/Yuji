import Foundation

@main
struct DictationRouterChecks {
  struct Sample: Decodable {
    let id: String
    let text: String
    let previous: String
    let hints: String
    let expected: String
  }
  struct Holdout: Decodable { let cases: [Sample] }

  static func main() throws {
    let decoder = JSONDecoder()
    let model = try decoder.decode(DictationRouter.self, from: Data(contentsOf:
      URL(fileURLWithPath: "Support/DictationRouter.json")))
    let paths = CommandLine.arguments.dropFirst()
    let files = paths.isEmpty
      ? ["initial", "confirmation", "final"].map { "Verification/DictationRouter/\($0).json" }
      : Array(paths)
    var passed = true
    for path in files {
      let data = try Data(contentsOf: URL(fileURLWithPath: path))
      let holdout = try decoder.decode(Holdout.self, from: data)
      print(path)
      if !check(holdout.cases, with: model) { passed = false }
    }
    if !passed { exit(1) }
  }

  static func check(_ cases: [Sample], with model: DictationRouter) -> Bool {
    let eligible = cases.filter { $0.expected == "direct" }.count
    var released = 0
    var falseDirect: [String] = []
    for sample in cases {
      let utterance = [sample.previous, sample.text].filter { !$0.isEmpty }.joined(separator: " ")
      if model.allowsDirect(utterance, hints: sample.hints) {
        released += 1
        if sample.expected != "direct" { falseDirect.append(sample.id) }
      }
    }
    print("direct: \(released)/\(cases.count), eligible released: \(released - falseDirect.count)/\(eligible)")
    print("incorrectly bypassed Writer: \(falseDirect.count)/\(cases.count - eligible) \(falseDirect.joined(separator: ", "))")
    return released > 0 && falseDirect.isEmpty
  }
}
