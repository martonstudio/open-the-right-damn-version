// Opens .aep / .prproj files in the After Effects / Premiere Pro version that saved them.
import AppKit
import UniformTypeIdentifiers

enum Kind {
    case ae, pr, id
    var folderPrefix: String {
        switch self { case .ae: return "Adobe After Effects "; case .pr: return "Adobe Premiere Pro "; case .id: return "Adobe InDesign " }
    }
    var name: String {
        switch self { case .ae: return "After Effects"; case .pr: return "Premiere Pro"; case .id: return "InDesign" }
    }
    /// Major version -> release year.
    func year(major: Int) -> Int? {
        switch self {
        case .id: return major >= 12 ? 2005 + major : nil          // 17 = 2022 … 21 = 2026
        case .ae: return major >= 22 ? 2000 + major : [18: 2021, 17: 2020, 16: 2019][major]
        case .pr: return major >= 22 ? 2000 + major : [15: 2021, 14: 2020, 13: 2019][major]
        }
    }
}

func kind(ofExtension ext: String) -> Kind? {
    switch ext.lowercased() {
    case "aep", "aet": return .ae
    case "prproj": return .pr
    case "indd": return .id
    default: return nil
    }
}
func kind(of url: URL) -> Kind? { kind(ofExtension: url.pathExtension) }

/// Installed release versions, year -> app. Betas have no year in the folder name, so they are skipped.
func installed(_ kind: Kind) -> [Int: URL] {
    var out: [Int: URL] = [:]
    let apps = URL(fileURLWithPath: "/Applications")
    for dir in (try? FileManager.default.contentsOfDirectory(atPath: apps.path)) ?? [] {
        guard dir.hasPrefix(kind.folderPrefix), let y = Int(dir.dropFirst(kind.folderPrefix.count)) else { continue }
        let app = apps.appendingPathComponent(dir).appendingPathComponent(dir + ".app")
        if FileManager.default.fileExists(atPath: app.path) { out[y] = app }
    }
    return out
}

/// AE major version from the RIFX "head" chunk (checked against py_aep on 12, 22, 24, 25, 26, 27).
func aeMajor(_ url: URL) -> Int? {
    guard let fh = try? FileHandle(forReadingFrom: url) else { return nil }
    defer { try? fh.close() }
    guard let d = try? fh.read(upToCount: 4096), d.count > 32, d.prefix(4) == Data("RIFX".utf8),
          let r = d.range(of: Data("head".utf8)), r.lowerBound + 14 <= d.count else { return nil }
    let b4 = Int(d[r.lowerBound + 12]), b5 = Int(d[r.lowerBound + 13])
    return ((b4 >> 2) & 3) * 8 + ((b5 >> 3) & 0xF)
}

/// Premiere major version: the "last saved by" build string in the gzipped XML,
/// falling back to the project-format number.
func prMajor(_ url: URL) -> Int? {
    let formatToMajor = [42: 24, 43: 25, 45: 26, 46: 27]
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/gunzip")
    p.arguments = ["-c", url.path]
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = FileHandle.nullDevice
    guard (try? p.run()) != nil else { return nil }
    defer { if p.isRunning { p.terminate() } }
    var text = ""
    var format: Int?
    let limit = 8_000_000
    func firstInt(after marker: String, in s: String) -> Int? {
        guard let r = s.range(of: marker) else { return nil }
        let digits = s[r.upperBound...].prefix { $0.isNumber }
        return Int(digits)
    }
    while text.utf8.count < limit {
        let chunk = pipe.fileHandleForReading.availableData
        if chunk.isEmpty { break }
        text += String(decoding: chunk, as: UTF8.self)
        if let m = firstInt(after: "MZ.BuildVersion.Modified>", in: text),
           text.range(of: "MZ.BuildVersion.Modified>")!.upperBound < text.endIndex { return m }
        if format == nil, let r = text.range(of: "<Project ObjectID=\"1\""),
           let end = text[r.upperBound...].firstIndex(of: ">") {
            format = firstInt(after: "Version=\"", in: String(text[r.upperBound..<end]))
        }
    }
    return format.flatMap { formatToMajor[$0] }
}

/// InDesign major version from the newer of the file's two header pages.
func idMajor(_ url: URL) -> Int? {
    guard let fh = try? FileHandle(forReadingFrom: url) else { return nil }
    defer { try? fh.close() }
    guard let raw = try? fh.read(upToCount: 8192), raw.count >= 4096 + 272 else { return nil }
    let d = [UInt8](raw)
    let guid: [UInt8] = [0x06, 0x06, 0xED, 0xF5, 0xD8, 0x1D, 0x46, 0xE5, 0xBD, 0x31, 0xEF, 0xE7, 0xFE, 0x74, 0xB7, 0x1D]
    func page(_ o: Int) -> (seq: UInt64, major: Int)? {
        guard Array(d[o..<o + 16]) == guid else { return nil }
        let littleEndian = d[o + 24] == 1
        var seq: UInt64 = 0
        for i in 0..<8 { seq |= UInt64(d[o + 264 + i]) << UInt64(8 * i) }
        var major = 0
        for i in 0..<4 { major |= Int(d[o + 29 + i]) << (8 * (littleEndian ? i : 3 - i)) }
        return (seq, major)
    }
    return [page(0), page(4096)].compactMap { $0 }.max { $0.seq < $1.seq }?.major
}

struct Decision {
    let kind: Kind
    let savedWith: String      // e.g. "After Effects 2025", or "an unknown version of After Effects"
    let app: URL?              // nil = not installed / unknown -> ask
    let choices: [(Int, URL)]  // installed versions, newest first
}

func decide(_ url: URL) -> Decision? {
    guard let k = kind(of: url) else { return nil }
    let inst = installed(k)
    let choices = inst.sorted { $0.key > $1.key }.map { ($0.key, $0.value) }
    let found: Int?
    switch k { case .ae: found = aeMajor(url); case .pr: found = prMajor(url); case .id: found = idMajor(url) }
    guard let major = found else {
        return Decision(kind: k, savedWith: "an unknown version of \(k.name)", app: nil, choices: choices)
    }
    if let y = k.year(major: major) {
        return Decision(kind: k, savedWith: "\(k.name) \(y)", app: inst[y], choices: choices)
    }
    return Decision(kind: k, savedWith: "\(k.name) version \(major)", app: nil, choices: choices)
}

/// The one place the version text is made; every screen and log line calls this.
func displayVersion() -> String {
    let i = Bundle.main.infoDictionary
    let v = i?["CFBundleShortVersionString"] as? String ?? "?"
    let b = i?["CFBundleVersion"] as? String ?? "?"
    return "v\(v) (\(b))"
}

/// Where the "Buy me a coffee" button goes. nil hides the button.
let supportURL: URL? = URL(string: "https://buymeacoffee.com/martonstudio")
let websiteURL: URL? = URL(string: "https://www.marton.co")

let projectExtensions = ["aep", "aet", "prproj", "indd"]

/// Points the project file types at Open The Right Damn Version!, or back at the newest installed Adobe app.
func setHandlers(toSelf: Bool, completion: @escaping ([String]) -> Void) {
    var errors: [String] = []
    let group = DispatchGroup()
    for ext in projectExtensions {
        guard let type = UTType(filenameExtension: ext), let k = kind(ofExtension: ext) else { continue }
        let versions = installed(k)
        if versions.isEmpty { continue }   // don't take over a file type whose app isn't on this Mac
        let target = toSelf ? Bundle.main.bundleURL : versions.max { $0.key < $1.key }?.value
        guard let app = target else { continue }
        group.enter()
        NSWorkspace.shared.setDefaultApplication(at: app, toOpen: type) { err in
            DispatchQueue.main.async {
                if let err = err { errors.append(".\(ext): \(err.localizedDescription)") }
                group.leave()
            }
        }
    }
    group.notify(queue: .main) { completion(errors) }
}

let args = CommandLine.arguments
// --check <files…>: print the decision for each file and exit, without opening anything.
if let i = args.firstIndex(of: "--check") {
    for path in args[(i + 1)...] {
        let u = URL(fileURLWithPath: path)
        guard let d = decide(u) else { print("SKIP\t\(u.lastPathComponent)"); continue }
        print("\(d.app?.lastPathComponent ?? "ASK")\t\(d.savedWith)\t\(u.lastPathComponent)")
    }
    exit(0)
}
if args.contains("--version") { print(displayVersion()); exit(0) }
if args.contains("--install") || args.contains("--uninstall") {
    setHandlers(toSelf: args.contains("--install")) { errors in
        print(errors.isEmpty ? "ok" : errors.joined(separator: "\n"))
        exit(errors.isEmpty ? 0 : 1)
    }
    dispatchMain()
}

final class Delegate: NSObject, NSApplicationDelegate {
    var pending = 0
    var gotFiles = false
    var setupShown = false
    var window: NSWindow?
    var status: NSTextField!
    var buttons: [NSButton] = []

    func applicationDidFinishLaunching(_ n: Notification) {
        // Opened directly, with no project file: show the install / uninstall window.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { if !self.gotFiles { self.showSetup() } }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { setupShown }

    func application(_ application: NSApplication, open urls: [URL]) {
        gotFiles = true
        pending += urls.count
        for u in urls { handle(u) }
    }

    func done() {
        pending -= 1
        if pending <= 0 && !setupShown { NSApp.terminate(nil) }
    }

    func handle(_ url: URL) {
        guard let d = decide(url) else { done(); return }
        var app = d.app
        if app == nil {
            NSApp.activate(ignoringOtherApps: true)
            let a = NSAlert()
            a.messageText = "“\(url.lastPathComponent)” was saved with \(d.savedWith), which isn't installed."
            a.informativeText = d.choices.isEmpty ? "No version of \(d.kind.name) is installed." : "Open it with:"
            for (y, _) in d.choices { a.addButton(withTitle: "\(d.kind.name) \(y)") }
            a.addButton(withTitle: "Cancel")
            let idx = a.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
            if idx >= 0 && idx < d.choices.count { app = d.choices[idx].1 }
        }
        NSLog("OTRDV %@: %@ saved with %@ -> %@", displayVersion(), url.lastPathComponent, d.savedWith, app?.lastPathComponent ?? "cancelled")
        guard let target = app else { done(); return }
        NSWorkspace.shared.open([url], withApplicationAt: target, configuration: NSWorkspace.OpenConfiguration()) { _, err in
            NSLog("OTRDV hand-off %@", err.map { "FAILED: \($0)" } ?? "ok")
            DispatchQueue.main.async {
                if let err = err { NSAlert(error: err).runModal() }
                self.done()
            }
        }
    }

    func showSetup() {
        setupShown = true
        NSApp.setActivationPolicy(.regular)
        let menu = NSMenu(), item = NSMenuItem(), sub = NSMenu()
        sub.addItem(withTitle: "Quit Open The Right Damn Version!", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.submenu = sub; menu.addItem(item); NSApp.mainMenu = menu

        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 240),
                         styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.title = "Open The Right Damn Version!"
        w.isReleasedWhenClosed = false
        let title = NSTextField(labelWithString: "Open The Right Damn Version!")
        title.font = .systemFont(ofSize: 26, weight: .heavy)
        let intro = NSTextField(wrappingLabelWithString:
            "Opens the right damn AE, Premiere or Indesign version, whichever you saved your damn project in. " +
            "You are welcome.")
        intro.font = .systemFont(ofSize: 15)
        status = NSTextField(wrappingLabelWithString: " ")
        let on = NSButton(title: "USE IT", target: self, action: #selector(install))
        let off = NSButton(title: "RESTORE", target: self, action: #selector(uninstall))
        on.keyEquivalent = "\r"
        buttons = [on, off]
        for b in buttons { b.controlSize = .large; b.font = .systemFont(ofSize: 14, weight: .semibold) }
        let row = NSStackView(views: [on, off])
        let coffee = NSButton(title: "☕  Buy me a coffee", target: self, action: #selector(openSupport))
        let site = NSButton(title: "www.marton.co", target: self, action: #selector(openWebsite))
        for b in [coffee, site] {
            b.bezelStyle = .rounded
            b.controlSize = .large
            b.font = .systemFont(ofSize: 17, weight: .bold)
        }
        let links = NSStackView(views: [coffee, site])
        links.spacing = 12
        let legal = NSTextField(labelWithString: "Copyright The UTRDVS Corporation.   " + displayVersion())
        legal.textColor = .secondaryLabelColor
        legal.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        let stack = NSStackView(views: [title, intro, row, status, links, legal])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 16
        stack.edgeInsets = NSEdgeInsets(top: 26, left: 26, bottom: 20, right: 26)
        for label in [intro, status!] { label.preferredMaxLayoutWidth = 468 }
        stack.widthAnchor.constraint(equalToConstant: 520).isActive = true
        w.contentView = stack
        w.center()
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        window = w

        // A downloaded app that was never moved runs from a temporary read-only copy.
        if Bundle.main.bundlePath.contains("/AppTranslocation/") {
            status.stringValue = "Move the app to your Applications folder first, then open it again."
            buttons.forEach { $0.isEnabled = false }
        }
    }

    @objc func openWebsite() { if let u = websiteURL { NSWorkspace.shared.open(u) } }
    @objc func openSupport() { if let u = supportURL { NSWorkspace.shared.open(u) } }

    @objc func install() {
        setHandlers(toSelf: true) { errors in
            self.status.stringValue = errors.isEmpty
                ? "Done. Double-click a project and it opens in the version that saved it."
                : "Couldn't set: " + errors.joined(separator: ", ")
        }
    }

    @objc func uninstall() {
        setHandlers(toSelf: false) { errors in
            self.status.stringValue = errors.isEmpty
                ? "Done. Adobe's apps open project files again. You can move the app to the Trash."
                : "Couldn't restore: " + errors.joined(separator: ", ")
        }
    }
}

let app = NSApplication.shared
let delegate = Delegate()
app.delegate = delegate
app.run()
