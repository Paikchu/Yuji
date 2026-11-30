import Foundation
import NaturalLanguage
import SQLite3
import SwiftUI

private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

struct Term: Identifiable {
  var id: Int64
  var word: String
  var heard: String
  var app: String
  var cues: Set<String>
  var count: Int
  var manual: Bool
}
struct Vocabulary {
  var terms: [Term]
  var styles: [String]
  func ranked(for app: String, text: String = "") -> [Term] {
    let tokens = Lexicon.words(text)
    let folded = text.lowercased()
    let weighted = terms.map { t -> (term: Term, weight: Int) in
      let relevant =
        ((!t.heard.isEmpty && folded.contains(t.heard.lowercased()))
          || folded.contains(t.word.lowercased()))
      let weight =
        (t.manual ? 8 : 0) + (t.app == app ? 8 : 0) + min(10, t.count)
        + 12 * min(4, t.cues.intersection(tokens).count) + (relevant ? 40 : 0)
      return (t, weight)
    }
    return weighted.sorted { a, b in
      a.weight == b.weight ? a.term.id > b.term.id : a.weight > b.weight
    }.map(\.term)
  }
  func recognitionTerms(app: String, context: String) -> [String] {
    let tokens = Lexicon.words(context)
    return ranked(for: app, text: context).filter { term in
      term.manual || !term.cues.isDisjoint(with: tokens) || (term.app == app && term.count >= 2)
    }.prefix(48).map(\.word)
  }
  func hints(app: String, text: String) -> String {
    let context = Lexicon.words(text)
    let candidates = ranked(for: app, text: text).filter { t in
      text.localizedCaseInsensitiveContains(t.word)
        || (!t.heard.isEmpty && text.localizedCaseInsensitiveContains(t.heard)
          && (!t.cues.isDisjoint(with: context)
            || t.heard.caseInsensitiveCompare(t.word) == .orderedSame))
    }.prefix(12)
    return
      (candidates.map { t in
        t.heard.isEmpty
          ? "Preferred spelling: " + t.word
          : "In this context the user previously corrected " + t.heard + " to " + t.word
      } + styles).joined(separator: "\n")
  }
}
final class Lexicon: ObservableObject {
  @Published private(set) var terms: [Term] = []
  @Published var storageError: String?
  private var db: OpaquePointer?
  init(at custom: URL? = nil) {
    do {
      let url =
        try custom
        ?? FileManager.default.url(
          for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        ).appendingPathComponent("Yuji", isDirectory: true).appendingPathComponent(
          "Vocabulary.sqlite")
      try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      guard sqlite3_open(url.path, &db) == SQLITE_OK else { throw VoiceError("无法打开本地词典。") }
      try execute(
        "CREATE TABLE IF NOT EXISTS terms(id INTEGER PRIMARY KEY, word TEXT UNIQUE COLLATE NOCASE, heard TEXT NOT NULL DEFAULT '', app TEXT NOT NULL DEFAULT '', cues TEXT NOT NULL DEFAULT '', evidence INTEGER DEFAULT 1, manual INTEGER DEFAULT 0)"
      )
      try execute(
        "CREATE TABLE IF NOT EXISTS style(app TEXT, kind TEXT, hits INTEGER, PRIMARY KEY(app,kind))"
      )
      reload()
    } catch { storageError = error.localizedDescription }
  }
  deinit { sqlite3_close(db) }
  private func query(
    _ sql: String, _ values: [String] = [], _ row: ((OpaquePointer) -> Void)? = nil
  ) throws {
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
      throw VoiceError("无法读取本地词典。")
    }
    defer { sqlite3_finalize(stmt) }
    for (i, v) in values.enumerated() { sqlite3_bind_text(stmt, Int32(i + 1), v, -1, transient) }
    while true {
      switch sqlite3_step(stmt) {
      case SQLITE_ROW: row?(stmt)
      case SQLITE_DONE: return
      default: throw VoiceError(String(cString: sqlite3_errmsg(db)))
      }
    }
  }
  private func execute(_ sql: String, _ values: [String] = []) throws { try query(sql, values) }
  private func reload() {
    var list: [Term] = []
    try? query("SELECT id,word,heard,app,cues,evidence,manual FROM terms ORDER BY id DESC") { s in
      func value(_ i: Int32) -> String { String(cString: sqlite3_column_text(s, i)) }
      list.append(
        Term(
          id: sqlite3_column_int64(s, 0), word: value(1), heard: value(2), app: value(3),
          cues: Set(value(4).components(separatedBy: "|").filter { !$0.isEmpty }),
          count: Int(sqlite3_column_int(s, 5)), manual: sqlite3_column_int(s, 6) != 0))
    }
    terms = list
  }
  func snapshot(app: String) -> Vocabulary {
    var styles: [String] = []
    try? query("SELECT kind FROM style WHERE app=? AND hits>=3", [app]) {
      styles.append(String(cString: sqlite3_column_text($0, 0)))
    }
    return Vocabulary(terms: terms, styles: styles)
  }
  func add(_ words: [String]) {
    do {
      try execute("BEGIN")
      for value in words {
        let w = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !w.isEmpty, w.count <= 96 else { continue }
        try execute(
          "INSERT INTO terms(word,manual) VALUES(?,1) ON CONFLICT(word) DO UPDATE SET word=excluded.word,manual=1",
          [w])
      }
      try execute("COMMIT")
      reload()
    } catch {
      try? execute("ROLLBACK")
      storageError = error.localizedDescription
    }
  }
  func rename(_ id: Int64, _ word: String) {
    let w = word.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !w.isEmpty, w.count <= 96 else { return }
    do {
      try execute("UPDATE terms SET word=?,manual=1 WHERE id=?", [w, String(id)])
      reload()
    } catch { storageError = error.localizedDescription }
  }
  func delete(_ id: Int64) {
    try? execute("DELETE FROM terms WHERE id=?", [String(id)])
    reload()
  }
  func forgetStyle() { try? execute("DELETE FROM style") }
  static func words(_ text: String) -> Set<String> {
    let tokenizer = NLTokenizer(unit: .word)
    tokenizer.string = text
    var out = Set<String>()
    tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { r, _ in
      let word = text[r].lowercased()
      if word.count > 1
        && ![
          "the", "and", "this", "that", "please", "about", "with", "from", "have", "今天", "这个", "一下",
          "一个",
        ].contains(word)
      {
        out.insert(word)
      }
      return true
    }
    return out
  }
  static func difference(_ a: String, _ b: String) -> (String, String) {
    let x = Array(a)
    let y = Array(b)
    var left = 0
    var tail = 0
    while left < min(x.count, y.count) && x[left] == y[left] { left += 1 }
    while tail < min(x.count, y.count) - left && x[x.count - 1 - tail] == y[y.count - 1 - tail] {
      tail += 1
    }
    // Include the rest of an English identifier when only a letter or its case changed.
    func latin(_ c: Character) -> Bool {
      c.isASCII && (c.isLetter || c.isNumber || c == "_" || c == "-")
    }
    if left < x.count && left < y.count && (latin(x[left]) || latin(y[left])) {
      while left > 0 && latin(x[left - 1]) { left -= 1 }
      while tail > 0 && latin(x[x.count - tail]) { tail -= 1 }
    }
    return (String(x[left..<x.count - tail]), String(y[left..<y.count - tail]))
  }
  // A lexical confusion is evidence only when its sound or spelling is close.
  // This keeps content edits (e.g. 明天 → 后天) out of the personal dictionary.
  private static func phonetic(_ value: String) -> String {
    let latin =
      value.applyingTransform(.toLatin, reverse: false)?.folding(
        options: [.caseInsensitive, .diacriticInsensitive],
        locale: Locale(identifier: "en_US_POSIX")
      ).lowercased() ?? value.lowercased()
    let letters = latin.filter { $0.isASCII && $0.isLetter }
    guard let first = letters.first else { return latin }
    func group(_ c: Character) -> Character? {
      for (i, set) in ["bfpv", "cgjkqsxz", "dt", "l", "mn", "r"].enumerated() where set.contains(c)
      { return Character(String(i + 1)) }
      return nil
    }
    var key = String(first)
    var prev = group(first)
    for c in letters.dropFirst() {
      let value = group(c)
      if let value, value != prev { key.append(value) }
      prev = value
    }
    return key
  }
  func observe(original: String, corrected: String, app: String) {
    guard original != corrected, !corrected.isEmpty, original.count < 12000 else { return }
    guard !corrected.hasPrefix(original) else { return }
    let (from, to) = Self.difference(original, corrected)
    let source = from.trimmingCharacters(in: .whitespacesAndNewlines)
    let target = to.trimmingCharacters(in: .whitespacesAndNewlines)
    let style: String?
    if !original.contains("\n") && corrected.contains("\n") {
      style = "Prefer clear paragraph or list breaks for enumerations."
    } else if !original.contains("%") && corrected.contains("%") && original.contains("百分之") {
      style = "Prefer digits and the % sign for percentages."
    } else if corrected.hasPrefix("您好") && !original.hasPrefix("您好") {
      style = "Use a courteous, formal tone."
    } else if original.count > 35 && corrected.count * 4 < original.count * 3
      && corrected.count * 2 > original.count
    {
      style = "Prefer concise wording while preserving every fact."
    } else {
      style = nil
    }
    if let style {
      try? execute(
        "INSERT INTO style VALUES(?,?,1) ON CONFLICT(app,kind) DO UPDATE SET hits=hits+1",
        [app, style])
    }
    guard !source.isEmpty, !target.isEmpty, source.count <= 32, target.count <= 32,
      [source, target].allSatisfy({ value in
        value.allSatisfy { $0.isLetter || $0.isNumber || " .+#_/-".contains($0) }
      }),
      !source.allSatisfy({ $0.isNumber }), !target.allSatisfy({ $0.isNumber }),
      !["不", "没", "不要", "是", "不是", "yes", "no"].contains(target.lowercased())
    else { return }
    let explicit = terms.contains { $0.word.caseInsensitiveCompare(target) == .orderedSame }
    guard
      explicit || source.caseInsensitiveCompare(target) == .orderedSame
        || Self.phonetic(source) == Self.phonetic(target)
    else { return }
    let numbers = CharacterSet(charactersIn: "0123456789零一二三四五六七八九十百千万亿两〇")
    if source.rangeOfCharacter(from: numbers) != nil
      && target.rangeOfCharacter(from: numbers) != nil
      && source.filter({ numbers.contains($0.unicodeScalars.first!) })
        != target.filter({ numbers.contains($0.unicodeScalars.first!) })
    {
      return
    }
    let context = Self.words(original).subtracting(Self.words(source)).sorted().prefix(12).joined(
      separator: "|")
    do {
      try execute(
        "DELETE FROM terms WHERE manual=0 AND heard=? COLLATE NOCASE AND word=? COLLATE NOCASE",
        [target, source])
      try execute(
        "INSERT INTO terms(word,heard,app,cues) VALUES(?,?,?,?) ON CONFLICT(word) DO UPDATE SET heard=excluded.heard,app=excluded.app,cues=excluded.cues,evidence=terms.evidence+1",
        [target, source, app, context])
      reload()
    } catch { storageError = error.localizedDescription }
  }
}
