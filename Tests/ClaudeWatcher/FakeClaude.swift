import AppKit

// Stand-in for Claude.app in CI (the real one needs a signed-in account). It shows a
// session list and a send button that turns into a Stop button when told to.
let app = NSApplication.shared
app.setActivationPolicy(.regular)
let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 480, height: 320),
                      styleMask: [.titled, .closable], backing: .buffered, defer: false)
window.title = "Claude"
let send = NSButton(title: "", target: nil, action: nil)
send.frame = NSRect(x: 400, y: 10, width: 60, height: 30)
send.setAccessibilityLabel("Send message")
let session = NSButton(title: "", target: nil, action: nil)
session.frame = NSRect(x: 10, y: 200, width: 200, height: 30)
session.setAccessibilityLabel("Stop the leak")   // a title that must not count as Stop
window.contentView?.addSubview(send)
window.contentView?.addSubview(session)
window.makeKeyAndOrderFront(nil)
Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { _ in
    let mode = (try? String(contentsOfFile: "/tmp/fake-claude-mode", encoding: .utf8))?
        .trimmingCharacters(in: .whitespacesAndNewlines) ?? "idle"
    send.setAccessibilityLabel(mode == "stop" ? "중지" : "Send message")
    session.setAccessibilityLabel(mode == "list" ? "Stop the leak, Claude가 작업 중입니다" : "Stop the leak")
}
app.run()
