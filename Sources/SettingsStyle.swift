import SwiftUI

enum SettingsStyle {
  static let margin: CGFloat = 24
  static let sectionGap: CGFloat = 16
  static let inset: CGFloat = 14
  static let controlGap: CGFloat = 8
  static let rowHeight: CGFloat = 42
  static let heading = Font.title2.weight(.semibold)
  static let label = Font.body.weight(.medium)
  static let note = Font.callout
}

struct SettingsPage<Actions: View, Content: View>: View {
  let pane: SettingsPane
  let actions: Actions
  let content: Content

  init(
    _ pane: SettingsPane,
    @ViewBuilder actions: () -> Actions = { EmptyView() },
    @ViewBuilder content: () -> Content
  ) {
    self.pane = pane
    self.actions = actions()
    self.content = content()
  }

  var body: some View {
    VStack(alignment: .leading, spacing: SettingsStyle.sectionGap) {
      HStack(spacing: SettingsStyle.controlGap) {
        Text(pane.rawValue).font(SettingsStyle.heading).accessibilityAddTraits(.isHeader)
        Spacer()
        actions
      }
      .frame(minHeight: 26)
      content
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .padding(SettingsStyle.margin)
    .font(.body)
    .controlSize(.regular)
    .textFieldStyle(.roundedBorder)
  }
}

struct SettingsGroup<Content: View>: View {
  let title: String?
  let content: Content

  init(_ title: String? = nil, @ViewBuilder content: () -> Content) {
    self.title = title
    self.content = content()
  }

  var body: some View {
    VStack(alignment: .leading, spacing: SettingsStyle.controlGap) {
      if let title {
        Text(title).font(.headline).accessibilityAddTraits(.isHeader)
      }
      VStack(alignment: .leading, spacing: 0) { content }
        .padding(.horizontal, SettingsStyle.inset)
        .settingsSurface()
    }
  }
}

extension View {
  func settingsSurface() -> some View {
    background(.quinary, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
  }

  func settingsRow() -> some View {
    padding(.vertical, SettingsStyle.controlGap)
      .frame(maxWidth: .infinity, minHeight: SettingsStyle.rowHeight, alignment: .leading)
  }

  func settingsNote() -> some View {
    font(SettingsStyle.note).foregroundStyle(.secondary)
  }

  func settingsEditor() -> some View {
    font(.body)
      .scrollContentBackground(.hidden)
      .padding(8)
      .frame(minHeight: 140)
      .background(.background, in: RoundedRectangle(cornerRadius: 6))
      .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.separator).allowsHitTesting(false))
  }
}

struct SettingsSearchField: View {
  let prompt: String
  @Binding var query: String
  @FocusState private var focused: Bool

  var body: some View {
    HStack(spacing: 6) {
      Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
      TextField(prompt, text: $query).textFieldStyle(.plain).focused($focused)
      if !query.isEmpty {
        Button {
          query = ""
          focused = true
        } label: {
          Image(systemName: "xmark.circle.fill")
        }
        .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("清除搜索")
      }
    }
    .padding(.horizontal, 8)
    .frame(minHeight: 26)
    .frame(width: 210)
    .background(.quinary, in: RoundedRectangle(cornerRadius: 6))
    .overlay {
      if focused {
        RoundedRectangle(cornerRadius: 6).strokeBorder(.tint, lineWidth: 2).allowsHitTesting(false)
      }
    }
  }
}

struct SettingsEmptyState: View {
  let title: String
  var hint: String? = nil

  var body: some View {
    VStack(spacing: SettingsStyle.controlGap) {
      Text(title).font(SettingsStyle.label)
      if let hint { Text(hint).settingsNote().multilineTextAlignment(.center) }
    }
    .padding(SettingsStyle.sectionGap)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .settingsSurface()
  }
}

struct SettingsForm<Content: View>: View {
  @ViewBuilder var content: Content

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: SettingsStyle.sectionGap) { content }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    .scrollBounceBehavior(.basedOnSize)
  }
}

struct SettingsSplit<ListContent: View, Detail: View>: View {
  @ViewBuilder var list: ListContent
  @ViewBuilder var detail: Detail

  var body: some View {
    HSplitView {
      list
        .listStyle(.inset)
        .scrollContentBackground(.hidden)
        .frame(minWidth: 192, idealWidth: 224, maxWidth: 260, maxHeight: .infinity)
        .settingsSurface()
        .padding(.trailing, SettingsStyle.controlGap)
      detail
        .frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(.leading, SettingsStyle.sectionGap)
        .padding(.vertical, SettingsStyle.controlGap)
    }
  }
}

struct SettingsSheet<Content: View>: View {
  let title: String
  let content: Content

  init(_ title: String, @ViewBuilder content: () -> Content) {
    self.title = title
    self.content = content()
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(title).font(SettingsStyle.heading).accessibilityAddTraits(.isHeader)
      content
    }
    .font(.body)
    .textFieldStyle(.roundedBorder)
    .controlSize(.regular)
    .frame(width: 420)
    .padding(SettingsStyle.margin)
  }
}
