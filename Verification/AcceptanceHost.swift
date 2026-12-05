import AppKit
let app=NSApplication.shared
app.setActivationPolicy(.regular)
let bar = NSMenu()
let edit = NSMenuItem()
bar.addItem(edit)
let menu = NSMenu(title: "Edit")
edit.submenu = menu
menu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
app.mainMenu = bar
let win=NSWindow(contentRect:NSRect(x:100,y:120,width:420,height:180),styleMask:[.titled,.closable],backing:.buffered,defer:false)
win.title="语记 · 写回验收"
final class RewriteTestEditor: NSTextView {
  override func paste(_ sender: Any?) {
    if !CommandLine.arguments.contains("--with-swallowed-rewrite") { super.paste(sender) }
  }
}
let tv=RewriteTestEditor(frame:NSRect(x:0,y:0,width:420,height:180))
tv.isRichText=false;tv.string=CommandLine.arguments.contains("--with-swallowed-rewrite") ? "原句需要修改" : "";tv.isEditable = !CommandLine.arguments.contains("--with-readonly-editor")
win.contentView=tv;win.makeKeyAndOrderFront(nil);win.makeFirstResponder(tv)
app.activate(ignoringOtherApps:true)
app.run()
