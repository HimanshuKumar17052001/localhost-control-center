// Presses real keys in the real app and checks what they do: shortcuts in the text fields,
// what is pasted, and that no key ever lands in the app behind it, here a small text window
// of its own (`keys --behind`): TextEdit often opens no document on GitHub's Macs.
//
//   swiftc Tests/keys/main.swift -o /tmp/keys && /tmp/keys build/LocalhostControlCenter.app shots
//
// (Not in this folder: beside Resources/Info.plist, macOS takes the program for the app.)
//
// Made for GitHub's Macs: it types, clicks and fills the clipboard. On a Mac that someone
// uses, `./keys --beside <pid> shots` tests a copy of the app that runs already, with its
// run box open: the keys go to that process only, it waits until nobody has touched the
// Mac for a while, and as soon as someone does it ends the copy and puts the clipboard back.
import AppKit
import ApplicationServices
import Carbon.HIToolbox

setvbuf(stdout, nil, _IOLBF, 0)
let mine = "mine, not to be touched"
if CommandLine.arguments[1] == "--behind" {
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    let window = NSWindow(contentRect: NSRect(x: 150, y: 150, width: 400, height: 250), styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
    let text = NSTextView(frame: window.contentLayoutRect)
    text.allowsUndo = true
    text.string = mine
    window.title = "Behind"
    window.contentView = text
    // What a key meant for the panel would do here, should it arrive.
    let menu = NSMenu()
    for (title, action, key) in [("Quit", #selector(NSApplication.terminate(_:)), "q"), ("Hide", #selector(NSApplication.hide(_:)), "h"), ("Close", #selector(NSWindow.performClose(_:)), "w"), ("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"), ("Undo", Selector(("undo:")), "z"), ("Paste", #selector(NSText.paste(_:)), "v"), ("Select All", #selector(NSText.selectAll(_:)), "a")] {
        menu.addItem(withTitle: title, action: action, keyEquivalent: key)
    }
    app.mainMenu = NSMenu()
    app.mainMenu!.addItem(NSMenuItem())
    app.mainMenu!.items[0].submenu = menu
    window.makeKeyAndOrderFront(nil)
    window.makeFirstResponder(text)
    app.activate(ignoringOtherApps: true)
    app.run()
}
let beside = CommandLine.arguments[1] == "--beside" ? pid_t(CommandLine.arguments[2]) : nil
guard beside != nil || ProcessInfo.processInfo.environment["GITHUB_ACTIONS"] == "true" else {
    print("This types on the Mac it runs on, so it only runs on a test machine.")
    exit(2)
}
let shots = CommandLine.arguments.last!
try? FileManager.default.createDirectory(atPath: shots, withIntermediateDirectories: true)
var failed = 0, taken = 0

// MARK: - Helpers

func pause(_ seconds: Double) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }

@discardableResult
func until(_ seconds: Double, _ done: () -> Bool) -> Bool {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end { if done() { return true }; pause(0.1) }
    return done()
}

@discardableResult
func run(_ tool: String, _ arguments: String...) -> String {
    let process = Process(), pipe = Pipe()
    process.executableURL = URL(fileURLWithPath: tool)
    process.arguments = arguments
    process.standardOutput = pipe
    try? process.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return String(decoding: data, as: UTF8.self)
}

func shot(_ name: String) {
    taken += 1
    // Someone's own windows are not for pictures.
    guard beside == nil else { return }
    run("/usr/sbin/screencapture", "-x", "\(shots)/\(String(format: "%02d", taken))-\(name.replacingOccurrences(of: " ", with: "-")).png")
}

func check(_ name: String, _ passed: Bool, _ detail: @autoclosure () -> String = "") {
    if !passed { failed += 1; shot("failed-\(name)") }
    print("\(passed ? "PASS" : "FAIL")  \(name)\(passed ? "" : "  \(detail().debugDescription), the keyboard is with \(keyboardOwner())")")
}

/// The program the keys go to: something of macOS's own may take them.
func keyboardOwner() -> String {
    guard let focused = value(AXUIElementCreateSystemWide(), kAXFocusedApplicationAttribute), CFGetTypeID(focused) == AXUIElementGetTypeID() else { return "nobody" }
    var id: pid_t = 0
    AXUIElementGetPid(focused as! AXUIElement, &id)
    return NSRunningApplication(processIdentifier: id)?.localizedName ?? "process \(id)"
}

/// Checks that a text is what it should be, and says what it was if not.
func check(_ name: String, _ found: @autoclosure () -> String?, is wanted: String) {
    let passed = until(3) { found() == wanted }
    check(name, passed, "\((found() ?? "nothing").prefix(160)) instead of \(wanted.prefix(160))")
}

// MARK: - Someone at the Mac

/// Seconds since the keyboard, the mouse or the trackpad was touched. Not of the HID state,
/// which counts the keys this sends to the app as well.
func idle() -> Double { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!) }
let saved = (NSPasteboard.general.pasteboardItems ?? []).map { item in
    item.types.reduce(into: [NSPasteboard.PasteboardType: Data]()) { $0[$1] = item.data(forType: $1) }
}

func putBack() {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.writeObjects(saved.map { types in
        let item = NSPasteboardItem()
        types.forEach { item.setData($1, forType: $0) }
        return item
    })
}

if let beside {
    print("waiting until nobody uses the Mac")
    guard until(1500, { idle() > 20 }) else { print("someone is at the Mac"); kill(beside, SIGTERM); exit(75) }
    Thread.detachNewThread {
        while true {
            usleep(15_000)
            guard idle() < 1 else { continue }
            kill(beside, SIGKILL)
            putBack()
            print("stopped: someone is back at the Mac")
            exit(75)
        }
    }
}

// MARK: - Keys, mouse and clipboard

func send(_ event: CGEvent) {
    if let beside { event.postToPid(beside) } else { event.post(tap: .cghidEventTap) }
}

func key(_ code: Int, _ flags: CGEventFlags = []) {
    for down in [true, false] {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code), keyDown: down)!
        event.flags = flags
        send(event)
        usleep(20_000)
    }
    pause(0.25)
}

func command(_ code: Int, _ more: CGEventFlags = []) { key(code, more.union(.maskCommand)) }

func type(_ text: String) {
    for character in text {
        var units = Array(String(character).utf16)
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down)!
            event.flags = []
            event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: &units)
            send(event)
            usleep(8000)
        }
    }
    pause(0.3)
}

func point(_ place: CGPoint) {
    CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: place, mouseButton: .left)!.post(tap: .cghidEventTap)
    pause(0.15)
}

func click(_ place: CGPoint, times: Int = 1) {
    point(place)
    for count in 1...times {
        for kind in [CGEventType.leftMouseDown, .leftMouseUp] {
            let event = CGEvent(mouseEventSource: nil, mouseType: kind, mouseCursorPosition: place, mouseButton: .left)!
            event.setIntegerValueField(.mouseEventClickState, value: Int64(count))
            event.post(tap: .cghidEventTap)
            usleep(30_000)
        }
    }
    pause(0.3)
}

var clipboard: String? {
    get { NSPasteboard.general.string(forType: .string) }
    set {
        NSPasteboard.general.clearContents()
        if let newValue { NSPasteboard.general.setString(newValue, forType: .string) }
        pause(0.1)
    }
}

// MARK: - What is on the screen

func value(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
    var value: CFTypeRef?
    AXUIElementCopyAttributeValue(element, name as CFString, &value)
    return value
}

func frame(_ element: AXUIElement) -> CGRect {
    var frame = CGRect.zero
    if let place = value(element, kAXPositionAttribute) { AXValueGetValue(place as! AXValue, .cgPoint, &frame.origin) }
    if let size = value(element, kAXSizeAttribute) { AXValueGetValue(size as! AXValue, .cgSize, &frame.size) }
    return frame
}

func middle(_ element: AXUIElement) -> CGPoint { let box = frame(element); return CGPoint(x: box.midX, y: box.midY) }

/// Everything in an app's windows, not the menus: the Apple menu is one of them.
func all(_ element: AXUIElement, _ depth: Int = 0) -> [AXUIElement] {
    guard depth < 40, value(element, kAXRoleAttribute) as? String != kAXMenuBarRole else { return [] }
    return [element] + ((value(element, kAXChildrenAttribute) as? [AXUIElement]) ?? []).flatMap { all($0, depth + 1) }
}

func words(_ element: AXUIElement) -> [String] {
    [kAXDescriptionAttribute, kAXTitleAttribute, kAXPlaceholderValueAttribute, kAXValueAttribute].compactMap { value(element, $0) as? String }
}

var app: AXUIElement!

func find(_ text: String, role: String? = nil) -> AXUIElement? {
    all(app).first { element in
        (role == nil || value(element, kAXRoleAttribute) as? String == role) && words(element).contains { $0.contains(text) }
    }
}

func press(_ label: String) {
    var found: AXUIElement?
    guard until(8, { found = find(label, role: kAXButtonRole); return found != nil }), let found else {
        check("there is a button \(label)", false, all(app).flatMap(words).joined(separator: " / "))
        return
    }
    AXUIElementPerformAction(found, kAXPressAction as CFString)
    pause(0.5)
}

/// Whether the panel shows there: the desktop behind it is black.
func shows(_ place: CGPoint) -> Bool {
    let file = NSTemporaryDirectory() + "spot.png"
    run("/usr/sbin/screencapture", "-x", "-R", "\(Int(place.x)),\(Int(place.y)),2,2", file)
    let color = (try? Data(contentsOf: URL(fileURLWithPath: file))).flatMap { NSBitmapImageRep(data: $0) }?.colorAt(x: 0, y: 0)?.usingColorSpace(.deviceRGB)
    return (color?.brightnessComponent ?? 0) > 0.06
}
let screen = CGDisplayBounds(CGMainDisplayID()), strip = CGPoint(x: screen.midX, y: 10), nowhere = CGPoint(x: 700, y: 700)

/// The text field that has the keyboard.
var field: AXUIElement? {
    guard let focused = value(app, kAXFocusedUIElementAttribute), CFGetTypeID(focused) == AXUIElementGetTypeID() else { return nil }
    return (focused as! AXUIElement)
}
var text: String? { field.flatMap { value($0, kAXValueAttribute) as? String } }
var selection: String? { field.flatMap { value($0, kAXSelectedTextAttribute) as? String } }

/// Empties the field without a shortcut, so one broken shortcut fails one check.
func clear() {
    guard let field else { return }
    AXUIElementSetAttributeValue(field, kAXValueAttribute as CFString, "" as CFString)
    pause(0.3)
}

// MARK: - The machine

print("macOS \(ProcessInfo.processInfo.operatingSystemVersionString), may read the screen: \(AXIsProcessTrusted()), may post keys: \(CGPreflightPostEventAccess())")
var behind: NSRunningApplication?
let behindText = { () -> String? in
    behind.flatMap { behind in all(AXUIElementCreateApplication(behind.processIdentifier)).first { value($0, kAXRoleAttribute) as? String == kAXTextAreaRole } }.flatMap { value($0, kAXValueAttribute) as? String }
}
let behindIsInFront = { NSWorkspace.shared.frontmostApplication?.processIdentifier == behind?.processIdentifier }
var pid = beside ?? 0
/// Opens the app with its panel, and waits for its process.
func launch() throws {
    // What a Mac may do to typed text: none of it belongs in a command.
    let corrections = ["NSAutomaticQuoteSubstitutionEnabled", "NSAutomaticDashSubstitutionEnabled", "NSAutomaticSpellingCorrectionEnabled", "NSAutomaticTextReplacementEnabled", "NSAutomaticPeriodSubstitutionEnabled", "NSAutomaticCapitalizationEnabled"]
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    process.arguments = ["-g", CommandLine.arguments[1], "--args", "--open-panel", "-checkForUpdates", "NO"] + corrections.flatMap { ["-\($0)", "YES"] }
    try process.run()
    until(20) {
        pid = NSWorkspace.shared.runningApplications.first { $0.bundleIdentifier == "dev.localhostcontrolcenter.app" && $0.bundleURL?.pathExtension == "app" }?.processIdentifier ?? 0
        return pid != 0
    }
    app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 3)
}

if beside == nil {
    let other = Process()
    other.executableURL = Bundle.main.executableURL
    other.arguments = ["--behind"]
    try other.run()
    // A machine that was just started can take minutes for this.
    until(120) { behind = NSRunningApplication(processIdentifier: other.processIdentifier); return behindText() == mine }
    if !until(5, behindIsInFront) { click(CGPoint(x: 350, y: CGDisplayBounds(CGMainDisplayID()).maxY - 250)) }
    check("another app is behind it", until(10) { behindIsInFront() && behindText() == mine }, behindText() ?? "nothing")
    try launch()
}
if beside != nil {
    app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 3)
}
let isRunning = { kill(pid, 0) == 0 }
check("the panel is open", until(180) { find("Run a command", role: kAXButtonRole) != nil })
pause(1)
shot("panel")
if beside == nil {
    point(strip)
    check("pointing at the strip opens the panel", until(8) { shows(CGPoint(x: screen.midX - 165, y: 300)) })
}
if beside == nil, let button = find("Run a command", role: kAXButtonRole) { point(CGPoint(x: middle(button).x + 60, y: middle(button).y + 60)) }
press("Run a command")
until(5) { text != nil }
check("the run box has the keyboard", text, is: "")
guard text != nil else { print("nothing to type in"); if beside != nil { putBack() }; kill(pid, SIGTERM); exit(1) }

// MARK: - The run box

type("echo one two")
check("typing", text, is: "echo one two")
command(kVK_ANSI_A)
check("Command-A selects all", selection, is: "echo one two")
clipboard = "before"
command(kVK_ANSI_C)
check("Command-C copies", clipboard, is: "echo one two")
check("and leaves the text", text, is: "echo one two")
command(kVK_ANSI_X)
check("Command-X cuts", text, is: "")
command(kVK_ANSI_V)
check("Command-V pastes", text, is: "echo one two")
command(kVK_ANSI_Z)
check("Command-Z undoes it", text, is: "")
command(kVK_ANSI_Z, .maskShift)
check("Shift-Command-Z does it again", text, is: "echo one two")
// What is run is what shows, also after an undo.
command(kVK_ANSI_Z)
check("undone again", text, is: "")
key(kVK_Return)
pause(2)
check("an undone command does not run", find("Done in") == nil && find("Remove it from") == nil)
command(kVK_ANSI_Z, .maskShift)
shot("run-box")

clear()
type("echo one two")
key(kVK_LeftArrow, [.maskAlternate, .maskShift])
check("Option-Shift-arrow selects a word", selection, is: "two")
clipboard = "three"
command(kVK_ANSI_V)
check("a paste replaces what is selected", text, is: "echo one three")
key(kVK_LeftArrow, .maskCommand)
type("time ")
check("Command-arrow goes to the start", text, is: "time echo one three")
key(kVK_ANSI_E, .maskControl)
key(kVK_Delete, .maskAlternate)
check("Option-Delete deletes a word", text, is: "time echo one ")
key(kVK_Delete, .maskCommand)
check("Command-Delete deletes the line", text, is: "")

// What is copied with nothing selected is what was copied before.
clipboard = "kept"
type("ls")
command(kVK_ANSI_C)
check("Command-C without a selection keeps the clipboard", clipboard, is: "kept")
clear()

for (name, pasted, wanted) in [
    ("quotes, dashes, emoji and accents", "echo \"a\" 'b' -- --x=1 … é 🚀 नमस्ते", "echo \"a\" 'b' -- --x=1 … é 🚀 नमस्ते"),
    ("several lines", "echo one\necho two", "echo one\necho two"),
    ("a trailing line end", "echo one\n", "echo one\n"),
    ("a continued line", "echo one \\\n  two", "echo one \\\n  two"),
    ("tabs", "printf 'a\tb'", "printf 'a\tb'"),
] {
    clear()
    clipboard = pasted
    command(kVK_ANSI_V)
    check("pasting \(name)", text, is: wanted)
}
check("nothing pasted has run", find("Show the output") == nil && find("Done in") == nil)
clear()
clipboard = "echo one\r\necho two\r\n"
command(kVK_ANSI_V)
let windows = text ?? ""
key(kVK_Return)
check("lines from Windows run", until(15) { all(app).flatMap(words).contains { $0.contains("one") && $0.contains("two") && !$0.contains("command not found") } && find("Done in") != nil }, windows)
shot("windows-lines")

clear()
let lines = { (count: Int) in (1...count).map { "echo line number \($0)" }.joined(separator: "\n") }
clipboard = lines(200)
var began = Date()
command(kVK_ANSI_V)
check("200 lines are pasted", text, is: lines(200))
print("      in \(String(format: "%.1f", Date().timeIntervalSince(began))) s")
command(kVK_ANSI_A)
command(kVK_ANSI_X)
check("and cut", text, is: "")
type("ls")
clipboard = lines(20_000)
for (name, more) in [("Command-V", CGEventFlags()), ("Option-Shift-Command-V", [.maskAlternate, .maskShift])] {
    began = Date()
    command(kVK_ANSI_V, more)
    check("20,000 lines are turned down, \(name)", until(10) { find("lines, and this box takes up to 200") != nil }, text ?? "nothing")
    print("      in \(String(format: "%.1f", Date().timeIntervalSince(began))) s")
    check("and the field stays as it was", text, is: "ls")
    if more.isEmpty { shot("too-long") }
    press("Dismiss")
}
if beside == nil, let field {
    // The field's own menu.
    let place = middle(field)
    for kind in [CGEventType.rightMouseDown, .rightMouseUp] {
        CGEvent(mouseEventSource: nil, mouseType: kind, mouseCursorPosition: place, mouseButton: .right)!.post(tap: .cghidEventTap)
        pause(0.1)
    }
    pause(1)
    shot("field-menu")
    // Cut and Copy are off without a selection: the first one the arrow reaches is Paste.
    key(kVK_DownArrow)
    key(kVK_Return)
    check("and from the field's menu", until(10) { find("lines, and this box takes up to 200") != nil }, text ?? "nothing")
    press("Dismiss")
}
key(kVK_RightArrow, .maskCommand)
type(" -a")
check("and goes on", text, is: "ls -a")
clear()
clipboard = lines(150)
command(kVK_ANSI_V)
clipboard = "\n" + lines(100)
command(kVK_ANSI_V)
check("150 lines and 100 more are too many", text, is: lines(150))
press("Dismiss")
clear()
clipboard = lines(200)
command(kVK_ANSI_V)
key(kVK_Return, .maskAlternate)
type("x")
check("so is a line typed below 200", text, is: lines(200) + "\n")
key(kVK_Delete)
check("with the cursor left at the end", text, is: lines(200))
type("y")
check("where typing goes on", text, is: lines(200) + "y")
press("Dismiss")
clear()

NSPasteboard.general.clearContents()
NSPasteboard.general.setData(NSImage(size: NSSize(width: 8, height: 8), flipped: false) { NSColor.red.setFill(); $0.fill(); return true }.tiffRepresentation!, forType: .tiff)
command(kVK_ANSI_V)
check("a picture is not pasted", text, is: "")
let rich = NSAttributedString(string: "echo rich", attributes: [.font: NSFont.boldSystemFont(ofSize: 40), .foregroundColor: NSColor.red])
NSPasteboard.general.clearContents()
NSPasteboard.general.writeObjects([rich])
command(kVK_ANSI_V)
check("styled text is pasted as text", text, is: "echo rich")
shot("styled")

clear()
let typed = "echo \"a b\" 'c' -- it's teh... i dont"
type(typed)
type(" ")
check("typed text is left as it is", text, is: typed + " ")
shot("typed")

// MARK: - After a command ran

clear()
type("printf 'first\\nsecond\\n'")
key(kVK_Return)
check("Return runs it and empties the field", text, is: "")
var output: AXUIElement?
check("its output shows", until(15) { output = all(app).first { (value($0, kAXValueAttribute) as? String)?.hasPrefix("first\nsecond") == true }; return output != nil })
command(kVK_ANSI_Z)
command(kVK_ANSI_Z)
command(kVK_ANSI_Z, .maskShift)
check("Command-Z after a run does no harm", isRunning() && text != nil, text ?? "nothing")
clear()
type("still here")
check("and the field still works", text, is: "still here")
clear()
if let output, beside == nil {
    clipboard = "before"
    let box = frame(output)
    click(CGPoint(x: box.minX + 12, y: box.minY + 7), times: 2)
    command(kVK_ANSI_C)
    check("selected output can be copied", clipboard, is: "first")
    shot("output")
    command(kVK_ANSI_A)
    command(kVK_ANSI_C)
    check("all of it, too", until(2) { clipboard?.contains("first\nsecond") == true }, clipboard ?? "nothing")
}

// MARK: - The other fields

press("Folder, ")
until(3) { text != nil }
type("Lib")
command(kVK_ANSI_A)
check("the folder field: select", selection, is: "Lib")
command(kVK_ANSI_X)
check("the folder field: cut", text, is: "")
clipboard = lines(20_000)
command(kVK_ANSI_V)
check("the folder field: 20,000 lines are turned down", text, is: "")
clipboard = "/usr/"
command(kVK_ANSI_V)
check("the folder field: paste", text, is: "/usr/")
key(kVK_Return)
check("and Return goes there", until(5) { find("Folder, /usr", role: kAXButtonRole) != nil })
key(kVK_Escape)

// MARK: - Other keyboards

func layout(_ id: String) -> Bool {
    let wanted = [kTISPropertyInputSourceID as String: id] as CFDictionary
    guard let list = TISCreateInputSourceList(wanted, true)?.takeRetainedValue() as? [TISInputSource], let source = list.first else { return false }
    TISEnableInputSource(source)
    defer { pause(0.8) }
    return TISSelectInputSource(source) == noErr
}

until(3) { text != nil }

// MARK: - Rows

// Without a text being edited, Command-C is the focused row's.
clear()
key(kVK_Escape)
until(3) { find("Run a command", role: kAXTextFieldRole) == nil }
if beside == nil {
    // The shortcut opens the panel with the keyboard in it; pointing at it does not.
    point(nowhere)
    check("it closes when the pointer leaves", until(8) { !shows(CGPoint(x: screen.midX - 165, y: 300)) })
    key(kVK_ANSI_L, [.maskControl, .maskAlternate, .maskCommand])
    check("Control-Option-Command-L opens it", until(8) { shows(CGPoint(x: screen.midX - 165, y: 300)) })
}
clipboard = "before"
for _ in 1...30 where clipboard == "before" {
    key(kVK_Tab)
    command(kVK_ANSI_C)
}
check("Command-C copies the row that Tab is on", clipboard != "before" && clipboard?.isEmpty == false, clipboard ?? "nothing")
print("      it copied \((clipboard ?? "").prefix(60).debugDescription)")
press("Run a command")
until(3) { text != nil }

// The keyboard layout is the whole Mac's, and so are the app and the keys behind the panel.
/// Command-A with another keyboard, three times at most: the Mac may be slow to switch.
func selectsAll(_ name: String, _ id: String, _ a: Int) -> Bool {
    guard field != nil, layout(id) else { return false }
    clear()
    type("echo x")
    return (1...3).contains { _ in command(a); return until(2) { selection == "echo x" } }
}
if beside == nil {
var later: [(String, String, Int)] = []
for (name, id, a) in [("French", "com.apple.keylayout.French", kVK_ANSI_Q), ("Russian", "com.apple.keylayout.Russian", kVK_ANSI_A), ("Devanagari", "com.apple.keylayout.Devanagari-QWERTY", kVK_ANSI_A), ("Arabic", "com.apple.keylayout.Arabic", kVK_ANSI_A), ("Dvorak", "com.apple.keylayout.Dvorak", kVK_ANSI_A)] {
    if selectsAll(name, id, a) { check("Command-A on a \(name) keyboard", true) } else { shot("first-time-\(name)"); later.append((name, id, a)) }
}
// GitHub's Macs fail at the first switch to some keyboards, in a plain window too.
for (name, id, a) in later {
    check("Command-A on a \(name) keyboard, the second time", selectsAll(name, id, a), selection ?? "nothing")
}
_ = layout("com.apple.keylayout.US")

// MARK: - The app behind it

clear()
type("x")
for (name, code) in [("Q", kVK_ANSI_Q), ("W", kVK_ANSI_W), ("H", kVK_ANSI_H), ("M", kVK_ANSI_M), ("N", kVK_ANSI_N), ("S", kVK_ANSI_S), ("P", kVK_ANSI_P)] {
    command(code)
    check("Command-\(name) quits, closes and hides nothing", isRunning() && behind?.isTerminated == false && behind?.isHidden == false && behindText() == mine, behindText() ?? "no text")
}
shot("before-closing")
clear()
key(kVK_Escape)
pause(0.5)
key(kVK_Escape)
pause(1.5)
check("nothing was typed into the app behind", behindText(), is: mine)
check("which is still in front", behindIsInFront())
clipboard = "pasted"
command(kVK_ANSI_A)
command(kVK_ANSI_V)
check("closed, the shortcuts are that app's again", behindText(), is: "pasted")
shot("closed")

// MARK: - Moving the widget

/// Its window: much larger than what shows of it.
func window() -> CGRect {
    let all = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    return all.filter { $0[kCGWindowOwnerPID as String] as? Int32 == pid }
        .compactMap { CGRect(dictionaryRepresentation: $0[kCGWindowBounds as String] as! CFDictionary) }.first { $0.height > 600 } ?? .zero
}

func drag(from: CGPoint, to: CGPoint, escape: Bool = false) {
    point(from)
    let mouse = { (kind: CGEventType, place: CGPoint) in
        CGEvent(mouseEventSource: nil, mouseType: kind, mouseCursorPosition: place, mouseButton: .left)!.post(tap: .cghidEventTap)
        pause(0.03)
    }
    mouse(.leftMouseDown, from)
    for step in 1...25 { mouse(.leftMouseDragged, CGPoint(x: from.x + (to.x - from.x) * Double(step) / 25, y: from.y + (to.y - from.y) * Double(step) / 25)) }
    pause(0.5)
    if escape { key(kVK_Escape) } else if to.x > from.x { shot("dragging") }
    mouse(.leftMouseUp, to)
    // It opens under the pointer, so the pointer goes where nothing is.
    point(nowhere)
    pause(2)
}

let menuBar = NSScreen.screens[0].frame.maxY - NSScreen.screens[0].visibleFrame.maxY
let home = window()
let isAtHome = { abs(window().midX - home.midX) < 3 && abs(window().minY - home.minY) < 3 }
drag(from: strip, to: CGPoint(x: screen.maxX - 300, y: 500), escape: true)
check("Esc puts it back", until(5, isAtHome), "\(home) -> \(window())")
drag(from: strip, to: CGPoint(x: screen.maxX - 20, y: 500))
check("it goes to the right edge", until(5) { window().maxX > screen.maxX && window().minY < 500 && window().maxY > 500 }, "\(home) -> \(window())")
shot("right-edge")
point(CGPoint(x: screen.maxX - 22, y: 500))
check("and opens there", until(8) { shows(CGPoint(x: screen.maxX - 200, y: 500)) })
let links = find("Run a command", role: kAXButtonRole).map(frame) ?? .zero
check("on the screen", links.height > 5 && screen.contains(links), "\(links)")
shot("right-edge-open")
point(nowhere)
pause(2)
drag(from: CGPoint(x: screen.maxX - 22, y: 500), to: CGPoint(x: 20, y: 600))
check("it goes to the left edge", until(5) { window().minX < 0 }, "\(window())")
drag(from: CGPoint(x: 22, y: 600), to: CGPoint(x: screen.midX, y: 12))
check("and home again", until(5, isAtHome), "\(home) -> \(window())")
shot("home-again")
// This screen has no notch: the top center is a tab at the very top, never a pill below the
// menu bar, wherever near it the widget is let go.
check("it hangs from the top of the screen", window().minY == screen.minY && abs(window().midX - screen.midX) < 1, "\(window())")
drag(from: strip, to: CGPoint(x: screen.midX + 12, y: 190))
check("let go below the top center, it is at the top", until(5, isAtHome), "\(home) -> \(window())")
drag(from: strip, to: CGPoint(x: screen.midX + 330, y: 14))
check("further along the top it is below the menu bar", until(5) { abs(window().midX - screen.midX - 330) < 3 }, "\(window())")
shot("top-edge")
drag(from: CGPoint(x: screen.midX + 330, y: menuBar + 20), to: CGPoint(x: screen.midX - 60, y: 100))
check("and from there home again", until(5, isAtHome), "\(home) -> \(window())")
key(kVK_RightArrow)
type("z")
check("the keyboard stayed with the app behind", behindText(), is: "pastedz")

// A toast hangs from the tab, whose numbers stay.
key(kVK_ANSI_L, [.maskControl, .maskAlternate, .maskCommand])
press("Run a command")
until(3) { text != nil }
type("sleep 5; false")
key(kVK_Return)
key(kVK_Escape)
key(kVK_Escape)
check("closed, only the tab shows", until(4) { !shows(CGPoint(x: screen.midX, y: menuBar + 24)) })
shot("tab")
check("a toast hangs below it", until(10) { shows(CGPoint(x: screen.midX, y: menuBar + 24)) })
shot("toast")
click(strip)
check("a click on the tab opens the panel", until(5) { shows(CGPoint(x: screen.midX - 165, y: 300)) })
point(nowhere)
check("and the toast doesn't come back", until(8) { !shows(CGPoint(x: screen.midX - 165, y: 300)) } && !until(3) { shows(CGPoint(x: screen.midX, y: menuBar + 24)) })

}

// MARK: - After a force quit

if beside == nil {
    key(kVK_ANSI_L, [.maskControl, .maskAlternate, .maskCommand])
    press("Run a command")
    until(3) { text != nil }
    type("sleep 300")
    key(kVK_Return)
    let sleeper = { run("/usr/bin/pgrep", "-x", "-f", "sleep 300").trimmingCharacters(in: .whitespacesAndNewlines) }
    check("a command runs", until(10) { !sleeper().isEmpty })
    kill(pid, SIGKILL)
    check("the app is gone, the command not", until(8) { !isRunning() } && !sleeper().isEmpty)
    try launch()
    check("the next start finds it, at the top of the panel", until(30) { find("still running from before the app quit") != nil }, all(app).flatMap(words).joined(separator: " / "))
    pause(1)
    // The toast says so; a click on it opens the panel, where the rows are.
    click(CGPoint(x: screen.midX, y: NSScreen.screens[0].frame.maxY - NSScreen.screens[0].visibleFrame.maxY + 30))
    pause(1.5)
    shot("left-over")
    press("Stop it and everything it started")
    check("Stop ends it", until(10) { sleeper().isEmpty && find("still running from before the app quit") == nil })
}

// MARK: - A bookmark runs in the app

/// A row's actions by name, as VoiceOver's Actions menu lists them.
func actions(of row: String) -> [String] {
    var names: CFArray?
    guard let element = find(row), AXUIElementCopyActionNames(element, &names) == .success else { return [] }
    return names as? [String] ?? []
}

/// Picks one of a row's actions by name: the row's buttons show only under the pointer.
func perform(_ action: String, on row: String) -> Bool {
    guard let element = find(row), let name = actions(of: row).first(where: { $0.contains(action) }) else { return false }
    return AXUIElementPerformAction(element, name as CFString) == .success
}

// Last, so that nothing it leaves behind can change the checks above.
if beside == nil {
    let terminal = { NSWorkspace.shared.runningApplications.contains { $0.bundleIdentifier == "com.apple.Terminal" } }
    let terminalBefore = terminal()
    let napper = { run("/usr/bin/pgrep", "-f", "sleep 200").trimmingCharacters(in: .whitespacesAndNewlines) }
    let bookmark = "Bookmark, echo bookmarked"
    // Closed since the restart: the button opens the box with the keyboard in its field.
    press("Run a command")
    check("the run box has the keyboard again", until(5) { text == "" }, text ?? "nothing")
    type("echo bookmarked; sleep 200")
    key(kVK_Return)
    check("a command to bookmark runs", until(10) { !napper().isEmpty })
    press("Save to Bookmarks, with its folder")
    press("Stop it and everything it started")
    check("and stops", until(10) { napper().isEmpty })
    check("it is in Bookmarks", until(5) { find(bookmark) != nil }, all(app).flatMap(words).joined(separator: " / "))
    check("the bookmark's Run is there", until(5) { perform("Run it here", on: bookmark) })
    check("Run starts it in the app", until(10) { !napper().isEmpty })
    // VoiceOver reads "running" from the value's description; the actions change too.
    let spoken = { find(bookmark).flatMap { value($0, "AXValueDescription") as? String } ?? "nothing" }
    check("the bookmark says it runs", until(5) { actions(of: bookmark).contains { $0.contains("Show its output") } }, actions(of: bookmark).joined(separator: " / "))
    print("      VoiceOver reads \(spoken().debugDescription)")
    check("no terminal window opened", terminalBefore || !terminal())
    pause(1)
    shot("bookmark-runs")
    check("while it runs, Run isn't offered again", find(bookmark) != nil && !perform("Run it here", on: bookmark))
    check("its Stop is there", until(5) { perform("Stop it", on: bookmark) })
    check("Stop in Bookmarks ends it", until(10) { napper().isEmpty })
    check("and the bookmark can run again", until(5) { perform("Run it here", on: bookmark) } && until(10) { !napper().isEmpty })
    check("and stop again", until(5) { perform("Stop it", on: bookmark) } && until(10) { napper().isEmpty })
    // Whatever went wrong above, the test's command doesn't outlive it.
    if !napper().isEmpty { _ = run("/usr/bin/pkill", "-f", "sleep 200") }
}

if beside != nil { putBack() }
kill(pid, SIGTERM)
check("it quits", until(8) { !isRunning() })

behind?.terminate()
print("\(failed) failed")
exit(failed == 0 ? 0 : 1)
