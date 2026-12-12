import SwiftUI

struct ScriptPackageSettings: View {
  @ObservedObject var store: ScriptPackageManager

  var body: some View {
    SettingsPage(.packages) {
      SettingsForm {
        Text("常用扩展已内置。缺少扩展时，语记只从指定来源自动下载并校验，文件始终在本机处理。")
          .settingsNote()
          .fixedSize(horizontal: false, vertical: true)

        SettingsGroup("办公文档") {
          row("Word 文档", "读取和生成 DOCX 文档", "doc.text")
          Divider()
          row("Excel 表格", "读取 XLS、XLSX，整理数据并导出 XLSX", "tablecells")
          Divider()
          row("PowerPoint 演示文稿", "读取和生成 PPTX 幻灯片", "rectangle.on.rectangle")
          Divider()
          row("PDF 文档", "合并 PDF、提取页面或读取文档中的文字", "doc.richtext", package: .pypdf)
        }

        SettingsGroup("常用工具") {
          row("二维码生成", "将文字或网址转成二维码图片", "qrcode", package: .qrcode)
          Divider()
          row("文本编码识别", "识别文件编码，帮助处理乱码", "character.magnify", package: .charsetNormalizer)
        }
      }
    }
  }

  private func row(_ title: String, _ detail: String, _ symbol: String, package: ScriptPackage? = nil) -> some View {
    let status = package.map { store.status($0) } ?? .bundled
    return HStack(spacing: 12) {
      Image(systemName: symbol)
        .font(.system(size: 19, weight: .medium))
        .foregroundStyle(.tint)
        .frame(width: 26)
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 3) {
        Text(title).font(SettingsStyle.label)
        Text(detail).settingsNote().fixedSize(horizontal: false, vertical: true)
        if case .failed(let message) = status {
          Text(verbatim: message)
            .font(SettingsStyle.note)
            .foregroundStyle(.red)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
      Spacer(minLength: SettingsStyle.controlGap)
      statusLabel(status).fixedSize()
    }
    .settingsRow()
  }

  @ViewBuilder private func statusLabel(_ status: ScriptPackageStatus) -> some View {
    switch status {
    case .bundled:
      Label("已内置", systemImage: "checkmark.circle").settingsNote()
    case .installed:
      Label("已下载", systemImage: "checkmark.circle").settingsNote()
    case .downloading(let fraction):
      if fraction < 1 {
        ProgressView(value: fraction)
          .frame(width: 84)
          .accessibilityLabel("正在下载扩展")
        Text(fraction, format: .percent.precision(.fractionLength(0)))
          .font(SettingsStyle.note.monospacedDigit())
          .frame(width: 38, alignment: .trailing)
      } else {
        Text("正在校验…").settingsNote()
      }
    case .available:
      Label("按需下载", systemImage: "arrow.down.circle").settingsNote()
    case .failed:
      Label("下载失败", systemImage: "exclamationmark.circle").settingsNote()
    }
  }
}
