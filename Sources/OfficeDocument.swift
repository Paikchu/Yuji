import Foundation

/// OOXML files are ZIP containers. Inspect and reopen a result in a fresh, offline helper
/// before allowing the application to publish it; never trust the generating interpreter.
enum OfficeDocument {
  static func isOffice(_ format: PythonScript.Format) -> Bool {
    [.xlsx, .docx, .pptx].contains(format)
  }

  static func fixture(for requirements: FileRequirements, code: String) async throws -> Data? {
    var input = requirements.inputFormat
    if input == nil {
      if code.contains("load_workbook(") { input = "xlsx" }
      else if code.range(of: #"\bDocument\(\s*\w"#, options: .regularExpression) != nil { input = "docx" }
      else if code.range(of: #"\bPresentation\(\s*\w"#, options: .regularExpression) != nil { input = "pptx" }
    }
    let body: String
    switch input {
    case "xlsx":
      body = """
        import xlsxwriter
        book = xlsxwriter.Workbook(out, {'in_memory': True})
        sheet = book.add_worksheet()
        sheet.write_row(0, 0, ['name', 'value'])
        sheet.write_row(1, 0, ['Alice', 12])
        book.close()
        """
    case "docx":
      body = """
        from docx import Document
        doc = Document()
        doc.add_paragraph('Yuji sample')
        doc.save(out)
        """
    case "pptx":
      body = """
        from pptx import Presentation
        slides = Presentation()
        slide = slides.slides.add_slide(slides.slide_layouts[0])
        slide.shapes.title.text = 'Yuji sample'
        slides.save(out)
        """
    default: return nil
    }
    let script = "import io\nout = io.BytesIO()\n" + body + "\ndef process(data): return out.getvalue()"
    return try await PythonSandbox.run(script, input: Data())
  }

  static func validate(_ data: Data, as format: PythonScript.Format) async throws {
    let invalid = VoiceError("未生成可读取的无宏 \(format.rawValue.uppercased()) 文档，未保存")
    guard isOffice(format), data.starts(with: [0x50, 0x4b, 3, 4]) else { throw invalid }
    let source = """
      import io, zipfile
      from defusedxml import ElementTree as XML

      def process(data):
          kind = '\(format.rawValue)'
          part, mime = {
              'xlsx': ('xl/workbook.xml', 'spreadsheetml.sheet'),
              'docx': ('word/document.xml', 'wordprocessingml.document'),
              'pptx': ('ppt/presentation.xml', 'presentationml.presentation')
          }[kind]
          try:
              with zipfile.ZipFile(io.BytesIO(data)) as archive:
                  entries = archive.infolist()
                  names = set()
                  if sum(e.file_size for e in entries) > 128000000:
                      return b'bad'
                  for e in entries:
                      path = e.filename.casefold()
                      # python-pptx includes an ordinary printer settings part in its built-in template.
                      printer = kind == 'pptx' and path == 'ppt/printersettings/printersettings1.bin'
                      if (path in names or path.startswith('/') or '..' in path.split('/') or '\\\\' in path
                          or e.flag_bits & 1 or '/activex/' in path or '/embeddings/' in path
                          or (not printer and not e.is_dir() and not path.endswith((
                              '.xml', '.rels', '.png', '.jpg', '.jpeg', '.gif', '.bmp', '.tif', '.tiff', '.wmf', '.emf')))):
                          return b'bad'
                      names.add(path)
                  if archive.testzip() is not None:
                      return b'bad'
                  types = XML.fromstring(archive.read('[Content_Types].xml'), forbid_dtd=True)
                  expected = 'application/vnd.openxmlformats-officedocument.' + mime + '.main+xml'
                  if not any(t.get('PartName') == '/' + part and t.get('ContentType') == expected for t in types):
                      return b'bad'
                  for declaration in types:
                      value = declaration.get('ContentType', '').casefold()
                      if any(token in value for token in ['macroenabled', 'vbaproject', 'activex', 'oleobject']):
                          return b'bad'
                  for e in entries:
                      if e.filename.endswith('.rels'):
                          links = XML.fromstring(archive.read(e), forbid_dtd=True)
                          if any(link.get('TargetMode', '').casefold() == 'external' for link in links):
                              return b'bad'
              stream = io.BytesIO(data)
              if kind == 'xlsx':
                  from openpyxl import load_workbook
                  book = load_workbook(stream, read_only=True, keep_links=False)
                  valid = bool(book.worksheets)
                  for sheet in book.worksheets:
                      next(sheet.iter_rows(values_only=True), None)
                  book.close()
              elif kind == 'docx':
                  from docx import Document
                  valid = Document(stream).element.body is not None
              else:
                  from pptx import Presentation
                  valid = len(Presentation(stream).slides) > 0
              return b'OK' if valid else b'bad'
          except Exception:
              return b'bad'
      """
    guard try await PythonSandbox.run(source, input: data) == Data("OK".utf8) else { throw invalid }
  }
}

extension OfficeDocument {
  /// Keep the short text and image prompts unchanged unless the request actually involves Office.
  static func prompt(for requirements: FileRequirements, many: Bool, inputTypes: String) -> String? {
    let knownInputs = inputTypes.components(separatedBy: ", ")
    let source = requirements.inputFormat ?? (knownInputs.count == 1 ? knownInputs.first : nil)
    let output = requirements.format
    let officeInput = ["xls", "xlsx", "docx", "pptx"].contains(source ?? "")
    guard officeInput || output.map(isOffice) == true else { return nil }
    let target = output?.rawValue ?? "EXT"
    var prompt = """
      Return Python 3.13 source only. First two lines:
      # output: \(target)
      from yuji_progress import progress, track
      Then imports and def \(many ? "process_many(files)" : "process(data)"):
      \(many ? "files is a list of bytes. Combine ALL inputs in order into ONE output. Use for data in track(files):" : "data is file bytes. Call progress(1, 3) after reading, progress(2, 3) after processing, progress(3, 3) after encoding.")
      Use import io and in-memory streams only. Return bytes. Never create paths, external links,
      macros, shell commands or downloads. No comments after the first line. Do not catch exceptions.
      """
    switch source {
    case "xlsx":
      prompt += "\nRead XLSX with openpyxl.load_workbook(io.BytesIO(data), read_only=True, data_only=True). Use sheet.iter_rows(values_only=True)."
    case "xls":
      prompt += "\nRead legacy XLS with xlrd.open_workbook(file_contents=data) and sheet.row_values(i)."
    case "docx":
      prompt += "\nRead DOCX with docx.Document(io.BytesIO(data)). Use p.text for p in doc.paragraphs."
    case "pptx":
      prompt += "\nRead PPTX with pptx.Presentation(io.BytesIO(data)). Iterate slides and shapes where shape.has_text_frame."
    case "csv":
      prompt += "\nRead CSV with csv.reader(io.StringIO(data.decode('utf-8-sig'), newline='')). Preserve quoted fields."
    case "json": prompt += "\nParse JSON with json.loads(data.decode('utf-8-sig'))."
    case "pdf": prompt += "\nUse pypdf.PdfReader(io.BytesIO(data)). Read page.extract_text() or ''."
    case "jpg", "jpeg", "png", "webp", "heic", "heif": prompt += "\nPass each image as io.BytesIO(data)."
    default:
      if !officeInput { prompt += "\nFor text input read data.decode('utf-8-sig').splitlines()." }
    }
    switch output {
    case .xlsx:
      prompt += """

        Use import xlsxwriter. Write XLSX exactly like this, adapting the rows:
        out = io.BytesIO()
        book = xlsxwriter.Workbook(out, {'in_memory': True, 'strings_to_formulas': False, 'strings_to_urls': False})
        sheet = book.add_worksheet()
        for i, row in enumerate(rows):
            sheet.write_row(i, 0, row)
        book.close()
        return out.getvalue()
        Each row must be a list or tuple. For one text cell use [line].
        """
    case .docx:
      prompt += "\nUse from docx import Document. Create a Document(), add_paragraph(line) per paragraph, save to out = io.BytesIO(), return out.getvalue()."
    case .pptx:
      prompt += """

        Use from pptx import Presentation. Create deck = Presentation().
        Add at least one slide via slide = deck.slides.add_slide(deck.slide_layouts[1]).
        Set slide.shapes.title.text and slide.placeholders[1].text. For image slides use slide_layouts[6].
        Save with out = io.BytesIO(); deck.save(out); return out.getvalue().
        """
    case .csv:
      prompt += "\nUse out = io.StringIO(newline='') and csv.writer(out).writerows(rows). Return out.getvalue().encode('utf-8')."
    case .txt, .md, .json:
      prompt += "\nEncode the final text as UTF-8 bytes."
    case nil:
      prompt += "\nReplace EXT with the requested output format: txt, md, csv, json, xlsx, docx or pptx."
    default: break
    }
    return prompt + "\nIf impossible, return only UNSUPPORTED."
  }
}
