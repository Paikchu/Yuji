// swiftc Sources/{Personalization,VoiceSkills,Language,Shortcut}.swift Verification/FileTaskHistoryChecks.swift -o /tmp/yuji-history && /tmp/yuji-history
import Foundation
import SQLite3

struct VoiceError: Error {
  let message: String
  init(_ message: String) { self.message = message }
}

@main struct FileTaskHistoryChecks {
  @MainActor static func main() throws {
    let suite = "Yuji.FileTaskHistoryChecks." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer {
      defaults.removePersistentDomain(forName: suite)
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
    let catalog = SkillStore(defaults: defaults)
    let request = "把这些文件合并成一个文本"
    let script = """
      # output: txt
      from yuji_progress import track
      def process_many(files):
          return b'\\n'.join(track(files))
      """
    let summary = "已保存 1 个结果，1 个文件处理失败"
    let audit = "已检查 1 份结果的格式和可读性。\n还核对了合并内容和顺序。"
    lex.recordFileTask(request: request, instruction: request, skill: nil, script: script,
      isPython: true, summary: summary, canSave: true, audit: audit)
    precondition(lex.storageError == nil && lex.historyRevision == 1 && catalog.skills.isEmpty)
    let reopened = Lexicon(at: url)
    let rows = reopened.history()
    precondition(rows.count == 2 && rows.last?.latest == "c" && rows.last?.fileTask == nil)
    let entry = rows[0]
    let task = entry.fileTask!
    precondition(entry.mode == "file" && entry.raw == request && entry.skill == nil)
    precondition(task.summary == summary && task.isPython && task.reusableScript == script)
    precondition(task.audit == audit)
    lex.correct(id: entry.id, original: entry.raw, corrected: "x", app: "test", learn: true)
    lex.saveDraft("x", id: entry.id)
    precondition(reopened.history()[0].latest == request)
    lex.correct(id: 1, original: "c", corrected: "new", app: "mail", learn: false)
    precondition(reopened.history(before: entry.id).first?.latest == "new")

    precondition(catalog.addRecordedSkill(name: " 合并文件 ", instruction: task.instruction,
      script: task.reusableScript!, isPython: task.isPython))
    let saved = SkillStore(defaults: defaults).skills.first!
    precondition(saved.input == .file && saved.name == "合并文件" && saved.pythonScript == script)
    precondition(saved.instruction == request && saved.imageScript == nil && saved.shortcut == nil)
    precondition(!catalog.isPreparing && catalog.unavailableReason(saved) == nil)
    precondition(!catalog.addRecordedSkill(name: "同样的程序", instruction: request, script: script, isPython: true))
    lex.deleteRecord(entry.id)
    precondition(reopened.history().count == 1 && SkillStore(defaults: defaults).skills == [saved])
    print("PASS history migration, immutable file task, text correction, exact program reuse and deletion")

    var draft = saved
    draft.name = "合并稿"
    catalog.prepare(draft) { _ in "pending" }
    for name in ["  ", "！", "合并 文 件", draft.name] {
      precondition(!catalog.addRecordedSkill(name: name, instruction: "调整图片", script: "jpeg(50)", isPython: false))
    }
    catalog.discardPreparation(saved.id)
    precondition(catalog.addRecordedSkill(name: "调整图片", instruction: "压到 50 KB", script: "jpeg(50)", isPython: false))
    let legacy = SkillStore(defaults: defaults).skills.last!
    precondition(legacy.input == .file && legacy.imageScript == "jpeg(50)" && legacy.pythonScript == nil)
    lex.recordFileTask(request: "", instruction: legacy.instruction, skill: legacy.name,
      script: legacy.imageScript, isPython: false, summary: "已处理 3 个文件", canSave: true)
    let shortcut = reopened.history()[0]
    precondition(shortcut.fileTask != nil && shortcut.fileTask?.audit == nil)
    precondition(shortcut.latest == legacy.name && shortcut.fileTask?.reusableScript == "jpeg(50)")
    lex.recordFileTask(request: "不支持", instruction: "失败", skill: nil, script: nil,
      isPython: true, summary: "生成失败", canSave: false)
    lex.recordFileTask(request: "超时", instruction: "失败", skill: nil, script: script,
      isPython: true, summary: "超时", canSave: false)
    let failed = reopened.history()
    precondition(failed[0].fileTask?.script == script && failed[0].fileTask?.reusableScript == nil)
    precondition(failed[1].fileTask?.summary == "生成失败" && failed[1].fileTask?.reusableScript == nil)
    print("PASS duplicate and draft protection, legacy script kind, failed and timed-out runs")
  }
}
