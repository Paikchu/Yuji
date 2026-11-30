import AppKit
let app=NSApplication.shared
app.setActivationPolicy(.regular)
let win=NSWindow(contentRect:NSRect(x:100,y:120,width:420,height:180),styleMask:[.titled,.closable],backing:.buffered,defer:false)
win.title="语记 · 写回验收"
let tv=NSTextView(frame:NSRect(x:0,y:0,width:420,height:180))
tv.isRichText=false;tv.string="";tv.isEditable=true
win.contentView=tv;win.makeKeyAndOrderFront(nil);win.makeFirstResponder(tv)
app.activate(ignoringOtherApps:true)
app.run()
