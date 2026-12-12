import SwiftUI

struct ScriptPackageSettings: View {
  @ObservedObject var store: ScriptPackageManager
  @State private var removing: ScriptPackage?

  var body: some View {
    SettingsPage(.packages) {
      SettingsForm {
        Text("语记只从 PyPI 下载下列指定版本，校验通过后才会启用。脚本离线运行，你的文件不会上传。")
          .settingsNote()
          .fixedSize(horizontal: false, vertical: true)

        if let requested = store.requested {
          SettingsGroup("本次任务需要") {
            row(requested)
            Divider()
            HStack {
              Text("安装后任务会自动继续。离开此页将取消本次任务。").settingsNote()
              Spacer()
              Button("取消本次任务") { store.decline() }.fixedSize()
            }.settingsRow()
          }
        }

        let other = ScriptPackage.allCases.filter { $0 != store.requested }
        SettingsGroup(store.requested == nil ? nil : "其他扩展") {
          ForEach(other) { package in
            if package != other.first { Divider() }
            row(package)
          }
        }
      }
    }
    .alert("移除扩展？", isPresented: Binding(
      get: { removing != nil }, set: { if !$0 { removing = nil } }
    ), presenting: removing) { package in
      Button("移除", role: .destructive) { store.remove(package) }
      Button("取消", role: .cancel) {}
    } message: { package in
      Text("移除「\(package.displayName)」会删除本机的 \(package.name)。下次使用相关技能时需要重新下载。")
    }
  }

  private func row(_ package: ScriptPackage) -> some View {
    let status = store.status(package)
    return HStack(spacing: 12) {
      Image(systemName: package.systemImage)
        .font(.system(size: 22, weight: .medium))
        .foregroundStyle(.tint)
        .frame(width: 32)
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 4) {
        HStack(spacing: 6) {
          Text(package.displayName).font(.headline)
          PackageInfoButton(package: package)
        }
        Text(package.purpose)
        Text("\(package.name) \(package.version)  ·  \(package.sizeText)").settingsNote()
        if case .failed(let message) = status {
          Text(verbatim: message)
            .font(SettingsStyle.note)
            .foregroundStyle(.red)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
        }
      }
      Spacer(minLength: SettingsStyle.controlGap)
      actions(package, status: status)
        .fixedSize()
    }
    .padding(.vertical, 5)
    .settingsRow()
  }

  @ViewBuilder private func actions(_ package: ScriptPackage, status: ScriptPackageStatus) -> some View {
    switch status {
    case .installed:
      Label("已安装", systemImage: "checkmark.circle").settingsNote()
      Button("移除…") { removing = package }
        .accessibilityLabel("移除\(package.displayName)")
    case .downloading(let fraction):
      if fraction < 1 {
        ProgressView(value: fraction)
          .frame(width: 84)
          .accessibilityLabel("正在下载\(package.displayName)")
        Text(fraction, format: .percent.precision(.fractionLength(0)))
          .font(SettingsStyle.note.monospacedDigit())
          .frame(width: 38, alignment: .trailing)
      } else {
        ProgressView().controlSize(.small)
        Text("正在验证…").settingsNote()
      }
      if store.requested != package {
        Button("取消下载") { store.cancel(package) }
          .accessibilityLabel("取消下载\(package.displayName)")
      }
    case .available, .failed:
      let retry = if case .failed = status { true } else { false }
      if store.requested == package {
        Button(retry ? "重试并继续" : "下载并继续") { store.download(package) }
          .buttonStyle(.borderedProminent)
      } else {
        Button(retry ? "重试" : "下载") { store.download(package) }
          .accessibilityLabel((retry ? "重试下载" : "下载") + package.displayName)
      }
    }
  }
}

private struct PackageInfoButton: View {
  let package: ScriptPackage
  @State private var showing = false

  var body: some View {
    Button { showing = true } label: {
      Image(systemName: "info.circle")
    }
    .buttonStyle(.borderless)
    .accessibilityLabel("\(package.displayName)的下载信息")
    .help("查看下载来源和校验值")
    .popover(isPresented: $showing) {
      VStack(alignment: .leading, spacing: 10) {
        Text("\(package.name) \(package.version)").font(.headline)
        Text("PyPI · \(package.sourceURL.host ?? "") · \(package.sizeText)")
        Text(verbatim: package.sourceURL.lastPathComponent).settingsNote()
        Divider()
        Text("SHA-256 校验值").font(SettingsStyle.label)
        Text(verbatim: package.sha256)
          .font(.system(.callout, design: .monospaced))
          .fixedSize(horizontal: false, vertical: true)
      }
      .textSelection(.enabled)
      .frame(width: 308, alignment: .leading)
      .padding(SettingsStyle.sectionGap)
    }
  }
}

private extension ScriptPackage {
  var displayName: String {
    switch self {
    case .pypdf: "PDF 文档处理"
    case .qrcode: "二维码生成"
    case .charsetNormalizer: "文本编码识别"
    }
  }

  var systemImage: String {
    switch self {
    case .pypdf: "doc.richtext"
    case .qrcode: "qrcode"
    case .charsetNormalizer: "character.magnify"
    }
  }

  var purpose: String {
    switch self {
    case .pypdf: "合并 PDF、提取页面或读取文档中的文字。"
    case .qrcode: "将文字或网址转成二维码图片。"
    case .charsetNormalizer: "识别文本文件的编码，帮助处理乱码。"
    }
  }

  var sizeText: String {
    ByteCountFormatter.string(fromByteCount: Int64(byteCount), countStyle: .file)
  }
}
