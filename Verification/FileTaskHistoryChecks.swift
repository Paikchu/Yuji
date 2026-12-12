// swiftc Sources/{Personalization,Language,Shortcut}.swift Verification/FileTaskHistoryChecks.swift -o /tmp/yuji-history && /tmp/yuji-history
import Foundation
import SQLite3

struct VoiceError: Error {
  let message: String
  init(_ message: String) { self.message = message }
}

@main struct FileTaskHistoryChecks {
  @MainActor static func main() throws {
    let suite = "Yuji.FileTaskHistoryChecks." + UUID().uuidString
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer {
      try? FileManager.default.removeItem(at: directory)
    }
    let url = directory.appendingPathComponent("history.sqlite")
    var db: OpaquePointer?
    precondition(sqlite3_open(url.path, &db) == SQLITE_OK)
    let original = """
      CREATE TABLE recognition(id INTEGER PRIMARY KEY AUTOINCREMENT, created REAL NOT NULL,
        app TEXT NOT NULL, mode TEXT NOT NULL, raw TEXT NOT NULL, draft TEXT, corrected TEXT);
      INSERT INTO recognition(created, app, mode, raw, draft, corrected)
        VALUES(1, 'mail', 'dictate', 'a', 'b', 'c');
      """
    precondition(sqlite3_exec(db, original, nil, nil, nil) == SQLITE_OK)
    sqlite3_close(db)

    let lex = Lexicon(at: url)
    let manual = Term(id: 42, word: "Yuji", heard: "雨季", app: "mail", cues: [], count: 2, manual: true)
    let vocabulary = Vocabulary(terms: [manual], styles: [])
    precondition(vocabulary.hints(app: "notes", text: "无关内容", includeManual: true) == "Preferred spelling: Yuji")
    let request = "把这些文件合并成一个文本"
    let summary = "已保存 1 个结果，1 个文件处理失败"
    let audit = "已检查 1 份结果的格式和可读性。\n还核对了合并内容和顺序。"
    lex.recordFileTask(request: request, summary: summary, audit: audit)
    precondition(lex.storageError == nil && lex.historyRevision == 1)
    let reopened = Lexicon(at: url)
    let rows = reopened.history()
    precondition(rows.count == 2 && rows.last?.latest == "c" && rows.last?.fileTask == nil)
    let entry = rows[0]
    let task = entry.fileTask!
    precondition(entry.mode == "file" && entry.raw == request && entry.skill == nil)
    precondition(task.summary == summary && task.instruction == request && task.script == nil)
    precondition(task.audit == audit)
    lex.correct(id: entry.id, original: entry.raw, corrected: "x", app: "test", learn: true)
    lex.saveDraft("x", id: entry.id)
    precondition(reopened.history()[0].latest == request)
    lex.correct(id: 1, original: "c", corrected: "new", app: "mail", learn: false)
    precondition(reopened.history(before: entry.id).first?.latest == "new")

    lex.deleteRecord(entry.id)
    precondition(reopened.history().count == 1)
    lex.recordFileTask(request: "不支持", summary: "生成失败")
    precondition(reopened.history()[0].fileTask?.summary == "生成失败")

    precondition(sqlite3_open(url.path, &db) == SQLITE_OK)
    let previous = """
      INSERT INTO recognition(created,app,mode,raw,skill,fileTask)
        VALUES(2, 'com.apple.finder', 'file', '', '调整图片',
        '{"instruction":"压到 50 KB","script":"jpeg(50)","isPython":false,"summary":"已处理","canSave":true}');
      """
    precondition(sqlite3_exec(db, previous, nil, nil, nil) == SQLITE_OK)
    sqlite3_close(db)
    let legacy = reopened.history()[0]
    precondition(legacy.latest == "调整图片" && legacy.fileTask?.script == "jpeg(50)")
    print("PASS migration, read-only legacy history, text correction, task summaries without saved scripts and deletion")
  }
}
