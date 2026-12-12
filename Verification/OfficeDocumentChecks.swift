// Run in a disposable Check.app linked to the bundled interpreter (script/check_python_tasks.sh).
import Foundation

struct VoiceError: LocalizedError {
  let message: String
  init(_ message: String) { self.message = message }
  var errorDescription: String? { message }
}

@main struct OfficeDocumentChecks {
  static func main() async throws {
    typealias Format = PythonScript.Format
    let cases: [(String, String?, Format)] = [
      ("把 CSV 表格转为 Excel 文件", "csv", .xlsx),
      ("将 TXT 一行一段写入 Word 文档", "txt", .docx),
      ("把 Markdown 转成 PPT", "md", .pptx),
      ("读取 Excel 表格，导出 CSV", "xlsx", .csv),
      ("提取 Word 文档里的文字，导出 TXT", "docx", .txt),
      ("把 XLS 转成 XLSX", "xls", .xlsx),
      ("输出 PowerPoint 文件", nil, .pptx),
    ]
    for (instruction, input, output) in cases {
      let requirements = try FileRequirements(instruction)
      precondition(requirements.inputFormat == input && requirements.format == output, instruction)
      precondition(OfficeDocument.prompt(for: requirements, many: false, inputTypes: "") != nil)
    }
    for instruction in ["导出 XLSM", "输出 PPTM", "转为 DOCM", "输出 XLSX 或者 DOCX"] {
      precondition((try? FileRequirements(instruction)) == nil, instruction)
    }
    let plain = try FileRequirements("Count each word and output TXT")
    precondition(plain.inputFormat == nil && plain.format == .txt)
    precondition(OfficeDocument.prompt(for: plain, many: false, inputTypes: "txt") == nil)
    print("PASS Office aliases, format conflicts and plain text routing")

    let mixed = OfficeDocument.prompt(for: plain, many: true, inputTypes: "docx, txt")
    precondition(mixed?.contains("docx.Document") == true)
    let readXLS = try PythonScript("""
      # output: txt
      import xlrd
      def process(data):
          sheet = xlrd.open_workbook(file_contents=data).sheet_by_index(0)
          return sheet.cell_value(0, 0).encode()
      """, instruction: "提取文字", inputTypes: "xls")
    try await readXLS.preflight()
    let readDocs = try PythonScript("""
      # output: txt
      import io, docx
      def process_many(files):
          return ' '.join(docx.Document(io.BytesIO(data)).paragraphs[0].text for data in files).encode()
      """, instruction: "按顺序合并成 TXT", inputTypes: "docx")
    try await readDocs.preflight()
    print("PASS XLS and ordered DOCX binary preflight")

    let conversion = try PythonScript("""
      # output: xlsx
      from yuji_progress import track
      import csv, io, xlsxwriter
      def process(data):
          rows = list(csv.reader(io.StringIO(data.decode('utf-8-sig'))))
          out = io.BytesIO()
          with xlsxwriter.Workbook(out, {'in_memory': True, 'strings_to_formulas': False, 'strings_to_urls': False}) as book:
              sheet = book.add_worksheet()
              for i, row in enumerate(track(rows)):
                  sheet.write_row(i, 0, row)
          return out.getvalue()
      """, instruction: "把 CSV 转成 Excel 表格")
    try await conversion.preflight(requireProgress: true)
    let sample = Data("姓名,备注\n张三,\"甲,乙\"\n".utf8)
    let converted = try await conversion.execute(on: sample, requireProgress: true)
    let checked = try await PythonSandbox.run("""
      import io, openpyxl
      def process(data):
          with io.BytesIO(data) as buf:
              book = openpyxl.load_workbook(buf, read_only=True)
              rows = list(book.active.values)
              book.close()
              return b'OK' if rows == [('姓名','备注'), ('张三','甲,乙')] else b'bad'
      """, input: converted)
    precondition(checked == Data("OK".utf8))
    print("PASS real CSV to XLSX with Chinese content, quoted field and progress")

    let direct = "把输入的 CSV 表格转换为一个 Excel 工作簿，保留首行表头和每一行内容，导出 XLSX。"
    let items = try await OfficeDocument.validate(converted, as: .xlsx, instruction: direct, input: sample)
    precondition(items.contains { $0.contains("CSV") })
    for original in ["姓名,备注\n张三,\"甲,乙\"\n保密用户,备注\n", "张三,\"甲,乙\"\n姓名,备注\n", "姓名,备注\n张三,保密用户\n"] {
      do {
        _ = try await OfficeDocument.validate(converted, as: .xlsx, instruction: direct, input: Data(original.utf8))
        fatalError("CSV content change accepted")
      } catch let failure as FileAuditFailure {
        precondition(failure.localizedDescription.contains("CSV") && !failure.localizedDescription.contains("保密用户"))
      }
    }
    let filtered = try await OfficeDocument.validate(converted, as: .xlsx,
      instruction: "把 CSV 转成 Excel 表格，只保留第一行数据", input: Data("a,b\nx,y\nz,w".utf8))
    precondition(!filtered.contains { $0.contains("CSV") })
    print("PASS direct CSV audit catches missing, reordered and changed rows without leaking cells or blocking filters")

    let samples: [(String, Format)] = [("xlsx", .xlsx), ("docx", .docx), ("pptx", .pptx)]
    var workbook = Data()
    for (ext, format) in samples {
      let instruction = "将 \(ext) 处理后输出 \(ext)"
      let script = try PythonScript("""
        # output: \(ext)
        from yuji_progress import progress
        def process(data):
            progress(1, 1)
            return data
        """, instruction: instruction)
      try await script.preflight(requireProgress: true)
      let sample = try await OfficeDocument.fixture(for: script.requirements, code: script.code)!
      let result = try await script.execute(on: sample)
      precondition(result == sample)
      if format == .xlsx { workbook = sample }
      for invalid in [Data("not an Office document".utf8), Data(sample.prefix(80))] {
        do {
          try await OfficeDocument.validate(invalid, as: format)
          fatalError("Malformed Office output accepted")
        } catch is VoiceError {}
      }
      print("PASS create, validate, reopen and reject damaged \(ext)")
    }
    do {
      try await OfficeDocument.validate(workbook, as: .docx)
      fatalError("Wrong Office type accepted")
    } catch is VoiceError {}
    let external = try await PythonSandbox.run("""
      import io, zipfile
      def process(data):
          out = io.BytesIO(data)
          with zipfile.ZipFile(out, 'a') as book:
              book.writestr('xl/_rels/test.RELS', b'<Relationships><Relationship TargetMode="External"/></Relationships>')
          return out.getvalue()
      """, input: workbook)
    do {
      try await OfficeDocument.validate(external, as: .xlsx)
      fatalError("Uppercase external relationship accepted")
    } catch is VoiceError {}
    print("PASS uppercase Office relationship rejected")
    let active = try await PythonSandbox.run("""
      import io, zipfile
      def process(data):
          out = io.BytesIO(data)
          with zipfile.ZipFile(out, 'a') as book:
              book.writestr('xl/vbaProject.bin', b'dummy')
          return out.getvalue()
      """, input: workbook)
    do {
      try await OfficeDocument.validate(active, as: .xlsx)
      fatalError("Active content accepted")
    } catch is VoiceError {}
    print("PASS rejected cross-format and macro-bearing output")

    let image = try PythonScript.testImage(width: 48)
    for (ext, format) in samples {
      let generate = """
        import io
        def process(data):
            out = io.BytesIO()
            if '\(ext)' == 'xlsx':
                import xlsxwriter
                with xlsxwriter.Workbook(out, {'in_memory': True}) as book:
                    sheet = book.add_worksheet()
                    if data:
                        sheet.insert_image('A1', 'photo.png', {'image_data': io.BytesIO(data)})
                    else:
                        sheet.write('A1', '  ')
            elif '\(ext)' == 'docx':
                from docx import Document
                doc = Document()
                doc.add_paragraph('  ')
                if data:
                    doc.add_picture(io.BytesIO(data))
                doc.save(out)
            else:
                from pptx import Presentation
                deck = Presentation()
                slide = deck.slides.add_slide(deck.slide_layouts[0])
                if data:
                    slide.shapes.add_picture(io.BytesIO(data), 0, 0)
                deck.save(out)
            return out.getvalue()
        """
      let blank = try await PythonSandbox.run(generate, input: Data())
      do {
        _ = try await OfficeDocument.validate(blank, as: format, instruction: "输出 \(ext)", input: nil)
        fatalError("Blank document accepted")
      } catch let failure as FileAuditFailure {
        precondition(failure.localizedDescription.contains("没有实际内容"))
      }
      let allowed = try await OfficeDocument.validate(blank, as: format, instruction: "生成一个空白模板，输出 \(ext)", input: nil)
      precondition(allowed.isEmpty)
      let graphic = try await PythonSandbox.run(generate, input: image)
      let validated = try await OfficeDocument.validate(graphic, as: format, instruction: "把图片放进 \(ext)", input: image)
      precondition(validated.contains("文档非空"))
      print("PASS \(ext) rejects blank output but allows explicit blank templates and picture-only documents")
    }
  }
}
