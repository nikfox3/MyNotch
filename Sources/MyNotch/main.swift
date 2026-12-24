import SwiftUI
import AppKit
import IOKit.ps
import EventKit
import AVFoundation
import CoreServices
import Security

// MARK: - Model
/// Home Assistant token storage: macOS Keychain, this device only (never synced, never in a file).
enum Vault {
    private static var q: [String: Any] { [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "MyNotch", kSecAttrAccount as String: "homeassistant"] }
    static func get() -> String? {
        var out: AnyObject?
        guard SecItemCopyMatching(q.merging([kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]) { $1 } as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
    static func set(_ t: String) -> Bool {
        let data = Data(t.utf8)
        if SecItemUpdate(q as CFDictionary, [kSecValueData as String: data] as CFDictionary) == errSecSuccess { return true }
        return SecItemAdd(q.merging([kSecValueData as String: data, kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]) { $1 } as CFDictionary, nil) == errSecSuccess
    }
}
final class Model: ObservableObject {
    nonisolated(unsafe) static var demo = false   // screenshot mode: no timers, no reads of the user's data
    @Published var open = false
    @Published var tab = 0
    enum ClipKind: String, CaseIterable { case text = "Text", link = "Links", image = "Images", file = "Files" }
    struct Clip: Identifiable { let id = UUID(); let kind: ClipKind; let text: String; var image: NSImage?; var file: URL?; let app: String; let date: Date
        var preview: String { kind == .file ? (file?.lastPathComponent ?? text) : kind == .image ? "Image" : text } }
    @Published var clips: [Clip] = []
    @Published var clipFilter: ClipKind?
    @Published var search = ""
    @Published var shelf: [URL] = []
    @Published var title = ""
    @Published var artist = ""
    @Published var playing = false
    @Published var musicApp = ""
    @Published var artwork: NSImage?
    var artURL = "", browser = ""
    @Published var battery = ""
    @Published var timerLeft = 0
    @Published var cpu = 0.0
    @Published var memUsed = 0.0
    @Published var memTotal = 0.0
    @Published var diskFree = 0.0
    @Published var diskTotal = 0.0
    @Published var volume = 50.0
    @Published var volumeOK = true
    @Published var tabVolErr = false
    struct Src: Identifiable { let id: String; let wid: Int; let idx: Int; let app: String; var title: String; var artist: String; var paused: Bool; var volume: Double; var muted: Bool; var site: String; var art: String; var cur: Double; var dur: Double; var stamp: Date }
    @Published var sources: [Src] = []
    var srcTouched = Date.distantPast
    @Published var sub = 0
    @Published var elapsed = 0.0
    @Published var duration = 0.0
    var npStamp = Date()
    struct Session: Identifiable { let id: String; let name: String; let age: TimeInterval; var hooked: Bool? = nil; var working: Bool { hooked == nil ? age < 30 : (hooked! && age < 120) } }
    @Published var sessions: [Session] = [] {
        didSet {
            let w = sessions.contains(where: \.working)
            if prevWorking && !w {
                agentDone = true   // quiet: only "needs you" makes a sound
                DispatchQueue.main.asyncAfter(deadline: .now() + 15) { self.agentDone = false }
            }
            prevWorking = w; oldNames = sessions.filter(\.working).map(\.name)
        }
    }
    var prevWorking = false, oldNames: [String] = []
    // hook events written by ~/Library/Application Support/MyNotch/hook.sh (wired in ~/.claude/settings.json)
    var hookState: [String: String] = [:]     // session id -> working | idle | attention
    var hookNames: [String: String] = [:], hookStart: [String: Date] = [:], hookTools: [String: Int] = [:]
    private var hookOffset: UInt64 = 0
    var needsYou: Bool { hookState.values.contains("attention") }
    private var hookURL: URL { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/MyNotch/events.log") }
    // permission requests handed over by perm.sh: perm/<id>.req (tool, folder, detail); answer = perm/<id>.resp
    struct Perm { let id: String; let tool: String; let folder: String; let detail: String }
    @Published var perm: Perm? = nil
    private var permDir: URL { hookURL.deletingLastPathComponent().appendingPathComponent("perm") }
    func readPerms() {
        if Model.demo { return }
        let fm = FileManager.default
        var found: Perm?
        for f in ((try? fm.contentsOfDirectory(atPath: permDir.path)) ?? []).sorted() where f.hasSuffix(".req") {
            let u = permDir.appendingPathComponent(f)
            let age = -((try? fm.attributesOfItem(atPath: u.path)[.modificationDate] as? Date)?.timeIntervalSinceNow ?? 0)
            if age > 35 { try? fm.removeItem(at: u); continue }
            let l = ((try? String(contentsOf: u, encoding: .utf8)) ?? "").components(separatedBy: "\n")
            if l.count >= 3 { found = Perm(id: String(f.dropLast(4)), tool: l[0], folder: l[1], detail: l[2]); break }
        }
        if found?.id != perm?.id { perm = found }
    }
    func answerPerm(_ allow: Bool) {
        guard let p = perm else { return }
        try? (allow ? "allow" : "deny").write(to: permDir.appendingPathComponent(p.id + ".resp"), atomically: true, encoding: .utf8)
        perm = nil; alerts.removeAll { $0.kind == "attention" }
    }
    func startHooks() {
        try? FileManager.default.removeItem(at: permDir)
        try? FileManager.default.createDirectory(at: permDir, withIntermediateDirectories: true)
        let sz = (try? FileManager.default.attributesOfItem(atPath: hookURL.path)[.size] as? UInt64) ?? 0
        if sz > 1_000_000 { try? Data().write(to: hookURL); hookOffset = 0 } else { hookOffset = sz }
    }
    func readHooks() {
        if Model.demo { return }
        readPerms()
        guard let h = try? FileHandle(forReadingFrom: hookURL) else { return }
        defer { try? h.close() }
        let size = (try? h.seekToEnd()) ?? 0
        if size < hookOffset { hookOffset = 0 }
        guard size > hookOffset else { return }
        try? h.seek(toOffset: hookOffset)
        let txt = String(data: (try? h.readToEnd()) ?? Data(), encoding: .utf8) ?? ""
        hookOffset = size
        var changed = false
        for line in txt.split(separator: "\n") {
            let f = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard f.count >= 3, !f[2].isEmpty else { continue }
            let ev = f[0], sid = f[2], name = f.count > 3 ? URL(fileURLWithPath: f[3]).lastPathComponent : ""
            if !name.isEmpty { hookNames[sid] = name }
            switch ev {
            case "UserPromptSubmit": hookState[sid] = "working"; hookStart[sid] = Date(); hookTools[sid] = 0; alerts.removeAll { $0.sid == sid }
            case "PostToolUse": hookState[sid] = "working"; hookTools[sid, default: 0] += 1; alerts.removeAll { $0.sid == sid && $0.kind == "attention" }
            case "Stop":
                hookState[sid] = "idle"
                let mins = Int((-(hookStart[sid] ?? Date()).timeIntervalSinceNow / 60).rounded()), n = hookTools[sid] ?? 0
                agentDone = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 15) { self.agentDone = false }
                let sub = "\(mins < 1 ? "<1" : String(mins)) min · \(n) command\(n == 1 ? "" : "s")"
                notify("checkmark", "\(hookNames[sid] ?? "Agent") · Finished", sub, "")
            case "SessionEnd": hookState[sid] = nil
            case "Notification", "PermissionRequest":
                // Notification after Stop is only the "waiting for input" idle nudge, not a question
                if ev == "Notification", hookState[sid] == "idle" { break }
                if hookState[sid] != "attention" { notify("hand.raised", "Agent needs you", hookNames[sid] ?? "", "soft-timer"); addAlert("hand.raised", "\(hookNames[sid] ?? "Agent") needs you", "Waiting for your OK", kind: "attention", sid: sid) }
                hookState[sid] = "attention"
            default: continue
            }
            changed = true
        }
        if changed && open && tab == 7 && (codeSub == 0 || codeSub == 3) { loadCodeSessions() }
        if changed { sessions = sessions.map { var x = $0; let sid = URL(fileURLWithPath: x.id).deletingPathExtension().lastPathComponent; x.hooked = hookState[sid].map { $0 == "working" }; return x }; objectWillChange.send() }
    }
    @Published var agentDone = false
    struct Alert: Identifiable { let id = UUID(); let icon: String, title: String, sub: String, kind: String, sid: String }
    @Published var alerts: [Alert] = []     // important alerts stay on Home until dismissed
    func addAlert(_ icon: String, _ title: String, _ sub: String, kind: String, sid: String = "") {
        alerts.removeAll { $0.kind == kind && $0.sid == sid && kind != "timer" && kind != "reminder" }
        alerts.insert(Alert(icon: icon, title: title, sub: sub, kind: kind, sid: sid), at: 0)
        if alerts.count > 6 { alerts.removeLast() }
    }
    func jumpClaude() { NSWorkspace.shared.open(URL(fileURLWithPath: "/Applications/Claude.app")); toast = nil; open = false }
    @Published var toast: (String, String, String)? = nil
    private var sounds: [String: NSSound] = [:]
    func play(_ name: String) {
        guard soundOn, !name.isEmpty, let u = Bundle.main.url(forResource: name, withExtension: "wav"), let snd = sounds[name] ?? NSSound(contentsOf: u, byReference: true) else { return }
        sounds[name] = snd; snd.stop(); snd.volume = Float(soundVol); snd.play()
    }
    func notify(_ icon: String, _ title: String, _ sub: String, _ sound: String) {
        toast = (icon, title, sub); play(sound)
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { if self.toast?.1 == title { self.toast = nil } }
    }
    struct HAItem: Identifiable { let id: String; let name: String; let on: Bool }
    @Published var haLights: [HAItem] = []
    @Published var haScripts: [HAItem] = []
    @Published var haError = ""
    @Published var haURLInput = ""
    @Published var haTokenInput = ""
    @Published var haMsg = ""
    static var haFile: URL { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/MyNotch/ha.json") }
    var haStored: Bool { Model.demo || Vault.get() != nil }   // demo (screenshot) mode never touches the Keychain
    func haLoadURL() { if Model.demo { return }; if haURLInput.isEmpty, let d = try? Data(contentsOf: Self.haFile), let j = try? JSONSerialization.jsonObject(with: d) as? [String: String] { haURLInput = j["url"] ?? "" } }
    func haSave() {
        var u = haURLInput.trimmingCharacters(in: .whitespacesAndNewlines); while u.hasSuffix("/") { u.removeLast() }
        let t = haTokenInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard u.hasPrefix("http://") || u.hasPrefix("https://") else { haMsg = "URL must start with http:// or https://"; return }
        guard !t.isEmpty || haStored else { haMsg = "Paste an access token"; return }
        if !t.isEmpty, !Vault.set(t) { haMsg = "Could not save to Keychain"; return }
        try? FileManager.default.createDirectory(at: Self.haFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let d = try? JSONSerialization.data(withJSONObject: ["url": u]) { try? d.write(to: Self.haFile, options: .atomic); try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: Self.haFile.path) }
        haTokenInput = ""; haMsg = "Saved"; haError = ""; refreshHA()
    }
    private var haCfg: (url: String, token: String)? {
        // one-time migration: an old ha.json held the token in plain text; move it into the Keychain
        if let d = try? Data(contentsOf: Self.haFile), var j = try? JSONSerialization.jsonObject(with: d) as? [String: String], let old = j["token"] {
            if Vault.set(old) { j["token"] = nil; try? JSONSerialization.data(withJSONObject: j).write(to: Self.haFile, options: .atomic) }
        }
        guard let d = try? Data(contentsOf: Self.haFile), let j = try? JSONSerialization.jsonObject(with: d) as? [String: String],
              let u = j["url"], let t = Vault.get() else { return nil }
        return (u, t)
    }
    func haRequest(_ path: String, body: [String: String]? = nil, done: ((Data?) -> Void)? = nil) {
        guard let c = haCfg, let url = URL(string: c.url + path) else { haError = "Set up Home Assistant in Settings"; return }
        var r = URLRequest(url: url); r.timeoutInterval = 6
        r.setValue("Bearer " + c.token, forHTTPHeaderField: "Authorization")
        if let body { r.httpMethod = "POST"; r.setValue("application/json", forHTTPHeaderField: "Content-Type"); r.httpBody = try? JSONSerialization.data(withJSONObject: body) }
        URLSession.shared.dataTask(with: r) { d, _, e in DispatchQueue.main.async { self.haError = e == nil ? "" : "Can't reach Home Assistant: \((e! as NSError).localizedDescription)"; done?(d) } }.resume()
    }
    func refreshHA() {
        if Model.demo { return }
        haRequest("/api/states") { d in
            guard let d, let a = try? JSONSerialization.jsonObject(with: d) as? [[String: Any]] else { return }
            func items(_ dom: String) -> [HAItem] { a.compactMap { e in
                guard let id = e["entity_id"] as? String, id.hasPrefix(dom + "."), let st = e["state"] as? String, st != "unavailable" else { return nil }
                let n = (e["attributes"] as? [String: Any])?["friendly_name"] as? String ?? id
                return HAItem(id: id, name: n, on: st == "on") }.sorted { $0.name < $1.name } }
            self.haLights = items("light"); self.haScripts = items("script")
        }
    }
    func refreshSessions() {
        if Model.demo { return }
        DispatchQueue.global().async {
            let fm = FileManager.default
            let root = fm.homeDirectoryForCurrentUser.appendingPathComponent(".claude/projects")
            var out: [Session] = []
            for dir in (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] {
                for f in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] where f.pathExtension == "jsonl" {
                    guard let m = try? f.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, -m.timeIntervalSinceNow < 86400 else { continue }
                    var name = dir.lastPathComponent
                    if let h = try? FileHandle(forReadingFrom: f), let d = try? h.read(upToCount: 16384), let t = String(data: d, encoding: .utf8),
                       let r = t.range(of: "\"cwd\":\""), let e = t[r.upperBound...].firstIndex(of: "\"") { name = URL(fileURLWithPath: String(t[r.upperBound..<e])).lastPathComponent }
                    let sid = f.deletingPathExtension().lastPathComponent
                    out.append(Session(id: f.path, name: name, age: -m.timeIntervalSinceNow, hooked: DispatchQueue.main.sync { self.hookState[sid].map { $0 == "working" } }))
                }
            }
            let sorted = out.sorted { $0.age < $1.age }
            DispatchQueue.main.async { self.sessions = Array(sorted.prefix(12)) }
        }
    }
    func haToggle(_ i: HAItem) { haRequest("/api/services/light/toggle", body: ["entity_id": i.id]) { _ in self.refreshHA() } }
    func haRun(_ i: HAItem) { haRequest("/api/services/script/turn_on", body: ["entity_id": i.id]) }
    @Published var temp = ""
    @Published var feels = ""
    @Published var hourly: [(String, String, String)] = []
    @Published var reminders: [String] = []
    // settings (UserDefaults)
    @Published var showSettings = false
    @Published var styleMode = UserDefaults.standard.integer(forKey: "styleMode") { didSet { UserDefaults.standard.set(styleMode, forKey: "styleMode"); Theme.nothing = styleMode == 1 } }
    @Published var accentIdx = UserDefaults.standard.integer(forKey: "accentIdx") { didSet { UserDefaults.standard.set(accentIdx, forKey: "accentIdx"); Theme.idx = accentIdx } }
    @Published var glowOn = UserDefaults.standard.object(forKey: "glowOn") as? Bool ?? true { didSet { UserDefaults.standard.set(glowOn, forKey: "glowOn"); Theme.glow = glowOn } }
    @Published var soundOn = UserDefaults.standard.object(forKey: "soundOn") as? Bool ?? true { didSet { UserDefaults.standard.set(soundOn, forKey: "soundOn") } }
    @Published var soundVol = UserDefaults.standard.object(forKey: "soundVol") as? Double ?? 0.5 { didSet { UserDefaults.standard.set(soundVol, forKey: "soundVol") } }
    @Published var cityName = UserDefaults.standard.string(forKey: "cityName") ?? ""
    @Published var cityInput = ""
    @Published var cityMsg = ""
    var lat: Double { UserDefaults.standard.object(forKey: "lat") as? Double ?? 0 }
    var lon: Double { UserDefaults.standard.object(forKey: "lon") as? Double ?? 0 }
    func setCity(_ q: String) {
        let t = q.trimmingCharacters(in: .whitespaces); guard !t.isEmpty,
            let enc = t.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
            let u = URL(string: "https://geocoding-api.open-meteo.com/v1/search?count=1&name=\(enc)") else { return }
        cityMsg = "Looking up…"
        URLSession.shared.dataTask(with: u) { d, _, _ in
            let r = (d.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["results"] as? [[String: Any]])?.first
            DispatchQueue.main.async {
                guard let r, let la = r["latitude"] as? Double, let lo = r["longitude"] as? Double else { self.cityMsg = "City not found"; return }
                let name = [r["name"] as? String, r["admin1"] as? String].compactMap { $0 }.joined(separator: ", ")
                let ud = UserDefaults.standard; ud.set(la, forKey: "lat"); ud.set(lo, forKey: "lon"); ud.set(name, forKey: "cityName")
                self.cityName = name; self.cityInput = ""; self.cityMsg = "Saved"; self.fetchWeather()
            }
        }.resume()
    }
    @Published var awake = false
    @Published var picked = ""
    private var awakeProc: Process?
    private let store = EKEventStore()
    private var lastCount = NSPasteboard.general.changeCount
    private var ticker: Timer?
    private var prevCPU: host_cpu_load_info?

    init() {
        Theme.nothing = styleMode == 1; Theme.idx = min(max(accentIdx, 0), Theme.palette.count - 1); Theme.glow = glowOn
        if Model.demo { return }
        Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in self?.pollClipboard() }
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.pollSlow() }
        pollSlow()
        refreshStorageSplit()
        refreshToday()
        Timer.scheduledTimer(withTimeInterval: 900, repeats: true) { [weak self] _ in self?.refreshToday() }
        Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in self?.checkDueReminders() }
    }
    func refreshToday() { fetchWeather(); fetchReminders() }
    func fetchWeather() {
        if Model.demo { return }
        guard !cityName.isEmpty else { return }   // no city chosen yet
        let u = URL(string: "https://api.open-meteo.com/v1/forecast?latitude=\(lat)&longitude=\(lon)&current=temperature_2m,apparent_temperature,weather_code&hourly=temperature_2m,weather_code&temperature_unit=fahrenheit&forecast_hours=6&timezone=auto")!
        URLSession.shared.dataTask(with: u) { d, _, _ in
            guard let d, let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                  let c = j["current"] as? [String: Any], let h = j["hourly"] as? [String: Any],
                  let times = h["time"] as? [String], let temps = h["temperature_2m"] as? [Double], let codes = h["weather_code"] as? [Int] else { return }
            let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd'T'HH:mm"; let o = DateFormatter(); o.dateFormat = "h a"
            let rows = zip(times, zip(temps, codes)).prefix(6).enumerated().map { (i, e) -> (String, String, String) in
                (i == 0 ? "Now" : o.string(from: f.date(from: e.0) ?? Date()), Self.icon(e.1.1), "\(Int(e.1.0.rounded()))°") }
            DispatchQueue.main.async {
                self.temp = "\(Int((c["temperature_2m"] as? Double ?? 0).rounded()))° \(Self.desc(c["weather_code"] as? Int ?? 0))"
                self.feels = "feels like \(Int((c["apparent_temperature"] as? Double ?? 0).rounded()))°"; self.hourly = rows }
        }.resume()
    }
    static func icon(_ c: Int) -> String { switch c { case 0: return "sun.max"; case 1, 2: return "cloud.sun"; case 3: return "cloud"; case 45, 48: return "cloud.fog"; case 51...67, 80...82: return "cloud.rain"; case 71...77, 85, 86: return "cloud.snow"; case 95...99: return "cloud.bolt"; default: return "cloud" } }
    static func desc(_ c: Int) -> String { switch c { case 0: return "Clear"; case 1, 2: return "Partly cloudy"; case 3: return "Overcast"; case 45, 48: return "Fog"; case 51...67, 80...82: return "Rain"; case 71...77, 85, 86: return "Snow"; case 95...99: return "Thunderstorm"; default: return "" } }
    func fetchReminders() {
        if Model.demo { return }
        store.requestFullAccessToReminders { ok, _ in
            guard ok else { return }
            let end = Calendar.current.date(bySettingHour: 23, minute: 59, second: 59, of: Date())!
            self.store.fetchReminders(matching: self.store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: end, calendars: nil)) { r in
                let t = (r ?? []).map { $0.title ?? "" }
                DispatchQueue.main.async { self.reminders = t }
            }
        }
    }
    private var firedReminders = Set<String>()
    // alert once for timed reminders that came due in the last 10 minutes (date-only ones never alert)
    func checkDueReminders() {
        if Model.demo { return }
        guard EKEventStore.authorizationStatus(for: .reminder) == .fullAccess else { return }
        let now = Date()
        store.fetchReminders(matching: store.predicateForIncompleteReminders(withDueDateStarting: now.addingTimeInterval(-600), ending: now, calendars: nil)) { r in
            for x in r ?? [] {
                guard x.dueDateComponents?.hour != nil, let due = x.dueDateComponents?.date else { continue }
                let key = x.calendarItemIdentifier + "\(due.timeIntervalSince1970)"
                DispatchQueue.main.async {
                    guard self.firedReminders.insert(key).inserted else { return }
                    let t = x.title ?? "Reminder"
                    self.notify("bell", t, "Reminder", "soft-timer")
                    self.addAlert("bell", t, "Reminder due", kind: "reminder", sid: key)
                }
            }
        }
    }
    func toggleAwake() {
        if let p = awakeProc { p.terminate(); awakeProc = nil; awake = false; return }
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/caffeinate"); p.arguments = ["-dims"]
        try? p.run(); awakeProc = p; awake = true
    }
    func pickColor() {
        NSColorSampler().show { c in
            guard let c = c?.usingColorSpace(.sRGB) else { return }
            let h = String(format: "#%02X%02X%02X", Int(c.redComponent * 255), Int(c.greenComponent * 255), Int(c.blueComponent * 255))
            DispatchQueue.main.async { self.colors.insert(h, at: 0); self.colors = Array(self.colors.prefix(6)); self.picked = h; NSPasteboard.general.clearContents(); NSPasteboard.general.setString(h, forType: .string) }
        }
    }
    func run(_ path: String, _ args: [String]) { let p = Process(); p.executableURL = URL(fileURLWithPath: path); p.arguments = args; try? p.run() }
    func pollClipboard() {
        if Model.demo { return }
        let pb = NSPasteboard.general
        guard pb.changeCount != lastCount else { return }
        lastCount = pb.changeCount
        // skip password managers (concealed/transient types)
        let types = pb.types?.map(\.rawValue) ?? []
        if types.contains("org.nspasteboard.ConcealedType") || types.contains("org.nspasteboard.TransientType") { return }
        let app = NSWorkspace.shared.frontmostApplication?.localizedName ?? "Unknown"
        var clip: Clip?
        if let f = (pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL])?.first {
            clip = Clip(kind: .file, text: f.lastPathComponent, image: nil, file: f, app: app, date: Date())
        } else if let s = pb.string(forType: .string), !s.isEmpty {
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            let isLink = (t.hasPrefix("http://") || t.hasPrefix("https://")) && !t.contains(" ") && !t.contains("\n")
            clip = Clip(kind: isLink ? .link : .text, text: s, image: nil, file: nil, app: app, date: Date())
        } else if let img = NSImage(pasteboard: pb) {
            clip = Clip(kind: .image, text: "", image: img, file: nil, app: app, date: Date())
        }
        guard let c = clip else { return }
        clips.removeAll { $0.kind == c.kind && $0.text == c.text && c.kind != .image }
        clips.insert(c, at: 0); clips = Array(clips.prefix(30))
    }
    func recopy(_ c: Clip) {
        let pb = NSPasteboard.general; pb.clearContents()
        switch c.kind {
        case .image: if let i = c.image { pb.writeObjects([i]) }
        case .file: if let f = c.file { pb.writeObjects([f as NSURL]) }
        default: pb.setString(c.text, forType: .string)
        }
        lastCount = pb.changeCount
    }
    func running(_ app: String) -> Bool { NSWorkspace.shared.runningApplications.contains { $0.localizedName == app } }
    var volBusy = false, slowTick = 0
    func pollSlow() {
        if Model.demo { return }
        if let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
           let src = (IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef])?.first,
           let d = IOPSGetPowerSourceDescription(info, src)?.takeUnretainedValue() as? [String: Any],
           let cap = d[kIOPSCurrentCapacityKey] as? Int { battery = "\(cap)%" } else { battery = "" }
        pollSystem()
        if !open {   // keep the notch equalizer honest while collapsed (every other tick)
            slowTick += 1
            if slowTick % 2 == 0 { pollNowPlaying(); if playing || !sources.isEmpty { pollSources() } }
            return
        }
        if tab == 7 && (codeSub == 0 || codeSub == 3) { loadCodeSessions() }
        guard tab == 1 || tab == 0 else { return }
        if open { pollNowPlaying(); if tab == 6 { refreshHA() }; if tab == 7 || tab == 0 { refreshSessions() }; if tab == 1 || tab == 0 { pollSources() } }
        if volBusy { return }
        volBusy = true
        DispatchQueue.global().async {
            let v = NSAppleScript(source: "output volume of (get volume settings)")?.executeAndReturnError(nil)
            let ok = v?.descriptorType == typeSInt32 || v?.descriptorType == typeSInt16
            let n = v?.int32Value
            DispatchQueue.main.async {
                self.volBusy = false; self.volumeOK = ok
                if ok, let n { self.volume = Double(n) }
            }
        }
    }
    static var res: String { Bundle.main.resourcePath! }
    static func adapter(_ args: [String]) -> Data? {
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        p.arguments = [res + "/mediaremote-adapter.pl", res + "/MediaRemoteAdapter.framework"] + args
        let out = Pipe(); p.standardOutput = out; p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let d = out.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit(); return d
    }
    func pollNowPlaying() {
        if Model.demo { return }
        DispatchQueue.global().async {
            guard let d = Self.adapter(["get"]), let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else {
                DispatchQueue.main.async { self.playing = false; self.title = ""; self.artwork = nil }; return }
            let img = (j["artworkData"] as? String).flatMap { Data(base64Encoded: $0) }.flatMap { NSImage(data: $0) }
            DispatchQueue.main.async {
                self.title = j["title"] as? String ?? ""; self.artist = j["artist"] as? String ?? ""
                self.playing = (j["playing"] as? Bool) ?? false
                self.musicApp = (j["bundleIdentifier"] as? String).flatMap { NSRunningApplication.runningApplications(withBundleIdentifier: $0).first?.localizedName } ?? "Now Playing"
                self.artwork = img
                self.elapsed = j["elapsedTime"] as? Double ?? 0; self.duration = j["duration"] as? Double ?? 0; self.npStamp = (j["timestamp"] as? String).flatMap { ISO8601DateFormatter().date(from: $0) } ?? Date()
            }
        }
    }
    static let browsers = ["Brave Browser", "Google Chrome", "Microsoft Edge"]
    func pollBrowser() {
        if Model.demo { return }
        for b in Self.browsers where running(b) {
            let src = """
            tell application "\(b)"
             repeat with w in windows
              repeat with t in tabs of w
               if URL of t contains "music.youtube.com" or URL of t contains "youtube.com/watch" then
                set js to "(function(){var m=navigator.mediaSession.metadata;var v=document.querySelector('video');if(!m)return '';return JSON.stringify({t:m.title,a:m.artist,art:m.artwork.length?m.artwork[m.artwork.length-1].src:'',p:v?!v.paused:false})})()"
                try
                 with timeout of 1 seconds
                  return "JS" & (execute t javascript js)
                 end timeout
                on error
                 return "TAB" & (title of t) & "|" & (URL of t)
                end try
               end if
              end repeat
             end repeat
            end tell
            return ""
            """
            guard let r = NSAppleScript(source: src)?.executeAndReturnError(nil).stringValue, !r.isEmpty else { continue }
            browser = b; musicApp = b
            var art = ""
            if r.hasPrefix("JS"), let d = String(r.dropFirst(2)).data(using: .utf8),
               let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
                title = j["t"] as? String ?? ""; artist = j["a"] as? String ?? ""
                art = j["art"] as? String ?? ""; playing = j["p"] as? Bool ?? false
            } else if r.hasPrefix("TAB") {
                let p = String(r.dropFirst(3)).components(separatedBy: "|")
                title = (p[0].components(separatedBy: " | ").first ?? p[0]).replacingOccurrences(of: " - YouTube", with: "")
                artist = "Enable JS from Apple Events for full info"; playing = true
                if let u = URLComponents(string: p.last ?? ""), let id = u.queryItems?.first(where: { $0.name == "v" })?.value { art = "https://i.ytimg.com/vi/\(id)/hqdefault.jpg" }
            }
            if !art.isEmpty, art != artURL {
                artURL = art
                if let u = URL(string: art) { URLSession.shared.dataTask(with: u) { d, _, _ in
                    if let d, let i = NSImage(data: d) { DispatchQueue.main.async { self.artwork = i } } }.resume() }
            }
            return
        }
    }
    func pollSystem() {
        if Model.demo { return }
        var size = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        var cur = host_cpu_load_info()
        let ok = withUnsafeMutablePointer(to: &cur) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(size)) { host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &size) } }
        if ok == KERN_SUCCESS, let p = prevCPU {
            let u = Double(cur.cpu_ticks.0 - p.cpu_ticks.0), s = Double(cur.cpu_ticks.1 - p.cpu_ticks.1)
            let i = Double(cur.cpu_ticks.2 - p.cpu_ticks.2), n = Double(cur.cpu_ticks.3 - p.cpu_ticks.3)
            let t = u + s + i + n; if t > 0 { cpu = (u + s + n) / t * 100 }
        }
        if ok == KERN_SUCCESS { prevCPU = cur }
        var vs = vm_statistics64(); var c = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let r = withUnsafeMutablePointer(to: &vs) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(c)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &c) } }
        if r == KERN_SUCCESS {
            let page = Double(vm_kernel_page_size)
            memUsed = Double(vs.active_count + vs.wire_count + vs.compressor_page_count) * page / 1e9
            memTotal = Double(ProcessInfo.processInfo.physicalMemory) / 1e9
        }
        if let v = try? URL(fileURLWithPath: "/").resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey]) {
            diskFree = Double(v.volumeAvailableCapacityForImportantUsage ?? 0) / 1e9; diskTotal = Double(v.volumeTotalCapacity ?? 0) / 1e9
        }
        if let v = try? URL(fileURLWithPath: "/").resourceValues(forKeys: [.volumeAvailableCapacityKey]) { diskFreeRaw = Double(v.volumeAvailableCapacity ?? 0) / 1e9 }
        let nb = netBytes()
        if let l = lastNet { netDown = Double(nb.0 &- l.0) * 8 / 1e6 / 2; netUp = Double(nb.1 &- l.1) * 8 / 1e6 / 2 }
        lastNet = nb
        pushHist(&memHist, memUsed); pushHist(&cpuHist, cpu); pushHist(&netHist, netDown)
        let frac = memTotal > 0 ? memUsed / memTotal : 0
        memPressure = frac > 0.85 ? "high" : frac > 0.7 ? "medium" : "normal"
        throttled = ProcessInfo.processInfo.thermalState.rawValue >= 2
    }
    func media(_ cmd: String) {
        let id = cmd == "next track" ? "4" : cmd == "previous track" ? "5" : "2"
        DispatchQueue.global().async { _ = Self.adapter(["send", id]); DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { self.pollNowPlaying() } }
    }
    func browserControl(_ cmd: String) {
        let js: String
        switch cmd {
        case "next track": js = "(document.querySelector('.next-button,.ytp-next-button')||{click(){}}).click()"
        case "previous track": js = "(document.querySelector('.previous-button')||{click(){}}).click()"
        default: js = "var v=document.querySelector('video');v.paused?v.play():v.pause()"
        }
        let src = """
        tell application "\(musicApp)"
         repeat with w in windows
          repeat with t in tabs of w
           if URL of t contains "music.youtube.com" or URL of t contains "youtube.com/watch" then
            execute t javascript "\(js)"
            return
           end if
          end repeat
         end repeat
        end tell
        """
        var err: NSDictionary?
        NSAppleScript(source: src)?.executeAndReturnError(&err)
        if err != nil { mediaKey(cmd) }
    }
    // fallback when browser JS is disabled: system media keys (16=play, 17=next, 18=prev)
    func mediaKey(_ cmd: String) {
        let key: Int = cmd == "next track" ? 17 : cmd == "previous track" ? 18 : 16
        for down in [true, false] {
            let e = NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: NSEvent.ModifierFlags(rawValue: down ? 0xa00 : 0xb00),
                timestamp: 0, windowNumber: 0, context: nil, subtype: 8, data1: (key << 16) | ((down ? 0xa : 0xb) << 8), data2: -1)
            e?.cgEvent?.post(tap: .cghidEventTap)
        }
    }
    var isBrowser: Bool { Self.browsers.contains(musicApp) }
    static let probeJS = "(function(){var all=[].slice.call(document.querySelectorAll('video,audio'));var md=navigator.mediaSession.metadata;var m=all.filter(function(e){return !e.ended&&e.readyState>2&&(!e.paused||md)&&(md||!e.muted)});if(!m.length)return '';var e=m.filter(function(x){return !x.paused})[0]||m[0];var yt=document.querySelector('ytmusic-player-bar');var v=e.volume*100;if(yt&&yt.playerApi&&yt.playerApi.getVolume)v=yt.playerApi.getVolume();return JSON.stringify({t:md?md.title:document.title,a:md?md.artist:'',p:e.paused,v:Math.round(v),mu:e.muted,h:location.hostname,art:(md&&md.artwork&&md.artwork.length)?md.artwork[md.artwork.length-1].src:'',c:e.currentTime||0,d:isFinite(e.duration)?e.duration:0})})()"
    var srcBusy = false
    func pollSources() {
        if Model.demo { return }
        if srcBusy { return }
        srcBusy = true
        DispatchQueue.global().async {
            var found: [Src] = []; var jsErr = false
            for b in Self.browsers where self.running(b) {
                let src = """
                tell application "\(b)"
                 set out to ""
                 set errs to 0
                 set oks to 0
                 repeat with w in windows
                  set wid to id of w
                  set i to 0
                  repeat with t in tabs of w
                   set i to i + 1
                   if URL of t starts with "http" then
                    try
                     with timeout of 1 seconds
                      set r to execute t javascript "\(Self.probeJS)"
                     end timeout
                     set oks to oks + 1
                     if r is not "" then set out to out & wid & "|" & i & "|" & r & (ASCII character 10)
                    on error
                     set errs to errs + 1
                    end try
                   end if
                  end repeat
                 end repeat
                 if oks is 0 and errs > 0 then return "ERR"
                 return out
                end tell
                """
                var err: NSDictionary?
                guard let r = NSAppleScript(source: src)?.executeAndReturnError(&err).stringValue, err == nil else { jsErr = true; continue }
                if r == "ERR" { jsErr = true; continue }
                for line in r.split(separator: "\n") {
                    let p = line.split(separator: "|", maxSplits: 2).map(String.init)
                    guard p.count == 3, let wid = Int(p[0]), let idx = Int(p[1]), let d = p[2].data(using: .utf8),
                          let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { continue }
                    found.append(Src(id: "\(b)\(wid):\(idx)", wid: wid, idx: idx, app: b, title: j["t"] as? String ?? "", artist: j["a"] as? String ?? "",
                                     paused: j["p"] as? Bool ?? false, volume: (j["v"] as? Double) ?? 50, muted: j["mu"] as? Bool ?? false, site: j["h"] as? String ?? "", art: j["art"] as? String ?? "", cur: j["c"] as? Double ?? 0, dur: j["d"] as? Double ?? 0, stamp: Date()))
                }
            }
            DispatchQueue.main.async {
                found.forEach { self.loadArt($0.art) }
                self.srcBusy = false
                self.tabVolErr = jsErr && found.isEmpty
                if Date().timeIntervalSince(self.srcTouched) > 3 { self.sources = found }
            }
        }
    }
    @Published var arts: [String: NSImage] = [:]
    private var artLoading = Set<String>()
    func loadArt(_ u: String) {
        guard !u.isEmpty, arts[u] == nil, !artLoading.contains(u), let url = URL(string: u) else { return }
        artLoading.insert(u)
        URLSession.shared.dataTask(with: url) { d, _, _ in
            if let d, let i = NSImage(data: d) { DispatchQueue.main.async { self.arts[u] = i } } }.resume()
    }
    func addDropped(_ provs: [NSItemProvider]) -> Bool {
        var ok = false
        for p in provs {
            if p.hasItemConformingToTypeIdentifier("public.file-url") {
                ok = true
                _ = p.loadObject(ofClass: URL.self) { u, _ in if let u { DispatchQueue.main.async { if !self.shelf.contains(u) { self.shelf.append(u) } } } }
            } else if p.hasItemConformingToTypeIdentifier("public.image") {
                ok = true
                p.loadDataRepresentation(forTypeIdentifier: "public.image") { d, _ in
                    guard let d else { return }
                    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("MyNotch", isDirectory: true)
                    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                    let f = dir.appendingPathComponent("Dropped \(Int(Date().timeIntervalSince1970)).png")
                    if let rep = NSBitmapImageRep(data: d), let png = rep.representation(using: .png, properties: [:]) { try? png.write(to: f); DispatchQueue.main.async { self.shelf.append(f) } }
                }
            }
        }
        return ok
    }
    func share(_ service: NSSharingService.Name) { NSSharingService(named: service)?.perform(withItems: shelf) }
    func srcJS(_ s: Src, _ js: String) {
        DispatchQueue.global().async {
            let src = "tell application \"\(s.app)\" to execute (tab \(s.idx) of (first window whose id is \(s.wid))) javascript \"\(js)\""
            NSAppleScript(source: src)?.executeAndReturnError(nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { self.srcTouched = .distantPast; self.pollSources() }
        }
    }
    var mainSource: Src? {
        let music = ["music.", "spotify", "soundcloud", "bandcamp", "tidal", "deezer"]
        return sources.first { s in music.contains { s.site.contains($0) } } ?? sources.first { !$0.site.contains("twitch") }
    }
    func srcCmd(_ s: Src, _ cmd: String) {
        switch cmd {
        case "next track": srcJS(s, "var b=document.querySelector('.next-button,[data-testid=control-button-skip-forward],.ytp-next-button');if(b)b.click()")
        case "previous track": srcJS(s, "var b=document.querySelector('.previous-button,[data-testid=control-button-skip-back]');if(b)b.click();else{var v=document.querySelector('video,audio');if(v)v.currentTime=0}")
        default: srcToggle(s)
        }
    }
    func srcToggle(_ s: Src) { srcJS(s, "var m=[].slice.call(document.querySelectorAll('video,audio'));var e=m.filter(function(x){return !x.paused})[0]||m[0];e.paused?e.play():e.pause()") }
    func srcMute(_ s: Src) { srcJS(s, "[].slice.call(document.querySelectorAll('video,audio')).forEach(function(e){e.muted=!e.muted})") }
    func srcVolume(_ s: Src, _ v: Double) {
        srcTouched = Date()
        if let i = sources.firstIndex(where: { $0.id == s.id }) { sources[i].volume = v }
        let V = Int(v)
        DispatchQueue.global().async {
            let src = "tell application \"\(s.app)\" to execute (tab \(s.idx) of (first window whose id is \(s.wid))) javascript \"(function(V){var b=document.querySelector('ytmusic-player-bar');if(b&&b.playerApi){b.playerApi.setVolume(V);return}var p=document.getElementById('movie_player');if(p&&p.setVolume){p.setVolume(V);return}[].slice.call(document.querySelectorAll('video,audio')).forEach(function(e){e.volume=V/100})})(\(V))\""
            NSAppleScript(source: src)?.executeAndReturnError(nil)
        }
    }
    func setTabVolume(_ v: Double) {
        let app = musicApp
        DispatchQueue.global().async {
            let src = """
            tell application "\(app)"
             repeat with w in windows
              repeat with t in tabs of w
               if URL of t contains "youtube.com" or URL of t contains "spotify.com" or URL of t contains "soundcloud.com" then
                execute t javascript "(function(V){var b=document.querySelector('ytmusic-player-bar');if(b&&b.playerApi){b.playerApi.setVolume(V);return}var p=document.getElementById('movie_player');if(p&&p.setVolume){p.setVolume(V);return}document.querySelectorAll('video,audio').forEach(function(e){e.volume=V/100})})(\(Int(v)))"
               end if
              end repeat
             end repeat
            end tell
            """
            var err: NSDictionary?
            NSAppleScript(source: src)?.executeAndReturnError(&err)
            DispatchQueue.main.async { self.tabVolErr = err != nil }
        }
    }
    func setVolume(_ v: Double) { DispatchQueue.global().async { NSAppleScript(source: "set volume output volume \(Int(v))")?.executeAndReturnError(nil) } }
    // mac
    @Published var macSub = 0
    @Published var memHist: [Double] = []
    @Published var cpuHist: [Double] = []
    @Published var netHist: [Double] = []
    @Published var netDown = 0.0
    @Published var netUp = 0.0
    @Published var memPressure = "normal"
    @Published var throttled = false
    @Published var appsGB = 0.0
    @Published var systemGB = 0.0
    @Published var diskFreeRaw = 0.0
    @Published var cleanItems: [(String, Double, String, String)] = []
    @Published var appSizes: [(String, Double, String)] = []
    private var lastNet: (UInt32, UInt32)?
    static func du(_ path: String) -> Double {
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/du"); p.arguments = ["-skx", path]   // -x: never cross into other volumes (the /System tree firmlinks to your whole Data volume)
        let out = Pipe(); p.standardOutput = out; p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return 0 }
        let d = out.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
        return (Double(String(data: d, encoding: .utf8)?.split(whereSeparator: \.isWhitespace).first ?? "0") ?? 0) / 1e6
    }
    func refreshStorageSplit() {
        if Model.demo { return }
        DispatchQueue.global().async {
            let apps = Self.du("/Applications"), sys = Self.du("/System/Library") + Self.du("/Library")
            DispatchQueue.main.async { self.appsGB = apps; self.systemGB = sys }
        }
    }
    func refreshMacSizes() {
        if Model.demo { return }
        let h = NSHomeDirectory()
        let items: [(String, String, String)] = [("Trash", "trash", h + "/.Trash"), ("Downloads", "arrow.down.circle", h + "/Downloads"), ("App caches", "shippingbox", h + "/Library/Caches"), ("Xcode derived data", "hammer", h + "/Library/Developer/Xcode/DerivedData")]
        cleanItems = items.map { ($0.0, -1, $0.1, $0.2) }
        DispatchQueue.global().async {
            let r = items.map { ($0.0, Self.du($0.2), $0.1, $0.2) }
            DispatchQueue.main.async { self.cleanItems = r }
        }
        DispatchQueue.global().async {
            let apps = ((try? FileManager.default.contentsOfDirectory(atPath: "/Applications")) ?? []).filter { $0.hasSuffix(".app") }
            let r = apps.map { ($0.replacingOccurrences(of: ".app", with: ""), Self.du("/Applications/" + $0), "/Applications/" + $0) }.sorted { $0.1 > $1.1 }.prefix(14)
            DispatchQueue.main.async { self.appSizes = Array(r) }
        }
    }
    func netBytes() -> (UInt32, UInt32) {
        var ifap: UnsafeMutablePointer<ifaddrs>?; var i: UInt32 = 0, o: UInt32 = 0
        guard getifaddrs(&ifap) == 0 else { return (0, 0) }
        var p = ifap
        while let a = p {
            if String(cString: a.pointee.ifa_name).hasPrefix("en"), let addr = a.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_LINK), let d = a.pointee.ifa_data {
                let ifd = d.assumingMemoryBound(to: if_data.self).pointee; i &+= ifd.ifi_ibytes; o &+= ifd.ifi_obytes }
            p = a.pointee.ifa_next
        }
        freeifaddrs(ifap); return (i, o)
    }
    func pushHist(_ arr: inout [Double], _ v: Double) { arr.append(v); if arr.count > 40 { arr.removeFirst() } }
    // MARK: mac: clean up, apps, care
    struct CleanCat: Identifiable { let id: String; let title: String; var urls: [URL]; var bytes: Double; var on: Bool; let note: String }
    @Published var scanState = 0   // 0 idle, 1 scanning, 2 done
    @Published var cats: [CleanCat] = []
    var foundGB: Double { cats.filter { $0.id != "sims" }.reduce(0) { $0 + $1.bytes } }
    var selGB: Double { cats.filter { $0.on && $0.id != "sims" }.reduce(0) { $0 + $1.bytes } }
    func confirm(_ title: String, _ detail: String, _ ok: String) -> Bool {
        holdOpen = true; defer { holdOpen = false }
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert(); a.messageText = title; a.informativeText = detail; a.addButton(withTitle: ok); a.addButton(withTitle: "Cancel")
        return a.runModal() == .alertFirstButtonReturn
    }
    func scan() {
        if Model.demo { return }
        scanState = 1
        DispatchQueue.global().async {
            let fm = FileManager.default, h = NSHomeDirectory()
            func kids(_ p: String) -> [URL] { (try? fm.contentsOfDirectory(at: URL(fileURLWithPath: p), includingPropertiesForKeys: nil)) ?? [] }
            let cutoff = Date().addingTimeInterval(-30 * 86400)
            let old = kids(h + "/Downloads").filter { ((try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date()) < cutoff }
            let r = [
                CleanCat(id: "caches", title: "App caches", urls: kids(h + "/Library/Caches"), bytes: Self.du(h + "/Library/Caches"), on: true, note: ""),
                CleanCat(id: "logs", title: "Logs", urls: kids(h + "/Library/Logs"), bytes: Self.du(h + "/Library/Logs"), on: true, note: ""),
                CleanCat(id: "downloads", title: "Downloads older than 30 days", urls: old, bytes: old.reduce(0) { $0 + Self.du($1.path) }, on: false, note: ""),
                CleanCat(id: "sims", title: "Xcode simulators", urls: [], bytes: Self.du(h + "/Library/Developer/CoreSimulator"), on: false, note: "xcrun simctl delete unavailable")]
            DispatchQueue.main.async { self.cats = r; self.scanState = 2 }
        }
    }
    func trashSelected() {
        let urls = cats.filter { $0.on && $0.id != "sims" }.flatMap(\.urls)
        guard !urls.isEmpty, confirm("Move \(urls.count) items to the Trash?", "About \(String(format: "%.1f", selGB)) GB. Nothing is permanently deleted: use Put Back in the Trash to undo.", "Move to Trash") else { return }
        NSWorkspace.shared.recycle(urls) { _, _ in DispatchQueue.main.async { self.scan() } }
    }
    struct AppRow: Identifiable { let id: String; let name: String; let gb: Double; let used: String }
    @Published var appRows: [AppRow] = []
    @Published var appSel = Set<String>()
    func loadApps() {
        if Model.demo { return }
        DispatchQueue.global().async {
            let apps = ((try? FileManager.default.contentsOfDirectory(atPath: "/Applications")) ?? []).filter { $0.hasSuffix(".app") }
            let rows = apps.map { a -> AppRow in
                let path = "/Applications/" + a
                var used = ""
                if let item = MDItemCreate(nil, path as CFString), let d = MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date {
                    let days = Calendar.current.dateComponents([.day], from: Calendar.current.startOfDay(for: d), to: Calendar.current.startOfDay(for: Date())).day ?? 0
                    used = days == 0 ? "Used today" : days < 60 ? "Used \(days)d ago" : "Not opened in a long time"
                }
                return AppRow(id: path, name: a.replacingOccurrences(of: ".app", with: ""), gb: Self.du(path), used: used)
            }.sorted { $0.gb > $1.gb }
            DispatchQueue.main.async { self.appRows = Array(rows.prefix(40)) }
        }
    }
    func uninstall(_ paths: [String]) {
        guard !paths.isEmpty, confirm("Move \(paths.count) app\(paths.count == 1 ? "" : "s") to the Trash?", paths.map { URL(fileURLWithPath: $0).lastPathComponent }.joined(separator: ", ") + "\\n\\nYou can undo with Put Back in the Trash. App settings and data are left in place.", "Move to Trash") else { return }
        NSWorkspace.shared.recycle(paths.map { URL(fileURLWithPath: $0) }) { _, _ in DispatchQueue.main.async { self.appSel = []; self.loadApps() } }
    }
    // keyboard lock
    @Published var kbSecs = 60
    @Published var kbBlack = true
    @Published var kbLocked = false
    @Published var kbLeft = 0
    private var kbTimer: Timer?
    private var kbWins: [NSWindow] = []
    private var kbLabels: [NSTextField] = []
    func askAccessibility() { _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true] as CFDictionary) }
    func startKbLock() {
        guard AXIsProcessTrusted() else { askAccessibility(); return }
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: ~0, callback: kbSwallow, userInfo: nil) else { askAccessibility(); return }
        kbTapRef = tap
        let src = CFMachPortCreateRunLoopSource(nil, tap, 0); CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        kbLocked = true; kbLeft = kbSecs
        if kbBlack { for s in NSScreen.screens {
            let w = NSWindow(contentRect: s.frame, styleMask: .borderless, backing: .buffered, defer: false)
            w.backgroundColor = .black; w.level = .screenSaver; w.ignoresMouseEvents = true; w.collectionBehavior = [.canJoinAllSpaces, .stationary]
            let l = NSTextField(labelWithString: ""); l.textColor = NSColor(white: 0.35, alpha: 1); l.font = .systemFont(ofSize: 22); l.alignment = .center
            l.frame = NSRect(x: 0, y: s.frame.height / 2 - 20, width: s.frame.width, height: 40); w.contentView?.addSubview(l)
            w.orderFrontRegardless(); kbWins.append(w); kbLabels.append(l) } }
        kbTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.kbLeft -= 1; self.kbLabels.forEach { $0.stringValue = "Keyboard and trackpad locked · \(self.kbLeft)s" }
            if self.kbLeft <= 0 { self.stopKbLock() }
        }
        kbLabels.forEach { $0.stringValue = "Keyboard and trackpad locked · \(kbSecs)s" }
    }
    func stopKbLock() {
        kbTimer?.invalidate(); kbTimer = nil
        if let t = kbTapRef { CGEvent.tapEnable(tap: t, enable: false); CFMachPortInvalidate(t); kbTapRef = nil }
        kbWins.forEach { $0.orderOut(nil) }; kbWins = []; kbLabels = []; kbLocked = false
    }
    // speed test
    @Published var speedRunning = false
    @Published var speedDown = 0.0
    @Published var speedUp = 0.0
    func runSpeed() {
        speedRunning = true
        DispatchQueue.global().async {
            let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/networkQuality"); p.arguments = ["-c"]
            let out = Pipe(); p.standardOutput = out; p.standardError = FileHandle.nullDevice
            var dl = 0.0, ul = 0.0
            if (try? p.run()) != nil { let d = out.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
                if let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] { dl = (j["dl_throughput"] as? Double ?? 0) / 1e6; ul = (j["ul_throughput"] as? Double ?? 0) / 1e6 } }
            DispatchQueue.main.async { self.speedDown = dl; self.speedUp = ul; self.speedRunning = false }
        }
    }
    // clean screen (hides desktop icons)
    @Published var cleanScreen = false
    private var cleanWins: [NSWindow] = []
    // covers the desktop icons with a copy of the wallpaper; no Finder restart, so no Finder windows reappear
    func setCleanScreen(_ on: Bool) {
        cleanScreen = on
        cleanWins.forEach { $0.orderOut(nil) }; cleanWins = []
        guard on else { return }
        for sc in NSScreen.screens {
            let w = NSWindow(contentRect: sc.frame, styleMask: .borderless, backing: .buffered, defer: false)
            w.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
            w.ignoresMouseEvents = true; w.backgroundColor = .black; w.isOpaque = true; w.hasShadow = false
            w.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
            if let u = NSWorkspace.shared.desktopImageURL(for: sc), let img = NSImage(contentsOf: u) {
                let v = NSView(frame: NSRect(origin: .zero, size: sc.frame.size)); v.wantsLayer = true
                v.layer?.contents = img; v.layer?.contentsGravity = .resizeAspectFill; v.layer?.masksToBounds = true
                w.contentView = v
            }
            w.orderFront(nil); cleanWins.append(w)
        }
    }
    // MARK: code tab
    @Published var codeSub = 0
    struct CodeSession: Identifiable { let id: String; let name: String; let title: String; let last: String; let tool: String; let age: TimeInterval; var hooked: Bool? = nil; let loaded = Date(); var working: Bool { let a = age - loaded.timeIntervalSinceNow; return hooked.map { $0 && a < 120 } ?? (a < 30) } }
    @Published var codeSessions: [CodeSession] = []
    struct Server: Identifiable { let id: Int; let port: Int; let label: String; let sub: String; let pid: Int }
    @Published var servers: [Server] = []
    @Published var prs: [(String, String, String)] = []   // title, repo, url
    @Published var prState = 0   // 0 idle, 1 loading, 2 done, 3 gh missing / not signed in
    @Published var todayFiles = 0
    @Published var todayList: [(String, Int)] = []
    static func runOut(_ exe: String, _ args: [String]) -> String {
        let p = Process(); p.executableURL = URL(fileURLWithPath: exe); p.arguments = args
        let out = Pipe(); p.standardOutput = out; p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return "" }
        let d = out.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
        return String(data: d, encoding: .utf8) ?? ""
    }
    static func claudeFiles(within secs: TimeInterval) -> [(URL, Date)] {
        let fm = FileManager.default, root = fm.homeDirectoryForCurrentUser.appendingPathComponent(".claude/projects")
        var out: [(URL, Date)] = []
        for dir in (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] {
            for f in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] where f.pathExtension == "jsonl" {
                if let d = try? f.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, -d.timeIntervalSinceNow < secs { out.append((f, d)) }
            }
        }
        return out.sorted { $0.1 > $1.1 }
    }
    func loadCodeSessions() {
        if Model.demo { return }
        DispatchQueue.global().async {
            var rows: [CodeSession] = []
            for (f, d) in Self.claudeFiles(within: 86400).prefix(10) {
                guard let h = try? FileHandle(forReadingFrom: f) else { continue }
                let size = (try? h.seekToEnd()) ?? 0
                try? h.seek(toOffset: size > 300_000 ? size - 300_000 : 0)
                let txt = String(data: (try? h.readToEnd()) ?? Data(), encoding: .utf8) ?? ""
                var title = "", last = "", cwd = "", tool = "", sawAsst = false
                for line in txt.split(separator: "\n").reversed() {
                    guard let j = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { continue }
                    if cwd.isEmpty, let c = j["cwd"] as? String { cwd = c }
                    if !sawAsst, j["type"] as? String == "assistant", let msg = j["message"] as? [String: Any], let parts = msg["content"] as? [[String: Any]] {
                        sawAsst = true
                        if let t = parts.last(where: { $0["type"] as? String == "tool_use" }), let inp = t["input"] as? [String: Any] {
                            let nm = t["name"] as? String ?? ""
                            tool = (inp["command"] as? String) ?? (inp["file_path"] as? String).map { nm + " " + URL(fileURLWithPath: $0).lastPathComponent } ?? nm
                            tool = tool.replacingOccurrences(of: "\n", with: " ")
                        }
                    }
                    if title.isEmpty, j["type"] as? String == "ai-title", let t = j["aiTitle"] as? String { title = t }
                    if last.isEmpty, j["type"] as? String == "user", let msg = j["message"] as? [String: Any] {
                        if let s = msg["content"] as? String { last = s }
                        else if let parts = msg["content"] as? [[String: Any]], let t = parts.first(where: { $0["type"] as? String == "text" })?["text"] as? String { last = t }
                    }
                    if !title.isEmpty && !last.isEmpty && !cwd.isEmpty { break }
                }
                let name = cwd.isEmpty ? f.deletingLastPathComponent().lastPathComponent : URL(fileURLWithPath: cwd).lastPathComponent
                rows.append(CodeSession(id: f.path, name: name, title: title, last: String(last.replacingOccurrences(of: "\n", with: " ").prefix(90)), tool: String(tool.prefix(70)), age: -d.timeIntervalSinceNow, hooked: DispatchQueue.main.sync { self.hookState[URL(fileURLWithPath: f.path).deletingPathExtension().lastPathComponent].map { $0 == "working" } }))
            }
            DispatchQueue.main.async { self.codeSessions = rows }
        }
    }
    func loadToday() {
        if Model.demo { return }
        DispatchQueue.global().async {
            let start = Calendar.current.startOfDay(for: Date()).timeIntervalSinceNow * -1
            var total = Set<String>(); var list: [(String, Int)] = []
            for (f, _) in Self.claudeFiles(within: start) {
                guard let size = try? f.resourceValues(forKeys: [.fileSizeKey]).fileSize, size < 40_000_000, let txt = try? String(contentsOf: f, encoding: .utf8) else { continue }
                var files = Set<String>(), cwd = ""
                for line in txt.split(separator: "\n") {
                    if cwd.isEmpty, let r = line.range(of: "\"cwd\":\""), let e = line[r.upperBound...].firstIndex(of: "\"") { cwd = String(line[r.upperBound..<e]) }
                    guard line.contains("\"name\":\"Edit\"") || line.contains("\"name\":\"Write\"") || line.contains("\"name\":\"MultiEdit\"") else { continue }
                    for part in line.components(separatedBy: "\"file_path\":\"").dropFirst() { if let e = part.firstIndex(of: "\"") { files.insert(String(part[..<e])) } }
                }
                total.formUnion(files)
                list.append((cwd.isEmpty ? f.deletingLastPathComponent().lastPathComponent : URL(fileURLWithPath: cwd).lastPathComponent, files.count))
            }
            DispatchQueue.main.async { self.todayFiles = total.count; self.todayList = list }
        }
    }
    func loadServers() {
        if Model.demo { return }
        DispatchQueue.global().async {
            let out = Self.runOut("/usr/sbin/lsof", ["-nP", "-iTCP", "-sTCP:LISTEN", "-a", "-u", NSUserName()])
            var byPort: [Int: Int] = [:]
            for l in out.split(separator: "\n").dropFirst() {
                let c = l.split(whereSeparator: \.isWhitespace)
                guard c.count >= 9, let pid = Int(c[1]), let port = Int(c[8].split(separator: ":").last ?? "") else { continue }
                byPort[port] = pid
            }
            guard !byPort.isEmpty else { DispatchQueue.main.async { self.servers = [] }; return }
            let ps = Self.runOut("/bin/ps", ["-o", "pid=,etime=,command=", "-p", Set(byPort.values).map(String.init).joined(separator: ",")])
            var info: [Int: (String, String)] = [:]
            for l in ps.split(separator: "\n") {
                let t = l.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
                if t.count == 3, let pid = Int(t[0]) { info[pid] = (String(t[1]), String(t[2])) }
            }
            var rows: [Server] = []
            for (port, pid) in byPort.sorted(by: { $0.key < $1.key }) {
                guard let (et, cmd) = info[pid] else { continue }
                if ["/System", "/usr/", "/Applications", "/Library", "/sbin"].contains(where: { cmd.hasPrefix($0) }) || (cmd.contains(".app/Contents/") && !cmd.contains("Python.app/Contents/MacOS/Python")) { continue }   // hide app helpers, keep dev servers
                let tok = cmd.split(separator: " ").map(String.init)
                var label = URL(fileURLWithPath: tok.first ?? cmd).lastPathComponent
                if label.lowercased().hasPrefix("python"), let s = tok.dropFirst().first(where: { !$0.hasPrefix("-") }) { label = "python " + URL(fileURLWithPath: s).lastPathComponent }
                // etime: [[dd-]hh:]mm:ss
                var up = et; if let dash = et.firstIndex(of: "-") { up = "\(et[..<dash])d \(et[et.index(after: dash)...].prefix(2))h" } else if et.split(separator: ":").count == 3 { up = "\(et.split(separator: ":")[0])h \(et.split(separator: ":")[1])m" } else { up = "\(et.split(separator: ":")[0])m" }
                rows.append(Server(id: port, port: port, label: label, sub: "pid \(pid) · Up \(up)", pid: pid))
            }
            DispatchQueue.main.async { self.servers = rows }
        }
    }
    func stopServer(_ s: Server) {
        guard confirm("Stop \(s.label) on port \(s.port)?", "This ends the process (pid \(s.pid)). Anything it was doing stops.", "Stop") else { return }
        kill(pid_t(s.pid), SIGTERM)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { self.loadServers() }
    }
    func stopAllServers() {
        guard !servers.isEmpty, confirm("Stop all \(servers.count) dev servers?", "This ends every process listed under Servers. Anything they were doing stops.", "Stop all") else { return }
        servers.forEach { kill(pid_t($0.pid), SIGTERM) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { self.loadServers() }
    }
    func loadPRs() {
        if Model.demo { return }
        prState = 1
        DispatchQueue.global().async {
            let gh = ["/opt/homebrew/bin/gh", "/usr/local/bin/gh"].first { FileManager.default.isExecutableFile(atPath: $0) }
            guard let gh else { DispatchQueue.main.async { self.prState = 3 }; return }
            let out = Self.runOut(gh, ["search", "prs", "--author", "@me", "--state", "open", "--limit", "8", "--json", "title,url,repository"])
            guard let a = try? JSONSerialization.jsonObject(with: Data(out.utf8)) as? [[String: Any]] else { DispatchQueue.main.async { self.prState = 3 }; return }
            let rows = a.map { ($0["title"] as? String ?? "", ($0["repository"] as? [String: Any])?["nameWithOwner"] as? String ?? "", $0["url"] as? String ?? "") }
            DispatchQueue.main.async { self.prs = rows; self.prState = 2 }
        }
    }
    // timers
    @Published var timerMode = 0          // 0 countdown, 1 stopwatch, 2 pomodoro
    @Published var setSecs = 300 { didSet { if !editingTime { timeText = String(format: "%02d:%02d", setSecs / 60, setSecs % 60) } } }
    @Published var timeText = "05:00"
    var editingTime = false
    var setMin: Int { get { setSecs / 60 } set { setSecs = newValue * 60 } }
    @Published var timerRunning = false
    @Published var swElapsed = 0
    @Published var pomoBreak = false
    func startTimer() {
        ticker?.invalidate(); timerRunning = true
        switch timerMode { case 1: swElapsed = 0; case 2: pomoBreak = false; timerLeft = 25 * 60; default: timerLeft = setSecs }
        ticker = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] t in
            guard let self else { return }
            if self.timerMode == 1 { self.swElapsed += 1; return }
            self.timerLeft -= 1
            if self.timerLeft <= 0 {
                if self.timerMode == 2 { self.pomoBreak.toggle(); self.timerLeft = (self.pomoBreak ? 5 : 25) * 60; self.notify("cup.and.saucer", self.pomoBreak ? "Break time" : "Back to focus", self.pomoBreak ? "5 minutes" : "25 minutes", "soft-timer") }
                else { t.invalidate(); self.timerRunning = false; self.timerLeft = 0; self.notify("checkmark", "Timer finished", "Your countdown is up", "soft-timer"); self.addAlert("checkmark", "Timer finished", "Your countdown is up", kind: "timer") }
            }
        }
    }
    func stopTimer() { ticker?.invalidate(); timerRunning = false; timerLeft = 0 }
    // quick tools: colours, camera, awake
    @Published var colors: [String] = []
    @Published var cameraOn = false
    let session = AVCaptureSession()
    func toggleCamera() {
        if cameraOn { session.stopRunning(); cameraOn = false; return }
        AVCaptureDevice.requestAccess(for: .video) { ok in
            guard ok, let dev = AVCaptureDevice.default(for: .video), let inp = try? AVCaptureDeviceInput(device: dev) else { return }
            if self.session.inputs.isEmpty, self.session.canAddInput(inp) { self.session.addInput(inp) }
            DispatchQueue.global().async { self.session.startRunning(); DispatchQueue.main.async { self.cameraOn = true } }
        }
    }
    @Published var awakeLabel = ""
    func setAwake(_ secs: Int?) {   // nil = forever
        awakeProc?.terminate(); awakeProc = nil; awake = false; awakeLabel = ""
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/caffeinate")
        p.arguments = ["-dims"] + (secs.map { ["-t", "\($0)"] } ?? [])
        p.terminationHandler = { _ in DispatchQueue.main.async { self.awake = false; self.awakeLabel = "" } }
        try? p.run(); awakeProc = p; awake = true
        awakeLabel = secs.map { $0 >= 3600 ? "For \($0 / 3600) h" : "For \($0 / 60) min" } ?? "Until you turn it off"
    }
    // capture
    @Published var capMode = 0
    @Published var capTimer = 0
    @Published var capSave = 0
    @Published var captures: [URL] = []
    @Published var recording = false
    private var recProc: Process?
    private var tmpDir: URL { let d = FileManager.default.temporaryDirectory.appendingPathComponent("MyNotch", isDirectory: true); try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true); return d }
    func finishCapture(_ f: URL, isImage: Bool) {
        guard FileManager.default.fileExists(atPath: f.path) else { return }
        var final = f
        if isImage {
            switch capSave {
            case 0: if let i = NSImage(contentsOf: f) { NSPasteboard.general.clearContents(); NSPasteboard.general.writeObjects([i]) }
            case 1: shelf.append(f)
            default:
                let dst = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop/" + f.lastPathComponent)
                try? FileManager.default.moveItem(at: f, to: dst); final = dst
            }
        } else { final = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop/" + f.lastPathComponent); try? FileManager.default.moveItem(at: f, to: final) }
        captures.insert(final, at: 0)
    }
    func capture() {
        let f = tmpDir.appendingPathComponent("Capture \(Int(Date().timeIntervalSince1970)).png")
        var args = ["-x"]
        if capMode == 0 { args += ["-i"] } else if capMode == 1 { args += ["-i", "-w"] }
        if capTimer > 0 { args += ["-T", "\(capTimer)"] }
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture"); p.arguments = args + [f.path]
        p.terminationHandler = { _ in DispatchQueue.main.async { self.finishCapture(f, isImage: true) } }
        try? p.run()
    }
    func toggleRecord() {
        if let p = recProc { p.interrupt(); recProc = nil; recording = false; return }
        let f = tmpDir.appendingPathComponent("Recording \(Int(Date().timeIntervalSince1970)).mov")
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture"); p.arguments = ["-v", "-x", f.path]
        p.terminationHandler = { _ in DispatchQueue.main.async { self.recording = false; self.recProc = nil; self.finishCapture(f, isImage: false) } }
        do { try p.run(); recProc = p; recording = true } catch {}
    }
    // launch
    @Published var favApps: [String] = UserDefaults.standard.stringArray(forKey: "favApps") ?? []
    var holdOpen = false   // keep the notch open while a dialog is showing
    func addFav() {
        guard !holdOpen, favApps.count < 6 else { return }
        holdOpen = true
        NSApp.activate(ignoringOtherApps: true)
        let o = NSOpenPanel(); o.directoryURL = URL(fileURLWithPath: "/Applications"); o.allowedContentTypes = [.application]; o.level = .modalPanel + 2
        o.begin { r in
            self.holdOpen = false
            if r == .OK, let u = o.url, !self.favApps.contains(u.path), self.favApps.count < 6 {
                self.favApps.append(u.path); UserDefaults.standard.set(self.favApps, forKey: "favApps")
            }
        }
    }
    func removeFav(_ p: String) { favApps.removeAll { $0 == p }; UserDefaults.standard.set(favApps, forKey: "favApps") }
    func openSettings(_ pane: String) { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.\(pane).extension")!) }
    func snap(_ part: String) {
        let f = NSScreen.screens[0].frame, top = 25.0, w = f.width, h = f.height - top
        let (x, y, ww, hh): (Double, Double, Double, Double) = part == "left" ? (0, top, w / 2, h) : part == "right" ? (w / 2, top, w / 2, h) : (0, top, w, h)
        let src = "tell application \"System Events\" to tell (first application process whose frontmost is true) to tell window 1 to set {position, size} to {{\(Int(x)), \(Int(y))}, {\(Int(ww)), \(Int(hh))}}"
        DispatchQueue.global().async { NSAppleScript(source: src)?.executeAndReturnError(nil) }
    }
    // drives
    @Published var drives: [URL] = []
    func refreshDrives() { if Model.demo { return }; // only when the System pane is opened, so it never probes volumes in the background
        DispatchQueue.global().async {
            let d = (FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: [.volumeIsInternalKey], options: [.skipHiddenVolumes]) ?? [])
                .filter { (try? $0.resourceValues(forKeys: [.volumeIsInternalKey]).volumeIsInternal) == false }
            DispatchQueue.main.async { self.drives = d }
        }
    }
    func ejectAll() { for d in drives { try? NSWorkspace.shared.unmountAndEjectDevice(at: d) }; refreshDrives() }
}

var kbTapRef: CFMachPort?
// swallows every keyboard/mouse event while the keyboard lock is on
func kbSwallow(_ p: CGEventTapProxy, _ t: CGEventType, _ e: CGEvent, _ u: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    if t == .tapDisabledByTimeout || t == .tapDisabledByUserInput { if let tap = kbTapRef { CGEvent.tapEnable(tap: tap, enable: true) }; return nil }
    return nil
}

// MARK: - Style
enum Theme {
    static var nothing = false, glow = true, idx = 0
    static let names = ["Purple", "Blue", "Green", "Orange", "Pink", "Red"]
    static let palette: [Color] = [Color(red: 0.55, green: 0.5, blue: 1), Color(red: 0.35, green: 0.65, blue: 1), Color(red: 0.3, green: 0.85, blue: 0.55),
                                   Color(red: 1, green: 0.6, blue: 0.25), Color(red: 1, green: 0.45, blue: 0.7), Color(red: 0.95, green: 0.25, blue: 0.25)]
    static let nothingRed = Color(red: 0.84, green: 0.1, blue: 0.13)   // D71921
    static var tint: Color { nothing ? nothingRed : palette[idx] }
    static var selBg: Color { nothing ? .white : glowOn ? tint.opacity(0.3) : Color.white.opacity(0.14) }
    static var selFg: Color { nothing ? .black : .white }
    static var main: Color { nothing ? .white : palette[idx] }   // brand color for rings, bars and checks; Nothing stays monochrome
    static var glowOn: Bool { glow && !nothing }
}
enum DotFont {
    static let rows: [Character: [String]] = {
        let raw = """
        A 01110 10001 10001 11111 10001 10001 10001
        B 11110 10001 10001 11110 10001 10001 11110
        C 01110 10001 10000 10000 10000 10001 01110
        D 11110 10001 10001 10001 10001 10001 11110
        E 11111 10000 10000 11110 10000 10000 11111
        F 11111 10000 10000 11110 10000 10000 10000
        G 01110 10001 10000 10111 10001 10001 01111
        H 10001 10001 10001 11111 10001 10001 10001
        I 01110 00100 00100 00100 00100 00100 01110
        J 00111 00010 00010 00010 00010 10010 01100
        K 10001 10010 10100 11000 10100 10010 10001
        L 10000 10000 10000 10000 10000 10000 11111
        M 10001 11011 10101 10101 10001 10001 10001
        N 10001 11001 10101 10011 10001 10001 10001
        O 01110 10001 10001 10001 10001 10001 01110
        P 11110 10001 10001 11110 10000 10000 10000
        Q 01110 10001 10001 10001 10101 10010 01101
        R 11110 10001 10001 11110 10100 10010 10001
        S 01111 10000 10000 01110 00001 00001 11110
        T 11111 00100 00100 00100 00100 00100 00100
        U 10001 10001 10001 10001 10001 10001 01110
        V 10001 10001 10001 10001 10001 01010 00100
        W 10001 10001 10001 10101 10101 11011 10001
        X 10001 10001 01010 00100 01010 10001 10001
        Y 10001 10001 01010 00100 00100 00100 00100
        Z 11111 00001 00010 00100 01000 10000 11111
        0 01110 10001 10011 10101 11001 10001 01110
        1 00100 01100 00100 00100 00100 00100 01110
        2 01110 10001 00001 00010 00100 01000 11111
        3 11110 00001 00001 01110 00001 00001 11110
        4 00010 00110 01010 10010 11111 00010 00010
        5 11111 10000 11110 00001 00001 10001 01110
        6 00110 01000 10000 11110 10001 10001 01110
        7 11111 00001 00010 00100 01000 01000 01000
        8 01110 10001 10001 01110 10001 10001 01110
        9 01110 10001 10001 01111 00001 00010 01100
        : 00000 00100 00100 00000 00100 00100 00000
        . 00000 00000 00000 00000 00000 01100 01100
        - 00000 00000 00000 11111 00000 00000 00000
        / 00001 00001 00010 00100 01000 10000 10000
        % 11001 11010 00010 00100 01000 01011 10011
        """
        var d: [Character: [String]] = [" ": Array(repeating: "00000", count: 7)]
        for line in raw.split(separator: "\n") { let p = line.split(separator: " ").map(String.init); if p.count == 8, let c = p[0].first { d[c] = Array(p[1...]) } }
        return d
    }()
}
/// Text drawn as round dots (5x7 matrix per character), the Nothing-style display type.
struct DotText: View {
    let text: String; var dot: CGFloat = 1.8; var color: Color = .white
    var body: some View {
        let chars = Array(text.uppercased())
        Canvas { ctx, _ in
            for (ci, ch) in chars.enumerated() {
                guard let rows = DotFont.rows[ch] ?? DotFont.rows[" "] else { continue }
                for (r, row) in rows.enumerated() { for (c, bit) in row.enumerated() where bit == "1" {
                    let x = CGFloat(ci * 6 + c) * dot, y = CGFloat(r) * dot
                    ctx.fill(Path(ellipseIn: CGRect(x: x + dot * 0.12, y: y + dot * 0.12, width: dot * 0.76, height: dot * 0.76)), with: .color(color)) } }
            }
        }.frame(width: max(CGFloat(chars.count * 6 - 1), 1) * dot, height: 7 * dot)
    }
}
/// Circular-masked dot panel (Glyph Matrix). mode 0 idle, 1 working sweep, 2 done check, 3 needs you, 4 music bars.
struct GlyphMatrix: View {
    var mode = 0; var n = 9
    var body: some View {
        TimelineView(.animation(minimumInterval: 0.06)) { tl in
            let t = tl.date.timeIntervalSinceReferenceDate
            Canvas { ctx, size in
                let pitch = min(size.width, size.height) / CGFloat(n), c = CGFloat(n - 1) / 2
                for r in 0..<n { for q in 0..<n {
                    let dx = CGFloat(q) - c, dy = CGFloat(r) - c, dist = (dx * dx + dy * dy).squareRoot()
                    guard dist <= c + 0.35 else { continue }
                    var a = 0.12; var col = Color.white
                    switch mode {
                    case 1:
                        let ang = atan2(Double(dy), Double(dx)), d = (ang - t * 3.2).truncatingRemainder(dividingBy: 2 * .pi)
                        let k = (d < 0 ? d + 2 * .pi : d) / (2 * .pi); a = 0.12 + 0.88 * pow(1 - k, 3) * (dist > 0.6 ? 1 : 0.3)
                    case 2:
                        let u = Double(q) / Double(n - 1), v = Double(r) / Double(n - 1)
                        let onCheck = (u < 0.42 ? abs(v - (0.5 + (u - 0.18) * 1.1)) < 0.1 && u > 0.15 : abs(v - (0.72 - (u - 0.42) * 1.2)) < 0.1)
                        a = onCheck ? 1 : 0.1
                    case 3:
                        col = Theme.nothingRed
                        let mid = abs(Double(q) - Double(c)) < 0.6, pulse = 0.55 + 0.45 * sin(t * 5)
                        a = mid && (r >= 1 && r <= n - 4) ? pulse : mid && r == n - 2 ? pulse : 0.1
                    case 4:
                        let h = 0.25 + 0.75 * abs(sin(t * (2.6 + Double(q % 4) * 1.1) + Double(q)))
                        a = Double(n - 1 - r) / Double(n - 1) <= h ? 0.95 : 0.1
                    default:
                        a = 0.1 + 0.25 * max(0, sin(t * 1.4 - Double(dist) * 0.9))
                    }
                    let d = pitch * 0.62
                    ctx.fill(Path(ellipseIn: CGRect(x: CGFloat(q) * pitch + (pitch - d) / 2, y: CGFloat(r) * pitch + (pitch - d) / 2, width: d, height: d)), with: .color(col.opacity(a)))
                } }
            }
        }
    }
}
struct DotGrid: View {
    var body: some View {
        Canvas { ctx, size in
            for x in stride(from: 6.0, to: size.width, by: 12) { for y in stride(from: 6.0, to: size.height, by: 12) {
                ctx.fill(Path(ellipseIn: CGRect(x: x - 0.8, y: y - 0.8, width: 1.6, height: 1.6)), with: .color(.white.opacity(0.07))) } }
        }
    }
}
extension Color {
    static let card = Color.white.opacity(0.06)
    static let dim = Color.white.opacity(0.5)
    static let accent = Color(red: 0.95, green: 0.6, blue: 0.2)
}
extension Color {
    init?(hex: String) {
        let h = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#")); guard h.count == 6, let n = UInt32(h, radix: 16) else { return nil }
        self.init(red: Double(n >> 16 & 255) / 255, green: Double(n >> 8 & 255) / 255, blue: Double(n & 255) / 255)
    }
}
struct CameraPreview: NSViewRepresentable {
    let session: AVCaptureSession
    func makeNSView(context: Context) -> NSView {
        let v = NSView(); v.wantsLayer = true
        let l = AVCaptureVideoPreviewLayer(session: session); l.videoGravity = .resizeAspectFill; l.frame = v.bounds
        l.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]; v.layer?.addSublayer(l); return v
    }
    func updateNSView(_ v: NSView, context: Context) {}
}
struct Card<C: View>: View {
    @ViewBuilder var content: C
    var body: some View {
        let r: CGFloat = Theme.nothing ? 16 : 12
        content.padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.nothing ? Color.white.opacity(0.03) : Color.card, in: RoundedRectangle(cornerRadius: r))
        .overlay(RoundedRectangle(cornerRadius: r).stroke(Theme.nothing ? Color.white.opacity(0.22) : Theme.glowOn ? Theme.tint.opacity(0.22) : Color.white.opacity(0.08)))
        .shadow(color: Theme.glowOn ? Theme.tint.opacity(0.10) : .clear, radius: 8) }
}
struct PillButton: View {
    let label: String; var primary = false; let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(label).font(.system(size: 12, weight: .medium, design: Theme.nothing ? .monospaced : .default)).padding(.horizontal, 12).padding(.vertical, 5)
                .background(primary ? Color.white : Theme.nothing ? Color.clear : Color.white.opacity(0.1), in: RoundedRectangle(cornerRadius: Theme.nothing ? 12 : 7))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.nothing && !primary ? Color.white.opacity(0.4) : .clear))
                .foregroundStyle(primary ? .black : .white)
        }.buttonStyle(.plain)
    }
}

struct EqualizerBars: View {
    var body: some View {
        if Theme.nothing { GlyphMatrix(mode: 4, n: 9).frame(width: 22, height: 22) } else { bars }
    }
    var bars: some View {
        TimelineView(.animation(minimumInterval: 0.08)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            HStack(alignment: .bottom, spacing: 2) {
                ForEach(0..<4, id: \.self) { i in
                    RoundedRectangle(cornerRadius: 1).fill(Theme.tint)
                        .frame(width: 2.5, height: 4 + 9 * CGFloat(abs(sin(t * (3.1 + Double(i) * 1.3) + Double(i) * 1.7))))
                }
            }.frame(height: 14, alignment: .bottom)
        }
    }
}
struct PixelGlyph: View {   // mode 0: busy shimmer, 1: checkmark, 2: attention
    let mode: Int; var color: Color = Theme.tint
    static let check: Set<Int> = [2 * 5 + 0, 3 * 5 + 1, 2 * 5 + 2, 1 * 5 + 3, 0 * 5 + 4]
    var body: some View {
        if Theme.nothing { GlyphMatrix(mode: mode == 0 ? 1 : mode == 1 ? 2 : 3, n: 9).frame(width: 22, height: 22) } else { pixelBody }
    }
    var pixelBody: some View {
        TimelineView(.periodic(from: .now, by: 0.18)) { tl in
            let tick = Int(tl.date.timeIntervalSinceReferenceDate / 0.18)
            let n = mode == 0 ? 4 : 5
            VStack(spacing: 1.5) { ForEach(0..<n, id: \.self) { r in HStack(spacing: 1.5) { ForEach(0..<n, id: \.self) { c in
                let on = mode == 0 ? abs(sin(Double(r * 7 + c * 13 + tick * 5))) > 0.45 : mode == 1 ? Self.check.contains(r * 5 + c) : (c == 2 && r != 3 && (r < 3 ? true : false)) || (c == 2 && r == 4) ? (tick % 4 < 3) : false
                Rectangle().fill(mode == 2 ? Color.orange : color).frame(width: 3, height: 3).opacity(on ? 1 : 0.15)
            } } } }
        }
    }
}
struct PanelShape: Shape {
    var r: CGFloat = 30
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: .zero); p.addLine(to: CGPoint(x: rect.maxX, y: 0))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - r))
        p.addQuadCurve(to: CGPoint(x: rect.maxX - r, y: rect.maxY), control: CGPoint(x: rect.maxX, y: rect.maxY))
        p.addLine(to: CGPoint(x: r, y: rect.maxY))
        p.addQuadCurve(to: CGPoint(x: 0, y: rect.maxY - r), control: CGPoint(x: 0, y: rect.maxY))
        p.closeSubpath(); return p
    }
}

let tabs: [(name: String, icon: String)] = [
    ("Home", "house"), ("Media", "waveform"), ("Files", "tray"), ("Clipboard", "doc.on.clipboard"),
    ("Tools", "timer"), ("This Mac", "laptopcomputer"), ("Home Assistant", "lightbulb"), ("Code", "chevron.left.forwardslash.chevron.right")]

// MARK: - Views
struct RootView: View {
    @ObservedObject var m: Model
    let notchW: CGFloat, notchH: CGFloat
    static let W: CGFloat = 640
    var body: some View {
        VStack(spacing: 14) {
            ZStack(alignment: .top) {
                PanelShape().fill(.black)
                    .overlay(panelFx)
                    .overlay(PanelShape().stroke(panelStroke, lineWidth: 1))
                    .shadow(color: Theme.glowOn && m.open ? Theme.tint.opacity(0.3) : .clear, radius: 14)
                if !m.open && sideOn { sideOverlay }
                if m.open {
                    VStack(spacing: 8) {
                        header
                        Group {
                            if m.showSettings { settingsView } else {
                            switch m.tab {
                            case 0: home
                            case 1: music
                            case 2: files
                            case 3: clipboard
                            case 4: tools
                            case 5: macPane
                            case 6: ha
                            default: code
                            } }
                        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    }.padding(.horizontal, 20).padding(.top, 10).padding(.bottom, 16).transition(.opacity)
                }
            }
            .frame(width: m.open ? Self.W : notchW + (sideOn ? 2 * Self.side : 0), height: m.open ? panelH : notchH)
            if m.open { tabBar.transition(.opacity.combined(with: .move(edge: .top))) }
            else if let p = m.perm { permView(p).transition(.opacity.combined(with: .move(edge: .top))) }
            else if let t = m.toast { toastView(t).contentShape(Rectangle()).onTapGesture { if t.1.contains("Timer") || t.1.contains("Break") || t.1.contains("focus") || t.2 == "Reminder" { m.toast = nil } else { m.jumpClaude() } }.transition(.opacity.combined(with: .move(edge: .top))) }
        }
        .foregroundStyle(.white)
        .tint(Theme.nothing ? Color.white : nil)
        .frame(width: 700, height: 420, alignment: .top)
        .animation(.spring(response: 0.38, dampingFraction: 0.82), value: m.open)
        .animation(.spring(response: 0.38, dampingFraction: 0.82), value: sideOn)
        .animation(.easeOut(duration: 0.25), value: m.toast?.1)
        .animation(.easeOut(duration: 0.25), value: m.perm?.id)
    }
    static let side: CGFloat = 62
    var working: Bool { m.sessions.contains(where: \.working) }
    var timerShown: Bool { m.timerRunning }
    static let musicSites = ["music.youtube", "spotify", "soundcloud", "bandcamp", "music.apple", "tidal", "deezer", "pandora", "qobuz", "last.fm"]
    // the notch equalizer and Home player priority follow music only, not streams or videos
    var audioOn: Bool { (m.playing && !m.isBrowser) || m.sources.contains { sc in !sc.paused && !sc.muted && Self.musicSites.contains { sc.site.contains($0) } } }
    var sideOn: Bool { working || m.needsYou || m.agentDone || timerShown || m.awake || audioOn }
    func clock(_ s: Int) -> String { String(format: "%d:%02d", max(s, 0) / 60, max(s, 0) % 60) }
    var sideOverlay: some View {
        HStack {
            Group {
                if m.needsYou { PixelGlyph(mode: 2) } else if working { PixelGlyph(mode: 0) } else if m.agentDone { PixelGlyph(mode: 1) } else { Color.clear }
            }.frame(width: Self.side, alignment: .center)
            Spacer()
            Group {
                if timerShown { if Theme.nothing { DotText(text: clock(m.timerMode == 1 ? m.swElapsed : m.timerLeft), dot: 1.5) } else { Text(clock(m.timerMode == 1 ? m.swElapsed : m.timerLeft)).font(.system(size: 11, weight: .bold, design: .monospaced)) } }
                else if m.awake { Image(systemName: "cup.and.saucer").font(.system(size: 11)) }
                else if audioOn { EqualizerBars() }
                else { Color.clear }
            }.frame(width: Self.side, alignment: .center)
        }.frame(height: notchH)
    }
    func permView(_ p: Model.Perm) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                PixelGlyph(mode: 2, color: .orange).frame(width: 22, height: 22)
                Text("\(p.folder.isEmpty ? "Agent" : p.folder) wants to use \(p.tool)").font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Spacer()
            }
            Text(p.detail).font(.system(size: 11, design: .monospaced)).foregroundStyle(Color.dim).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
            HStack { Spacer(); PillButton(label: "Deny") { m.answerPerm(false) }; PillButton(label: "Allow", primary: true) { m.answerPerm(true) } }
        }.padding(14).frame(width: 420).background(.black, in: RoundedRectangle(cornerRadius: 18)).overlay(RoundedRectangle(cornerRadius: 18).stroke(.white.opacity(0.1)))
    }
    func toastView(_ t: (String, String, String)) -> some View {
        HStack(spacing: 14) {
            Image(systemName: t.0).font(.system(size: 16)).foregroundStyle(Theme.tint).frame(width: 40, height: 40).background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 2) { Text(t.1).font(.system(size: 13, weight: .semibold)); if !t.2.isEmpty { Text(t.2).font(.system(size: 11)).foregroundStyle(Color.dim).lineLimit(1) } }
            Spacer()
        }.padding(12).frame(width: 420).background(.black, in: RoundedRectangle(cornerRadius: 18)).overlay(RoundedRectangle(cornerRadius: 18).stroke(.white.opacity(0.1)))
    }
    var panelH: CGFloat { if m.showSettings { return 345 }; if m.tab == 4 && (m.sub == 3 || m.sub == 5) || m.tab == 5 || m.tab == 7 { return 330 }; if m.tab == 1 && m.sources.count + (showNative ? 1 : 0) > 2 { return 330 }; if m.tab == 0 && !m.alerts.isEmpty { return min(330 + CGFloat(m.alerts.count - 1) * 48, 400) }; return m.tab == 0 && (m.sessions.contains(where: \.working) || (m.timerRunning && m.timerMode != 1)) ? 330 : 250 }
    var panelStroke: Color { m.open ? (Theme.nothing ? .white.opacity(0.25) : Theme.glowOn ? Theme.tint.opacity(0.4) : .white.opacity(0.1)) : .white.opacity(0.3) }
    @ViewBuilder var panelFx: some View {
        if m.open && Theme.glowOn { RadialGradient(colors: [Theme.tint.opacity(0.2), .clear], center: .bottom, startRadius: 0, endRadius: 320).clipShape(PanelShape()).allowsHitTesting(false) }
        else if m.open && Theme.nothing { DotGrid().clipShape(PanelShape()).allowsHitTesting(false) }
    }
    @ViewBuilder func cap(_ t: String) -> some View {
        if Theme.nothing { DotText(text: t, dot: 1.3, color: .white.opacity(0.6)) } else { Text(t).font(.system(size: 11)).foregroundStyle(Color.dim) }
    }
    var settingsView: some View {
        VStack(spacing: 8) {
            Color.clear.frame(height: 0).onAppear { m.haLoadURL() }
            Card { HStack(spacing: 8) {
                cap("Weather")
                Text(m.cityName.isEmpty ? "Not set" : m.cityName).font(.system(size: 13, weight: .semibold)).lineLimit(1); Spacer()
                if !m.cityMsg.isEmpty { Text(m.cityMsg).font(.system(size: 11)).foregroundStyle(Color.dim) }
                TextField("Search a city", text: $m.cityInput).textFieldStyle(.plain).font(.system(size: 12)).padding(6).background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 7)).frame(width: 170).onSubmit { m.setCity(m.cityInput) }
                PillButton(label: "Set") { m.setCity(m.cityInput) }
            } }
            Card { HStack(spacing: 10) {
                cap("Sounds")
                Toggle("", isOn: $m.soundOn).toggleStyle(.switch).labelsHidden()
                Image(systemName: "speaker.fill").font(.system(size: 11)).foregroundStyle(Color.dim)
                Slider(value: $m.soundVol, in: 0.1...1).disabled(!m.soundOn)
                PillButton(label: "Test") { m.play("soft-timer") }
            } }
            Card { VStack(alignment: .leading, spacing: 8) {
                HStack { cap("Style"); seg(["Glow", "Nothing"], m.styleMode) { m.styleMode = $0 }.frame(width: 200); Spacer()
                    if m.styleMode == 0 { Text("Glow").font(.system(size: 11)).foregroundStyle(Color.dim); Toggle("", isOn: $m.glowOn).toggleStyle(.switch).labelsHidden() } }
                HStack(spacing: 10) {
                    cap("Accent")
                    if m.styleMode == 1 { Text("Nothing style uses red").font(.system(size: 11)).foregroundStyle(Color.dim) }
                    else { ForEach(0..<Theme.palette.count, id: \.self) { i in
                        Circle().fill(Theme.palette[i]).frame(width: 18, height: 18)
                            .overlay(Circle().stroke(.white, lineWidth: m.accentIdx == i ? 2 : 0).padding(-3))
                            .contentShape(Circle()).onTapGesture { m.accentIdx = i } } }
                    Spacer()
                }
            } }
            Card { VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    cap("Home Assistant")
                    TextField("http://homeassistant.local:8123", text: $m.haURLInput).textFieldStyle(.plain).font(.system(size: 12)).padding(6).background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 7))
                    SecureField(m.haStored ? "Token saved in Keychain" : "Access token", text: $m.haTokenInput).textFieldStyle(.plain).font(.system(size: 12)).padding(6).background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 7)).frame(width: 170)
                    PillButton(label: "Save") { m.haSave() }
                }
                if !m.haMsg.isEmpty { Text(m.haMsg).font(.system(size: 11)).foregroundStyle(Color.dim) }
            } }
            HStack { Spacer(); PillButton(label: "Quit MyNotch") { NSApp.terminate(nil) } }
            Spacer(minLength: 0)
        }
    }
    var header: some View {
        HStack {
            if Theme.nothing { DotText(text: Date.now.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)), dot: 1.7, color: .white.opacity(0.75)) }
            else { Text(Date.now, format: .dateTime.weekday(.wide).day().month(.wide)).font(.system(size: 12)).foregroundStyle(Color.dim) }
            Spacer()
            Image(systemName: "gearshape").foregroundStyle(m.showSettings ? .white : Color.dim).padding(.horizontal, 8).contentShape(Rectangle()).onTapGesture { m.showSettings.toggle() }
            Image(systemName: "xmark").foregroundStyle(Color.dim).onTapGesture { m.open = false }
        }.font(.system(size: 12))
    }
    var tabBar: some View {
        HStack(spacing: 4) {
            ForEach(Array(tabs.enumerated()), id: \.offset) { i, t in
                HStack(spacing: 6) {
                    Image(systemName: t.icon)
                    if m.tab == i { if Theme.nothing { DotText(text: t.name == "Home Assistant" ? "HA" : t.name, dot: 1.6, color: .black) } else { Text(t.name).font(.system(size: 12, weight: .semibold)) } }
                }
                .foregroundStyle(m.tab == i ? (Theme.nothing ? Color.black : .white) : Color.dim)
                .padding(.horizontal, m.tab == i ? 14 : 10).padding(.vertical, 7)
                .background(m.tab == i ? (Theme.nothing ? Color.white : Theme.glowOn ? Theme.tint.opacity(0.3) : Color.white.opacity(0.14)) : .clear, in: Capsule())
                .shadow(color: m.tab == i && Theme.glowOn ? Theme.tint.opacity(0.5) : .clear, radius: 6)
                .contentShape(Capsule())
                .onTapGesture { withAnimation(.easeOut(duration: 0.15)) { m.tab = i; m.showSettings = false }; m.pollSlow() }
            }
        }.padding(5).background(.black, in: Capsule()).overlay(Capsule().stroke(.white.opacity(0.12)))
    }

    var nowItems: [(String, String, String)] {
        var r: [(String, String, String)] = []
        let w = m.sessions.filter(\.working)
        if !w.isEmpty { r.append(("agent", "\(w.count) agent\(w.count == 1 ? "" : "s") working", w.map(\.name).joined(separator: " · "))) }
        if m.timerRunning && m.timerMode != 1 { r.append(("timer", "Timer running", fmt(m.timerLeft))) }
        return r
    }
    var home: some View {
        VStack(spacing: 8) {
            if !m.alerts.isEmpty {
                Card { VStack(alignment: .leading, spacing: 8) {
                    Label("Now · \(m.alerts.count) alert\(m.alerts.count == 1 ? "" : "s")", systemImage: "bell").font(.system(size: 11)).foregroundStyle(Color.dim)
                    ForEach(m.alerts) { a in
                        HStack(spacing: 10) {
                            Image(systemName: a.icon).font(.system(size: 14)).foregroundStyle(a.kind == "attention" ? Color.orange : Theme.tint).frame(width: 36, height: 36).background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 9))
                            VStack(alignment: .leading, spacing: 1) { Text(a.title).font(.system(size: 12, weight: .semibold)).lineLimit(1); Text(a.sub).font(.system(size: 10)).foregroundStyle(Color.dim).lineLimit(1) }
                            Spacer()
                            if a.kind == "attention" { PillButton(label: "Open Claude") { m.jumpClaude() } }
                            PillButton(label: "Dismiss") { m.alerts.removeAll { $0.id == a.id } }
                        }
                    }
                } }
            }
            if audioOn { homeMain }
            if !nowItems.isEmpty {
                VStack(spacing: 0) {
                    HStack(spacing: 8) {
                        Image(systemName: "bell").font(.system(size: 11)); Text("Now").font(.system(size: 12))
                        Text("\(nowItems.count) running").font(.system(size: 12)).foregroundStyle(Color.dim); Spacer()
                    }.foregroundStyle(Color.dim).padding(.horizontal, 14).padding(.vertical, 9)
                    ForEach(Array(nowItems.enumerated()), id: \.offset) { _, it in
                        Divider().overlay(Color.white.opacity(0.08))
                        HStack(spacing: 12) {
                            Group { if it.0 == "agent" { PixelGlyph(mode: 0, color: Color(red: 0.4, green: 0.85, blue: 0.5)) } else { Image(systemName: it.0).font(.system(size: 14)) } }
                                .frame(width: 36, height: 36).background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 9))
                            VStack(alignment: .leading, spacing: 1) { Text(it.1).font(.system(size: 13)); Text(it.2).font(.system(size: 11)).foregroundStyle(Color.dim).lineLimit(1) }
                            Spacer()
                            if it.0 == "agent" { Text("Agents").font(.system(size: 12)).foregroundStyle(Color.dim) }
                        }.padding(.horizontal, 14).padding(.vertical, 9).contentShape(Rectangle()).onTapGesture { m.tab = it.0 == "timer" ? 4 : 7 }
                    }
                }.background(Color.card, in: RoundedRectangle(cornerRadius: 14)).overlay(RoundedRectangle(cornerRadius: 14).stroke(.white.opacity(0.08)))
            }
            if !audioOn { homeMain }
        }.onAppear { m.refreshSessions() }
    }
    var homeMain: some View {
        let hm = m.mainSource
        let hTitle = hm?.title ?? m.title, hApp = hm?.site ?? m.musicApp
        let hArt: NSImage? = hm != nil ? m.arts[hm!.art] : m.artwork
        let hPlaying = hm.map { !$0.paused } ?? m.playing
        let hDur = hm?.dur ?? m.duration
        func ctl(_ c: String) { if let hm { m.srcCmd(hm, c) } else { m.media(c) } }
        return HStack(spacing: 10) {
            Card {
                HStack(spacing: 14) {
                    if Theme.nothing { GlyphMatrix(mode: hPlaying ? 4 : 0, n: 17).frame(width: 100, height: 100) } else { ZStack {
                        Circle().fill(RadialGradient(colors: [Color(white: 0.12), .black], center: .center, startRadius: 5, endRadius: 80))
                        ForEach([48, 58, 68, 78], id: \.self) { d in Circle().stroke(.white.opacity(0.06), lineWidth: 1).frame(width: CGFloat(d), height: CGFloat(d)) }
                        Group { if let a = hArt { Image(nsImage: a).resizable().scaledToFill() } else { Theme.main } }
                            .frame(width: 44, height: 44).clipShape(Circle())
                    }.frame(width: 100, height: 100) }
                    VStack(alignment: .leading, spacing: 4) {
                        Text(hTitle.isEmpty ? "Nothing playing" : hTitle).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                        Text(hApp).font(.system(size: 11)).foregroundStyle(Color.dim)
                        Spacer(minLength: 0)
                        TimelineView(.periodic(from: .now, by: 1)) { _ in
                            let e = min(hDur, (hm?.cur ?? m.elapsed) + (hPlaying ? Date().timeIntervalSince(hm?.stamp ?? m.npStamp) : 0))
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(alignment: .firstTextBaseline, spacing: 4) {
                                    if Theme.nothing { DotText(text: mmss(e), dot: 3.2) } else { Text(mmss(e)).font(.system(size: 22, weight: .semibold, design: .monospaced)) }
                                    if hDur > 0 { Text("of \(mmss(hDur))").font(.system(size: 10)).foregroundStyle(Color.dim) } }
                                ProgressView(value: hDur > 0 ? e : 0, total: max(hDur, 1)).tint(.white).scaleEffect(y: 0.6)
                            }
                        }
                        HStack(spacing: 8) {
                            Button { ctl("previous track") } label: { Image(systemName: "backward.fill").frame(width: 28, height: 24).background(Color.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 6)) }
                            Button { ctl("next track") } label: { Image(systemName: "forward.fill").frame(width: 28, height: 24).background(Color.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 6)) }
                            Spacer()
                            Button { ctl("playpause") } label: { Image(systemName: hPlaying ? "pause.fill" : "play.fill").frame(width: 34, height: 34).background(Color.white.opacity(0.85), in: Circle()).foregroundStyle(.black) }
                        }.buttonStyle(.plain).font(.system(size: 11))
                    }
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            VStack(spacing: 8) {
                homeTile("tray", "Files", m.shelf.isEmpty ? "Drop files on the notch" : "\(m.shelf.count) held") { m.tab = 2 }
                homeTile("doc.on.clipboard", m.clips.first.map { String($0.preview.replacingOccurrences(of: "\n", with: " ").prefix(22)) } ?? "Clipboard", "Last copied") { m.tab = 3 }
                Card { HStack(spacing: 10) {
                    ZStack { Circle().stroke(.white.opacity(0.12), lineWidth: 3)
                        Circle().trim(from: 0, to: m.diskTotal > 0 ? 1 - m.diskFree / m.diskTotal : 0).stroke(Theme.nothing ? Color.white : Theme.tint, style: StrokeStyle(lineWidth: 3, lineCap: .round)).rotationEffect(.degrees(-90))
                        Text("\(Int(m.diskFree))").font(.system(size: 11, weight: .semibold)) }.frame(width: 34, height: 34)
                    VStack(alignment: .leading) { Text("This Mac").font(.system(size: 12, weight: .semibold)); Text("\(Int(m.diskFree)) GB free").font(.system(size: 10)).foregroundStyle(Color.dim) }
                }.contentShape(Rectangle()).onTapGesture { m.tab = 5 } }
            }.frame(width: 190)
        }
    }
    func homeTile(_ icon: String, _ t: String, _ sub: String, _ act: @escaping () -> Void) -> some View {
        Card { HStack(spacing: 10) {
            Image(systemName: icon).frame(width: 30, height: 30).background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading) { Text(t).font(.system(size: 12, weight: .semibold)).lineLimit(1); Text(sub).font(.system(size: 10)).foregroundStyle(Color.dim).lineLimit(1) }
        }.contentShape(Rectangle()).onTapGesture(perform: act) }
    }
    func mmss(_ t: Double) -> String { let s = Int(t); return String(format: "%d:%02d", s / 60, s % 60) }
    var code: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 2) {
                ForEach(Array([("Sessions", m.codeSessions.count), ("Servers", m.servers.count), ("Pull requests", m.prs.count), ("Today", -1)].enumerated()), id: \.offset) { i, t in
                    HStack(spacing: 4) { Text(t.0); if t.1 >= 0 && !(i == 2 && m.prState != 2) { Text("\(t.1)").foregroundStyle(Color.dim) } }
                        .font(.system(size: 11, weight: .medium)).padding(.horizontal, 10).padding(.vertical, 5)
                        .background(m.codeSub == i ? Theme.selBg : .clear, in: RoundedRectangle(cornerRadius: Theme.nothing ? 12 : 7))
                        .foregroundStyle(m.codeSub == i ? Theme.selFg : Color.dim).contentShape(Rectangle()).onTapGesture { m.codeSub = i; codeLoad(i) }
                }
            }.padding(3).background(Color.card, in: RoundedRectangle(cornerRadius: 9))
            ScrollView { Group {
                switch m.codeSub {
                case 0: codeSessionsView
                case 1: codeServers
                case 2: codePRs
                default: codeToday
                }
            }.frame(maxWidth: .infinity, alignment: .topLeading) }
        }
        .onAppear { codeLoad(m.codeSub); m.loadServers() }
    }
    func codeLoad(_ i: Int) {
        switch i { case 0: m.loadCodeSessions(); case 1: m.loadServers(); case 2: if m.prState == 0 { m.loadPRs() }; case 3: m.loadToday(); m.loadCodeSessions(); default: break }
    }
    var codeSessionsView: some View {
        VStack(spacing: 0) {
            if m.codeSessions.isEmpty { Text("No Claude Code sessions in the last 24 hours").font(.system(size: 12)).foregroundStyle(Color.dim).padding(.top, 16) }
            ForEach(m.codeSessions) { s in
                HStack(alignment: .top, spacing: 12) {
                    Group { if s.working { PixelGlyph(mode: 0, color: Color(red: 0.4, green: 0.85, blue: 0.5)) } else { PixelGlyph(mode: 1) } }.frame(width: 28, height: 28)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(s.title.isEmpty ? s.name : "\(s.name) · \(s.title)").font(.system(size: 13, weight: .semibold)).lineLimit(1)
                        if !s.last.isEmpty { Text("You: \(s.last)").font(.system(size: 11)).foregroundStyle(Color.dim).lineLimit(1) }
                        HStack(spacing: 6) {
                            Text(s.working ? "Running" : "Finished").font(.system(size: 11)).foregroundStyle(s.working ? Color(red: 0.35, green: 0.6, blue: 1) : Theme.main)
                            if s.working && !s.tool.isEmpty { Text(s.tool).font(.system(size: 11, design: .monospaced)).foregroundStyle(Color.dim).lineLimit(1) }
                        }
                    }
                    Spacer()
                    Text(s.working ? "now" : ago(s.age)).font(.system(size: 11)).foregroundStyle(Color.dim)
                }.padding(.vertical, 9)
                Divider().overlay(Color.white.opacity(0.06))
            }
        }
    }
    var codeServers: some View {
        VStack(spacing: 0) {
            if m.servers.count > 1 { HStack { Spacer(); PillButton(label: "Stop all (\(m.servers.count))") { m.stopAllServers() } }.padding(.bottom, 6) }
            if m.servers.isEmpty { Text("No dev servers listening").font(.system(size: 12)).foregroundStyle(Color.dim).padding(.top, 16) }
            ForEach(m.servers) { s in
                HStack(spacing: 14) {
                    Text(":\(s.port)").font(.system(size: 13, weight: .semibold, design: .monospaced)).frame(width: 70, alignment: .leading)
                    VStack(alignment: .leading, spacing: 2) { Text(s.label).font(.system(size: 12, weight: .semibold, design: .monospaced)).lineLimit(1); Text(s.sub).font(.system(size: 10)).foregroundStyle(Color.dim) }
                    Spacer()
                    Button("Open") { NSWorkspace.shared.open(URL(string: "http://localhost:\(s.port)")!) }.buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(Color.dim)
                    PillButton(label: "Stop") { m.stopServer(s) }
                }.padding(.vertical, 8)
                Divider().overlay(Color.white.opacity(0.06))
            }
        }
    }
    var codePRs: some View {
        VStack(spacing: 0) {
            if m.prState == 1 { Text("Loading…").font(.system(size: 12)).foregroundStyle(Color.dim).padding(.top, 16) }
            else if m.prState == 3 { Card { HStack { VStack(alignment: .leading) { Text("Connect GitHub").font(.system(size: 13, weight: .semibold)); Text("Needs the GitHub CLI signed in: run gh auth login in Terminal").font(.system(size: 11)).foregroundStyle(Color.dim) }; Spacer() } } }
            else if m.prs.isEmpty { Text("No open pull requests from you").font(.system(size: 12)).foregroundStyle(Color.dim).padding(.top, 16) }
            ForEach(Array(m.prs.enumerated()), id: \.offset) { _, p in
                HStack { VStack(alignment: .leading, spacing: 2) { Text(p.0).font(.system(size: 12, weight: .semibold)).lineLimit(1); Text(p.1).font(.system(size: 10)).foregroundStyle(Color.dim) }
                    Spacer(); PillButton(label: "Open") { if let u = URL(string: p.2) { NSWorkspace.shared.open(u) } } }.padding(.vertical, 8)
                Divider().overlay(Color.white.opacity(0.06))
            }
        }
    }
    var codeToday: some View {
        VStack(spacing: 8) {
            HStack(spacing: 0) {
                ForEach([("\(m.codeSessions.filter { $0.age < Date().timeIntervalSince(Calendar.current.startOfDay(for: Date())) }.count)", "sessions"), ("\(m.todayFiles)", "files changed")], id: \.1) { v, l in
                    VStack(alignment: .leading, spacing: 4) { Text(v).font(.system(size: 26, weight: .bold)); Text(l).font(.system(size: 11)).foregroundStyle(Color.dim) }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 14)
                    Divider().overlay(Color.white.opacity(0.08))
                }
                VStack(alignment: .leading, spacing: 4) { Text("–").font(.system(size: 26, weight: .bold)); Text("of 5-hour window").font(.system(size: 11)).foregroundStyle(Color.dim) }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 14)
            }.padding(.vertical, 10).background(Color.card, in: RoundedRectangle(cornerRadius: 12)).overlay(RoundedRectangle(cornerRadius: 12).stroke(.white.opacity(0.08)))
            Card { VStack(alignment: .leading, spacing: 5) {
                ForEach(Array(m.todayList.enumerated()), id: \.offset) { _, t in Text("· \(t.0): \(t.1) file\(t.1 == 1 ? "" : "s") changed").font(.system(size: 12)) }
                if m.todayList.isEmpty { Text("No sessions today yet").font(.system(size: 12)).foregroundStyle(Color.dim) }
                HStack(spacing: 14) { Label("On this Mac", systemImage: "shield"); Label("Usage limits aren't available here", systemImage: "info.circle") }.font(.system(size: 10)).foregroundStyle(Color.dim).padding(.top, 4)
            } }
        }
    }
    func ago(_ s: TimeInterval) -> String { s < 60 ? "now" : s < 3600 ? "\(Int(s / 60))m" : "\(Int(s / 3600))h" }
    // Media tab: everything that makes sound — the system now-playing app plus every browser tab with audio
    var showNative: Bool { !m.title.isEmpty && !m.isBrowser }
    var music: some View {
        let srcs = m.sources.sorted { ($0.paused ? 1 : 0, $0.id) < ($1.paused ? 1 : 0, $1.id) }
        return ScrollView {
            VStack(spacing: 8) {
                if showNative { nativeRow }
                ForEach(srcs) { sourceRow($0) }
                if !showNative && srcs.isEmpty {
                    Card { VStack(alignment: .leading, spacing: 4) {
                        Label("Nothing playing", systemImage: "waveform").font(.system(size: 13, weight: .semibold))
                        if m.tabVolErr { Text("Turn on Brave › View › Developer › Allow JavaScript from Apple Events").font(.system(size: 11)).foregroundStyle(.orange) }
                        else { Text("Play audio in any app or browser tab and it shows up here").font(.system(size: 11)).foregroundStyle(Color.dim) }
                    } }
                }
            }
        }
    }
    var nativeRow: some View {
        Card { HStack(spacing: 12) {
            Group { if let a = m.artwork { Image(nsImage: a).resizable().scaledToFill() } else { Color.white.opacity(0.08).overlay(Image(systemName: "music.note").foregroundStyle(Color.dim)) } }
                .frame(width: 44, height: 44).clipShape(RoundedRectangle(cornerRadius: 8))
            Button { m.media("previous track") } label: { Image(systemName: "backward.fill").font(.system(size: 10)).foregroundStyle(Color.dim) }.buttonStyle(.plain)
            Button { m.media("playpause") } label: { Image(systemName: m.playing ? "pause.fill" : "play.fill").frame(width: 30, height: 30).background(Color.white.opacity(0.1), in: Circle()) }.buttonStyle(.plain)
            Button { m.media("next track") } label: { Image(systemName: "forward.fill").font(.system(size: 10)).foregroundStyle(Color.dim) }.buttonStyle(.plain)
            VStack(alignment: .leading, spacing: 2) {
                Text(m.title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                Text(m.artist.isEmpty ? m.musicApp : "\(m.artist) · \(m.musicApp)").font(.system(size: 10)).foregroundStyle(Color.dim).lineLimit(1)
            }
            Spacer(minLength: 4)
            if m.volumeOK {
                Image(systemName: "speaker.wave.2").foregroundStyle(Color.dim).frame(width: 18)
                Slider(value: Binding(get: { m.volume }, set: { m.volume = $0; m.setVolume($0) }), in: 0...100).frame(width: 120)
            } else { Text("Output has fixed volume").font(.system(size: 10)).foregroundStyle(Color.dim) }
        } }
    }
    func sourceRow(_ sc: Model.Src) -> some View {
        Card { HStack(spacing: 12) {
            Group { if let a = m.arts[sc.art] { Image(nsImage: a).resizable().scaledToFill() } else { Color.white.opacity(0.08).overlay(Image(systemName: "waveform").foregroundStyle(Color.dim)) } }
                .frame(width: 44, height: 44).clipShape(RoundedRectangle(cornerRadius: 8))
            Button { m.srcCmd(sc, "previous track") } label: { Image(systemName: "backward.fill").font(.system(size: 10)).foregroundStyle(Color.dim) }.buttonStyle(.plain)
            Button { m.srcToggle(sc) } label: { Image(systemName: sc.paused ? "play.fill" : "pause.fill").frame(width: 30, height: 30).background(Color.white.opacity(0.1), in: Circle()) }.buttonStyle(.plain)
            Button { m.srcCmd(sc, "next track") } label: { Image(systemName: "forward.fill").font(.system(size: 10)).foregroundStyle(Color.dim) }.buttonStyle(.plain)
            VStack(alignment: .leading, spacing: 2) {
                Text(sc.title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                Text(sc.artist.isEmpty ? sc.site : "\(sc.artist) · \(sc.site)").font(.system(size: 10)).foregroundStyle(Color.dim).lineLimit(1)
            }
            Spacer(minLength: 4)
            Button { m.srcMute(sc) } label: { Image(systemName: sc.muted ? "speaker.slash.fill" : "speaker.wave.2").foregroundStyle(Color.dim).frame(width: 18) }.buttonStyle(.plain)
            Slider(value: Binding(get: { sc.volume }, set: { m.srcVolume(sc, $0) }), in: 0...100).frame(width: 120)
        } }
        .opacity(sc.paused ? 0.7 : 1)
    }
    var files: some View {
        Group { m.shelf.isEmpty ? AnyView(filesEmpty) : AnyView(filesHeld) }
            .contentShape(Rectangle())
            .onDrop(of: ["public.file-url", "public.image"], isTargeted: nil) { m.addDropped($0) }
    }
    var filesEmpty: some View {
        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 14).fill(Color.white.opacity(0.03)).overlay(RoundedRectangle(cornerRadius: 14).stroke(.white.opacity(0.08)))
                VStack(spacing: 5) { Spacer().frame(height: 22); ForEach(0..<4, id: \.self) { _ in Circle().fill(.white.opacity(0.25)).frame(width: 3, height: 3) } }.frame(maxHeight: .infinity, alignment: .top)
                UnevenRoundedRectangle(bottomLeadingRadius: 8, bottomTrailingRadius: 8).fill(.black).overlay(UnevenRoundedRectangle(bottomLeadingRadius: 8, bottomTrailingRadius: 8).stroke(.white.opacity(0.2)))
                    .frame(width: 64, height: 14).frame(maxHeight: .infinity, alignment: .top)
                RoundedRectangle(cornerRadius: 8).fill(Color(white: 0.9)).frame(width: 70, height: 56).overlay(Text("PDF").font(.system(size: 9, weight: .bold)).foregroundStyle(.black).padding(4).background(.white, in: RoundedRectangle(cornerRadius: 3)), alignment: .bottomLeading)
                    .rotationEffect(.degrees(-6)).offset(x: -42, y: 28)
                RoundedRectangle(cornerRadius: 8).fill(Color(white: 0.16)).frame(width: 66, height: 52).overlay(Circle().fill(Color.accent).frame(width: 12)).offset(x: 6, y: 18)
                RoundedRectangle(cornerRadius: 8).fill(LinearGradient(colors: [.purple.opacity(0.7), .black], startPoint: .top, endPoint: .bottom)).frame(width: 66, height: 46)
                    .overlay(Text("0:42").font(.system(size: 9)).padding(4), alignment: .bottomTrailing).rotationEffect(.degrees(6)).offset(x: 52, y: 30)
            }.frame(width: 190).clipped()
            VStack(alignment: .leading, spacing: 8) {
                Text("Drop files on the notch").font(.system(size: 15, weight: .semibold))
                Text("They wait here until you drag them out").font(.system(size: 11)).foregroundStyle(Color.dim)
                Spacer(minLength: 2)
                fileRow("tray", "Hold", "Keep it here for later")
                fileRow("airplayaudio", "AirDrop", "To someone nearby")
                fileRow("envelope", "Send", "Mail or Messages")
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(10).background(Color.card.opacity(0.6), in: RoundedRectangle(cornerRadius: 14)).overlay(RoundedRectangle(cornerRadius: 14).stroke(.white.opacity(0.08)))
    }
    func thumb(_ u: URL) -> NSImage {
        if ["png", "jpg", "jpeg", "gif", "heic", "webp", "tiff", "bmp", "pdf"].contains(u.pathExtension.lowercased()), let i = NSImage(contentsOf: u) { return i }
        return NSWorkspace.shared.icon(forFile: u.path)
    }
    func fileRow(_ icon: String, _ t: String, _ sub: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).frame(width: 28, height: 28).background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 7))
            Text(t).font(.system(size: 12, weight: .semibold)).frame(width: 60, alignment: .leading)
            Text(sub).font(.system(size: 11)).foregroundStyle(Color.dim)
        }
    }
    var filesHeld: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Held on the shelf · \(m.shelf.count)").font(.system(size: 13, weight: .semibold))
                    Spacer()
                    PillButton(label: "AirDrop") { m.share(.sendViaAirDrop) }
                    PillButton(label: "Mail") { m.share(.composeEmail) }
                    PillButton(label: "Messages") { m.share(.composeMessage) }
                    PillButton(label: "Clear") { m.shelf = [] }
                }
                ScrollView(.horizontal) {
                    HStack(spacing: 12) {
                        ForEach(m.shelf, id: \.self) { u in
                            VStack(spacing: 4) {
                                Image(nsImage: thumb(u)).resizable().scaledToFill().frame(width: 52, height: 52).clipShape(RoundedRectangle(cornerRadius: 8))
                                Text(u.lastPathComponent).font(.system(size: 10)).lineLimit(1).frame(width: 78)
                            }.onTapGesture { NSWorkspace.shared.activateFileViewerSelecting([u]) }
                             .onDrag { NSItemProvider(object: u as NSURL) }
                             .contextMenu { Button("Remove") { m.shelf.removeAll { $0 == u } } }
                        }
                        Text("Drop more here").font(.system(size: 11)).foregroundStyle(Color.dim).frame(width: 90)
                    }
                }.frame(maxHeight: .infinity)
            }.frame(maxHeight: .infinity, alignment: .topLeading)
        }
    }
    var clipboard: some View {
        let items = m.clips.filter { c in
            (m.clipFilter == nil || c.kind == m.clipFilter) && (m.search.isEmpty || c.preview.localizedCaseInsensitiveContains(m.search)) }
        return VStack(spacing: 8) {
            HStack(spacing: 10) {
                HStack { Image(systemName: "magnifyingglass").foregroundStyle(Color.dim)
                    TextField("Search what you copied", text: $m.search).textFieldStyle(.plain).font(.system(size: 12)) }
                    .padding(8).background(Color.card, in: RoundedRectangle(cornerRadius: 9))
                HStack(spacing: 2) {
                    chip("All", m.clipFilter == nil) { m.clipFilter = nil }
                    ForEach(Model.ClipKind.allCases, id: \.self) { k in chip(k.rawValue, m.clipFilter == k) { m.clipFilter = k } }
                }.padding(3).background(Color.card, in: RoundedRectangle(cornerRadius: 9))
                Button("Clear") { m.clips = [] }.buttonStyle(.plain).font(.system(size: 12, weight: .medium)).foregroundStyle(Color.dim)
            }
            ScrollView {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                    ForEach(items) { c in clipCard(c) }
                }
                if items.isEmpty { Text(m.clips.isEmpty ? "Copy something — kept in memory only" : "Nothing matches").font(.system(size: 12)).foregroundStyle(Color.dim).padding(.top, 24) }
            }
            HStack(spacing: 5) { Image(systemName: "lock").font(.system(size: 9)); Text("Password managers skipped").font(.system(size: 10)) }
                .foregroundStyle(Color.dim).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
    func chip(_ t: String, _ on: Bool, _ act: @escaping () -> Void) -> some View {
        Text(t).font(.system(size: 11, weight: .medium)).padding(.horizontal, 9).padding(.vertical, 5)
            .background(on ? Theme.selBg : .clear, in: RoundedRectangle(cornerRadius: Theme.nothing ? 12 : 7))
            .foregroundStyle(on ? Theme.selFg : Color.dim).contentShape(Rectangle()).onTapGesture(perform: act)
    }
    func clipCard(_ c: Model.Clip) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Group {
                switch c.kind {
                case .image: if let i = c.image { Image(nsImage: i).resizable().scaledToFill().frame(height: 52).clipShape(RoundedRectangle(cornerRadius: 6)) }
                case .file: HStack { Image(nsImage: NSWorkspace.shared.icon(forFile: c.file?.path ?? "")).resizable().frame(width: 28, height: 28); Text(c.text).font(.system(size: 12)).lineLimit(2) }
                case .link: HStack(spacing: 6) { Image(systemName: "globe").foregroundStyle(Color.dim)
                    VStack(alignment: .leading) { Text(URL(string: c.text.trimmingCharacters(in: .whitespacesAndNewlines))?.host ?? c.text).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                        Text(URL(string: c.text.trimmingCharacters(in: .whitespacesAndNewlines))?.path ?? "").font(.system(size: 10)).foregroundStyle(Color.dim).lineLimit(1) } }
                default: Text(c.text).font(.system(size: 12)).lineLimit(3)
                }
            }.frame(maxWidth: .infinity, minHeight: 34, alignment: .topLeading)
            HStack { Text(c.app).lineLimit(1); Spacer(); TimelineView(.periodic(from: .now, by: 20)) { _ in Text(ago(Date().timeIntervalSince(c.date))) } }
                .font(.system(size: 10)).foregroundStyle(Color.dim)
        }
        .padding(10).background(Color.card, in: RoundedRectangle(cornerRadius: 11)).overlay(RoundedRectangle(cornerRadius: 11).stroke(.white.opacity(0.07)))
        .contentShape(Rectangle()).onTapGesture { m.recopy(c) }
        .contextMenu { Button("Remove") { m.clips.removeAll { $0.id == c.id } } }
    }
    var tools: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 2) {
                ForEach(Array(["Today", "Timers", "Quick tools", "Capture", "Launch", "System"].enumerated()), id: \.offset) { i, n in
                    Text(n).font(.system(size: 11, weight: .medium)).padding(.horizontal, 10).padding(.vertical, 5)
                        .background(m.sub == i ? Theme.selBg : .clear, in: RoundedRectangle(cornerRadius: Theme.nothing ? 12 : 7))
                        .foregroundStyle(m.sub == i ? Theme.selFg : Color.dim).contentShape(Rectangle()).onTapGesture { m.sub = i }
                }
            }.padding(3).background(Color.card, in: RoundedRectangle(cornerRadius: 9))
            Group {
                switch m.sub {
                case 0: today
                case 1: timers
                case 2: quickTools
                case 3: capturePane
                case 4: launchPane
                default: systemPane
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
    func seg(_ items: [String], _ sel: Int, _ act: @escaping (Int) -> Void) -> some View {
        HStack(spacing: 2) {
            ForEach(Array(items.enumerated()), id: \.offset) { i, n in
                Text(n).font(.system(size: 11, weight: .medium)).frame(maxWidth: .infinity).padding(.vertical, 5)
                    .background(sel == i ? Theme.selBg : .clear, in: RoundedRectangle(cornerRadius: Theme.nothing ? 12 : 7))
                    .foregroundStyle(sel == i ? Theme.selFg : Color.dim).contentShape(Rectangle()).onTapGesture { act(i) }
            }
        }.padding(2).background(Color.card, in: RoundedRectangle(cornerRadius: 9))
    }
    var today: some View {
        HStack(spacing: 10) {
            Card { VStack(alignment: .leading, spacing: 8) {
                Label(m.cityName.isEmpty ? "Set a city in Settings" : m.cityName, systemImage: "cloud").font(.system(size: 11)).foregroundStyle(Color.dim)
                HStack(alignment: .firstTextBaseline) { Text(m.temp.isEmpty ? "—" : m.temp).font(.system(size: 20, weight: .semibold)); Text(m.feels).font(.system(size: 11)).foregroundStyle(Color.dim) }
                HStack { ForEach(Array(m.hourly.enumerated()), id: \.offset) { _, h in
                    VStack(spacing: 4) { Text(h.0).font(.system(size: 10)).foregroundStyle(Color.dim); Image(systemName: h.1).font(.system(size: 11)); Text(h.2).font(.system(size: 11)) }.frame(maxWidth: .infinity) } }
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading) }
            Card { VStack(alignment: .leading, spacing: 6) {
                HStack { Text("Reminders today").font(.system(size: 11)).foregroundStyle(Color.dim); Spacer(); Text("\(m.reminders.count) left").font(.system(size: 11)).foregroundStyle(Color.dim) }
                if m.reminders.isEmpty { Label("Nothing due today", systemImage: "circle.dashed").font(.system(size: 12)).foregroundStyle(Color.dim) }
                ForEach(m.reminders.prefix(4), id: \.self) { r in Label(r, systemImage: "circle").font(.system(size: 12)).lineLimit(1) }
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading) }
        }.fixedSize(horizontal: false, vertical: true)
    }
    // MARK: timers
    func parseTime(_ t: String) -> Int? {
        let t = t.trimmingCharacters(in: .whitespaces)
        if t.contains(":") { let p = t.split(separator: ":", omittingEmptySubsequences: false).map { Int($0) }
            if p.count == 2, let mm = p[0] ?? 0 as Int?, let ss = p[1] ?? 0 as Int? { return mm * 60 + ss }; return nil }
        return Int(t).map { $0 * 60 }
    }
    func commitTime() { m.editingTime = false; m.setSecs = max(1, min(m.setSecs, 5999 * 60)); m.timeText = fmt(m.setSecs) }
    var dialFrac: Double {
        if m.timerMode == 1 { return Double(m.swElapsed % 60) / 60 }
        if m.timerMode == 2 { return m.timerRunning ? Double(m.timerLeft) / Double((m.pomoBreak ? 5 : 25) * 60) : 1 }
        return m.timerRunning ? Double(m.timerLeft) / Double(max(m.setSecs, 1)) : min(Double(m.setSecs) / 3600, 1)
    }
    var dialText: String {
        if m.timerMode == 1 { return fmt(m.swElapsed) }
        if m.timerMode == 2 { return fmt(m.timerRunning ? m.timerLeft : 25 * 60) }
        return fmt(m.timerRunning ? m.timerLeft : m.setSecs)
    }
    var timers: some View {
        Card {
            HStack(spacing: 18) {
                ZStack {
                    Circle().stroke(Color.white.opacity(0.07), lineWidth: 10)
                    Circle().trim(from: 0, to: dialFrac).stroke(Theme.main, style: StrokeStyle(lineWidth: 10, lineCap: .round)).rotationEffect(.degrees(-90))
                    VStack(spacing: 2) {
                        if m.timerMode == 0 && !m.timerRunning {
                            TextField("", text: $m.timeText).textFieldStyle(.plain).font(.system(size: 26, weight: .semibold)).monospacedDigit()
                                .multilineTextAlignment(.center).frame(width: 90)
                                .onSubmit { commitTime() }
                                .onChange(of: m.timeText) { _, t in
                                    if let v = parseTime(t), v >= 1, v != m.setSecs { m.editingTime = true; m.setSecs = min(v, 5999 * 60) } }
                        } else { Text(dialText).font(.system(size: 26, weight: .semibold)).monospacedDigit() }
                        Text(m.timerMode == 0 && !m.timerRunning ? "Type or drag" : m.timerMode == 2 ? (m.pomoBreak ? "Break" : "Focus") : "").font(.system(size: 10)).foregroundStyle(Color.dim)
                    }
                }
                .frame(width: 130, height: 130)
                .contentShape(Circle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                    guard m.timerMode == 0, !m.timerRunning else { return }
                    let dx = v.location.x - 65, dy = v.location.y - 65
                    var a = atan2(dx, -dy); if a < 0 { a += 2 * .pi }
                    m.editingTime = false; m.setMin = max(1, Int((a / (2 * .pi) * 60).rounded()))
                })
                VStack(alignment: .leading, spacing: 10) {
                    seg(["Countdown", "Stopwatch", "Pomodoro"], m.timerMode) { if !m.timerRunning { m.timerMode = $0 } }.frame(width: 270)
                    if m.timerMode == 0 {
                        Text("Or pick one").font(.system(size: 11)).foregroundStyle(Color.dim)
                        HStack { ForEach([1, 5, 10, 25, 45], id: \.self) { n in
                            Text("\(n) min").font(.system(size: 11)).padding(.horizontal, 9).padding(.vertical, 6)
                                .background(m.setSecs == n * 60 ? Color.white.opacity(0.16) : Color.card, in: RoundedRectangle(cornerRadius: 7))
                                .onTapGesture { if !m.timerRunning { m.editingTime = false; m.setSecs = n * 60 } } } }
                    }
                    Spacer(minLength: 0)
                    HStack {
                        if m.timerMode != 1 { Text("Ends at \((Date().addingTimeInterval(Double(m.timerRunning ? m.timerLeft : (m.timerMode == 2 ? 1500 : m.setSecs)))).formatted(date: .omitted, time: .shortened))").font(.system(size: 11)).foregroundStyle(Color.dim) }
                        Spacer()
                        Button { m.timerRunning ? m.stopTimer() : m.startTimer() } label: {
                            Label(m.timerRunning ? "Stop" : "Start", systemImage: m.timerRunning ? "stop.fill" : "play.fill").font(.system(size: 12, weight: .semibold))
                                .padding(.horizontal, 22).padding(.vertical, 8).background(Color.white.opacity(0.9), in: RoundedRectangle(cornerRadius: 9)).foregroundStyle(.black)
                        }.buttonStyle(.plain)
                    }
                }
            }
        }
    }
    // MARK: quick tools
    var quickTools: some View {
        HStack(spacing: 8) {
            Card { VStack(alignment: .leading, spacing: 8) {
                Label("Colour picker", systemImage: "eyedropper").font(.system(size: 11)).foregroundStyle(Color.dim)
                HStack(spacing: 8) {
                    RoundedRectangle(cornerRadius: 8).fill(m.colors.first.flatMap { Color(hex: $0) } ?? Color.white.opacity(0.05)).frame(width: 34, height: 34)
                    VStack(alignment: .leading) { Text(m.colors.first ?? "No colour yet").font(.system(size: 13, weight: .semibold)); Text("Its HEX is copied for you").font(.system(size: 10)).foregroundStyle(Color.dim) }
                }
                HStack(spacing: 4) { ForEach(0..<6, id: \.self) { i in
                    RoundedRectangle(cornerRadius: 4).fill(i < m.colors.count ? (Color(hex: m.colors[i]) ?? .gray) : Color.white.opacity(0.06)).frame(height: 16)
                        .onTapGesture { if i < m.colors.count { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(m.colors[i], forType: .string) } } } }
                Spacer(minLength: 0)
                PillButton(label: "Pick from screen") { m.pickColor() }.frame(maxWidth: .infinity)
            } }
            Card { VStack(alignment: .leading, spacing: 8) {
                Label("Mirror", systemImage: "camera").font(.system(size: 11)).foregroundStyle(Color.dim)
                ZStack {
                    RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.05))
                    if m.cameraOn { CameraPreview(session: m.session).clipShape(RoundedRectangle(cornerRadius: 8)) }
                    else { VStack { Image(systemName: "camera").font(.title3); Text("Camera is off").font(.system(size: 11)) }.foregroundStyle(Color.dim) }
                }.frame(maxHeight: .infinity)
                PillButton(label: m.cameraOn ? "Turn off" : "Check how I look") { m.toggleCamera() }.frame(maxWidth: .infinity)
            } }
            Card { VStack(alignment: .leading, spacing: 6) {
                HStack { Label("Stay awake", systemImage: "cup.and.heat.waves").font(.system(size: 11)).foregroundStyle(Color.dim); Spacer()
                    Toggle("", isOn: Binding(get: { m.awake }, set: { $0 ? m.setAwake(nil) : m.toggleAwake() })).toggleStyle(.switch).labelsHidden().scaleEffect(0.75) }
                Text(m.awake ? "On" : "Off").font(.system(size: 14, weight: .semibold))
                Text(m.awake ? m.awakeLabel : "Sleeps on its usual schedule").font(.system(size: 10)).foregroundStyle(Color.dim)
                Spacer(minLength: 0)
                HStack(spacing: 4) { ForEach([("30m", 1800), ("1h", 3600), ("2h", 7200)], id: \.0) { l, secs in
                    Text(l).font(.system(size: 10)).frame(maxWidth: .infinity).padding(.vertical, 6).background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 6)).onTapGesture { m.setAwake(secs) } }
                    Text("∞").font(.system(size: 12)).frame(maxWidth: .infinity).padding(.vertical, 5).background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 6)).onTapGesture { m.setAwake(nil) } }
            } }.frame(width: 150)
        }
    }
    // MARK: capture
    var capturePane: some View {
        HStack(spacing: 8) {
            Card { VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) { ForEach(Array([("viewfinder", "Area"), ("macwindow", "Window"), ("display", "Screen")].enumerated()), id: \.offset) { i, it in
                    VStack(spacing: 4) { Image(systemName: it.0); Text(it.1).font(.system(size: 10)) }.frame(maxWidth: .infinity).padding(.vertical, 8)
                        .background(m.capMode == i ? Color.white.opacity(0.12) : Color.clear, in: RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(.white.opacity(m.capMode == i ? 0.3 : 0.06))).onTapGesture { m.capMode = i } } }
                HStack { Label("Timer", systemImage: "clock").font(.system(size: 10)).foregroundStyle(Color.dim).frame(width: 62, alignment: .leading)
                    seg(["Off", "3s", "10s"], [0, 3, 10].firstIndex(of: m.capTimer) ?? 0) { m.capTimer = [0, 3, 10][$0] } }
                HStack { Label("Save to", systemImage: "arrow.down.to.line").font(.system(size: 10)).foregroundStyle(Color.dim).frame(width: 62, alignment: .leading)
                    seg(["Copy", "Shelf", "Desktop"], m.capSave) { m.capSave = $0 } }
                HStack { Label("Keys", systemImage: "keyboard").font(.system(size: 10)).foregroundStyle(Color.dim).frame(width: 62, alignment: .leading)
                    PillButton(label: "Set up shortcuts…") { m.openSettings("Keyboard-Settings") } }
                Spacer(minLength: 0)
                HStack {
                    Button { m.capture() } label: { Label("Capture", systemImage: "viewfinder").font(.system(size: 12, weight: .semibold)).frame(maxWidth: .infinity).padding(.vertical, 8).background(Color.white.opacity(0.9), in: RoundedRectangle(cornerRadius: 9)).foregroundStyle(.black) }.buttonStyle(.plain)
                    Button { m.toggleRecord() } label: { Image(systemName: m.recording ? "stop.fill" : "record.circle").foregroundStyle(.red).frame(width: 34, height: 32).background(Color.red.opacity(0.18), in: RoundedRectangle(cornerRadius: 9)) }.buttonStyle(.plain)
                    Button { m.openSettings("Sound-Settings") } label: { Image(systemName: "speaker.wave.2").frame(width: 34, height: 32).background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 9)) }.buttonStyle(.plain).help("Sound input settings")
                }
            } }.frame(width: 250)
            Card {
                if m.captures.isEmpty {
                    VStack(spacing: 6) { Image(systemName: "viewfinder").font(.title3); Text("No captures yet").font(.system(size: 12))
                        Text("macOS asks for Screen Recording the first time you capture or record").font(.system(size: 10)).multilineTextAlignment(.center) }
                        .foregroundStyle(Color.dim).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView { LazyVGrid(columns: [GridItem(.adaptive(minimum: 90), spacing: 8)], spacing: 8) {
                        ForEach(m.captures, id: \.self) { u in
                            Group { if let i = NSImage(contentsOf: u), u.pathExtension != "mov" { Image(nsImage: i).resizable().scaledToFill() } else { Color.white.opacity(0.08).overlay(Image(systemName: "film")) } }
                                .frame(height: 60).clipShape(RoundedRectangle(cornerRadius: 7))
                                .onTapGesture { NSWorkspace.shared.activateFileViewerSelecting([u]) }.onDrag { NSItemProvider(object: u as NSURL) }
                        } } }
                }
            }
        }
    }
    // MARK: launch
    var launchPane: some View {
        HStack(spacing: 8) {
            Card { VStack(alignment: .leading, spacing: 8) {
                Text("Favourite apps").font(.system(size: 11)).foregroundStyle(Color.dim)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 3), spacing: 10) {
                    ForEach(0..<6, id: \.self) { i in
                        if i < m.favApps.count {
                            let path = m.favApps[i]
                            VStack(spacing: 3) { Image(nsImage: NSWorkspace.shared.icon(forFile: path)).resizable().frame(width: 34, height: 34)
                                Text(URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent).font(.system(size: 10)).lineLimit(1) }
                                .frame(maxWidth: .infinity).onTapGesture { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }
                                .contextMenu { Button("Remove") { m.removeFav(path) } }
                        } else {
                            VStack(spacing: 3) { Image(systemName: "plus").frame(width: 34, height: 34).overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [3])).foregroundStyle(Color.dim))
                                Text("Add").font(.system(size: 10)).foregroundStyle(Color.dim) }
                                .frame(maxWidth: .infinity).contentShape(Rectangle()).onTapGesture { m.addFav() }
                        }
                    }
                }
                Spacer(minLength: 0)
            } }
            Card { VStack(alignment: .leading, spacing: 10) {
                Text("Snap the front window").font(.system(size: 11)).foregroundStyle(Color.dim)
                HStack(spacing: 8) {
                    ForEach([("Left half", "left", "rectangle.lefthalf.filled"), ("Right half", "right", "rectangle.righthalf.filled"), ("Full", "full", "rectangle.fill")], id: \.1) { t, k, ic in
                        VStack(spacing: 6) { Image(systemName: ic).font(.title3); Text(t).font(.system(size: 10)) }
                            .frame(maxWidth: .infinity).padding(.vertical, 12).background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 9)).onTapGesture { m.snap(k) } }
                }
                Text("Needs Accessibility permission the first time").font(.system(size: 10)).foregroundStyle(Color.dim)
                Spacer(minLength: 0)
            } }
        }
    }
    // MARK: system
    var systemPane: some View {
        Card { VStack(spacing: 0) {
            sysRow("moon.circle", "Focus", "Opens Focus settings") { PillButton(label: "Open Focus settings") { m.openSettings("Focus-Settings") } }.padding(.bottom, 8)
            Divider().overlay(Color.white.opacity(0.08))
            sysRow("speaker.wave.2", "Volume and brightness", "Opens Sound and Displays settings") {
                PillButton(label: "Sound") { m.openSettings("Sound-Settings") }; PillButton(label: "Displays") { m.openSettings("Displays-Settings") } }.padding(.vertical, 8)
            Divider().overlay(Color.white.opacity(0.08))
            HStack {
                Image(systemName: "moon").frame(width: 30, height: 30).background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                VStack(alignment: .leading) { Text("Appearance and screen").font(.system(size: 12, weight: .semibold)); Text("Dark mode, lock, settings").font(.system(size: 10)).foregroundStyle(Color.dim) }
                Spacer()
                PillButton(label: "Dark mode") { m.run("/usr/bin/osascript", ["-e", "tell app \"System Events\" to tell appearance preferences to set dark mode to not dark mode"]) }
                PillButton(label: "Lock") { m.run("/usr/bin/pmset", ["displaysleepnow"]) }
                PillButton(label: "Settings") { m.run("/usr/bin/open", ["-a", "System Settings"]) }
            }.padding(.vertical, 8)
            Divider().overlay(Color.white.opacity(0.08))
            HStack {
                Image(systemName: "externaldrive").frame(width: 30, height: 30).background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                VStack(alignment: .leading) { Text("External drives").font(.system(size: 12, weight: .semibold))
                    Text(m.drives.isEmpty ? "None connected" : m.drives.map(\.lastPathComponent).joined(separator: " · ")).font(.system(size: 10)).foregroundStyle(Color.dim).lineLimit(1) }
                Spacer()
                if !m.drives.isEmpty { PillButton(label: "Eject all", primary: true) { m.ejectAll() } }
            }.padding(.top, 8)
        } }.onAppear { m.refreshDrives() }
    }
    func sysRow<T: View>(_ icon: String, _ t: String, _ sub: String, @ViewBuilder _ trailing: () -> T) -> some View {
        HStack {
            Image(systemName: icon).frame(width: 30, height: 30).background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading) { Text(t).font(.system(size: 12, weight: .semibold)); Text(sub).font(.system(size: 10)).foregroundStyle(Color.dim) }
            Spacer(); trailing()
        }
    }
    var ha: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                if !m.haError.isEmpty { Text(m.haError).font(.system(size: 11)).foregroundStyle(.orange) }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 8) {
                    ForEach(m.haLights) { l in
                        Button { m.haToggle(l) } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                Image(systemName: l.on ? "lightbulb.fill" : "lightbulb").foregroundStyle(l.on ? Color.accent : Color.dim)
                                Text(l.name).font(.system(size: 11)).lineLimit(1)
                            }.frame(maxWidth: .infinity, alignment: .leading).padding(10)
                             .background(l.on ? Color.accent.opacity(0.18) : Color.card, in: RoundedRectangle(cornerRadius: 10))
                        }.buttonStyle(.plain)
                    }
                }
                if !m.haScripts.isEmpty {
                    Text("Scripts").font(.system(size: 11)).foregroundStyle(Color.dim)
                    HStack { ForEach(m.haScripts) { sc in PillButton(label: sc.name) { m.haRun(sc) } } }
                }
            }
        }
        .onAppear { m.refreshHA() }
    }
    var macPane: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 2) {
                ForEach(Array(["Overview", "Clean up", "Apps", "Care tools"].enumerated()), id: \.offset) { i, n in
                    Text(n).font(.system(size: 11, weight: .medium)).padding(.horizontal, 10).padding(.vertical, 5)
                        .background(m.macSub == i ? Theme.selBg : .clear, in: RoundedRectangle(cornerRadius: Theme.nothing ? 12 : 7))
                        .foregroundStyle(m.macSub == i ? Theme.selFg : Color.dim).contentShape(Rectangle())
                        .onTapGesture { m.macSub = i; if i == 2 { m.loadApps() } }
                }
            }.padding(3).background(Color.card, in: RoundedRectangle(cornerRadius: 9))
            Group {
                switch m.macSub {
                case 0: macOverview
                case 1: macClean
                case 2: macApps
                default: macCare
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
    func spark(_ v: [Double], _ color: Color = Theme.main) -> some View {
        GeometryReader { g in
            let mx = max(v.max() ?? 1, 0.001)
            Path { p in
                for (i, y) in v.enumerated() {
                    let pt = CGPoint(x: g.size.width * CGFloat(i) / CGFloat(max(v.count - 1, 1)), y: g.size.height * (1 - CGFloat(y / mx) * 0.9) - 1)
                    i == 0 ? p.move(to: pt) : p.addLine(to: pt)
                }
            }.stroke(Color.white.opacity(0.55), lineWidth: 1)
        }.frame(height: 22)
    }
    var macOverview: some View {
        let used = max(m.diskTotal - m.diskFree, 0), tot = max(m.diskTotal, 1)
        let apps = min(m.appsGB, used), sys = min(m.systemGB, max(used - apps, 0)), other = max(used - apps - sys, 0)
        return VStack(spacing: 8) {
            Card { VStack(alignment: .leading, spacing: 8) {
                HStack { Label("Macintosh HD", systemImage: "laptopcomputer").font(.system(size: 11)).foregroundStyle(Color.dim); Spacer() }
                HStack(alignment: .firstTextBaseline, spacing: 5) { Text("\(Int(m.diskFree))").font(.system(size: 30, weight: .bold)); Text("GB free").font(.system(size: 14)).foregroundStyle(Color.dim); Text("of \(Int(m.diskTotal)) GB").font(.system(size: 11)).foregroundStyle(Color.dim) }
                GeometryReader { g in HStack(spacing: 1) {
                    Rectangle().fill(Theme.main).frame(width: g.size.width * apps / tot)
                    Rectangle().fill(Color.gray).frame(width: g.size.width * other / tot)
                    Rectangle().fill(Color(white: 0.3)).frame(width: g.size.width * sys / tot)
                    Spacer(minLength: 0) }.clipShape(RoundedRectangle(cornerRadius: 3)).background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 3)) }.frame(height: 10)
                HStack(spacing: 14) { legend(Theme.main, "Apps", apps); legend(.gray, "Other", other); legend(Color(white: 0.3), "System", sys) }
            } }
            HStack(spacing: 0) {
                metric("Memory", String(format: "%.1f", m.memUsed), "GB", m.memHist, "of \(Int(m.memTotal.rounded())) GB · pressure \(m.memPressure)", m.memPressure == "high" ? .orange : .green)
                Divider().overlay(Color.white.opacity(0.08))
                metric("CPU", "\(Int(m.cpu))", "%", m.cpuHist, m.throttled ? "Throttling" : "Not throttling", m.throttled ? .orange : .green)
                Divider().overlay(Color.white.opacity(0.08))
                metric("Network", m.netDown < 10 ? String(format: "%.1f", m.netDown) : "\(Int(m.netDown))", "Mbps", m.netHist, String(format: "down · %.1f up", m.netUp), .green)
            }.padding(.vertical, 10).background(Color.card, in: RoundedRectangle(cornerRadius: 12)).overlay(RoundedRectangle(cornerRadius: 12).stroke(.white.opacity(0.08)))
        }
    }
    func legend(_ c: Color, _ n: String, _ gb: Double) -> some View {
        HStack(spacing: 4) { Circle().fill(c).frame(width: 7, height: 7); Text(n).font(.system(size: 10)).foregroundStyle(Color.dim); Text("\(Int(gb))").font(.system(size: 10, weight: .semibold)) }
    }
    func metric(_ t: String, _ v: String, _ u: String, _ h: [Double], _ note: String, _ dot: Color) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline) { Text(t).font(.system(size: 11)).foregroundStyle(Color.dim); Spacer(); Text(v).font(.system(size: 17, weight: .semibold)); Text(u).font(.system(size: 10)).foregroundStyle(Color.dim) }
            spark(h)
            HStack(spacing: 4) { Circle().fill(dot).frame(width: 6, height: 6); Text(note).font(.system(size: 10)).foregroundStyle(Color.dim).lineLimit(1) }
        }.padding(.horizontal, 14)
    }
    var macClean: some View {
        Group {
            if m.scanState == 2 { cleanResults } else { cleanHero }
        }
    }
    var cleanHero: some View {
        VStack(spacing: 10) {
            Card { HStack(spacing: 16) {
                Image(systemName: "sparkles.rectangle.stack").font(.system(size: 44)).foregroundStyle(Theme.main).frame(width: 150)
                VStack(alignment: .leading, spacing: 6) {
                    Text("Find what can go").font(.system(size: 15, weight: .semibold))
                    Text(m.scanState == 1 ? "Scanning…" : "Looks at caches, logs and old downloads").font(.system(size: 11)).foregroundStyle(Color.dim)
                    HStack(spacing: 14) { Label("Never touches Documents", systemImage: "lock"); Label("Undo for 30 days", systemImage: "arrow.uturn.backward") }.font(.system(size: 10)).foregroundStyle(Color.dim)
                }
                Spacer()
                Button { m.scan() } label: { Text(m.scanState == 1 ? "Scanning…" : "Scan now").font(.system(size: 12, weight: .semibold)).padding(.horizontal, 16).padding(.vertical, 8).background(Color.white.opacity(0.9), in: RoundedRectangle(cornerRadius: 9)).foregroundStyle(.black) }.buttonStyle(.plain).disabled(m.scanState == 1)
            } }
            HStack { Label("Some places need Full Disk Access", systemImage: "lock").font(.system(size: 11)).foregroundStyle(Color.dim); Spacer()
                Button("Open settings") { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!) }.buttonStyle(.plain).font(.system(size: 11, weight: .medium)) }.padding(.horizontal, 6)
        }
    }
    var cleanResults: some View {
        VStack(spacing: 8) {
            Card { VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 5) { Text("About").font(.system(size: 11)).foregroundStyle(Color.dim); Text(String(format: "%.1f", m.selGB)).font(.system(size: 24, weight: .bold)); Text("GB to remove").font(.system(size: 12)).foregroundStyle(Color.dim)
                    Text(String(format: "of %.1f GB found", m.foundGB)).font(.system(size: 11)).foregroundStyle(Color.dim); Spacer(); Text("Selected").font(.system(size: 11)).foregroundStyle(Color.dim) }
                GeometryReader { g in ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 3).fill(Color.white.opacity(0.06))
                    RoundedRectangle(cornerRadius: 3).fill(Color.orange.opacity(0.8)).frame(width: g.size.width * (m.foundGB > 0 ? m.selGB / m.foundGB : 0)) } }.frame(height: 9)
            } }
            Card { VStack(spacing: 8) {
                ForEach(Array(m.cats.enumerated()), id: \.element.id) { i, c in
                    HStack {
                        if c.id == "sims" { Image(systemName: "terminal").frame(width: 18).foregroundStyle(Color.dim) }
                        else { Image(systemName: c.on ? "checkmark.square.fill" : "square").foregroundStyle(c.on ? Theme.main : Color.dim).frame(width: 18).onTapGesture { m.cats[i].on.toggle() } }
                        Text(c.title).font(.system(size: 12))
                        Spacer()
                        if c.id == "sims" { Text(c.note).font(.system(size: 10)).foregroundStyle(Color.dim).lineLimit(1); PillButton(label: "Copy command") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(c.note, forType: .string) }
                            Text(String(format: "uses about %.0f MB", c.bytes * 1000)).font(.system(size: 10)).foregroundStyle(Color.dim) }
                        else if c.id == "downloads" { Text("\(c.on ? c.urls.count : 0) of \(c.urls.count)").font(.system(size: 11)).foregroundStyle(Color.dim) }
                        else { Text(c.bytes >= 1 ? String(format: "about %.1f GB", c.bytes) : String(format: "about %.1f MB", c.bytes * 1000)).font(.system(size: 11)).foregroundStyle(Color.dim) }
                    }
                }
            } }
            HStack { Spacer(); PillButton(label: "Scan again") { m.scan() }; PillButton(label: "Move to Trash", primary: true) { m.trashSelected() } }
        }
    }
    var macApps: some View {
        VStack(spacing: 6) {
            HStack {
                Text(m.appSel.isEmpty ? "Biggest apps" : "\(m.appSel.count) selected").font(.system(size: 11)).foregroundStyle(Color.dim); Spacer()
                if !m.appSel.isEmpty { Button("Clear") { m.appSel = [] }.buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(Color.dim)
                    PillButton(label: "Uninstall \(m.appSel.count) together", primary: true) { m.uninstall(Array(m.appSel)) } }
            }
            ScrollView { VStack(spacing: 0) {
                if m.appRows.isEmpty { Text("Measuring apps…").font(.system(size: 12)).foregroundStyle(Color.dim).padding(.top, 20) }
                ForEach(m.appRows) { a in
                    HStack(spacing: 10) {
                        Image(systemName: m.appSel.contains(a.id) ? "checkmark.square.fill" : "square").foregroundStyle(m.appSel.contains(a.id) ? Theme.main : Color.dim)
                            .onTapGesture { if m.appSel.contains(a.id) { m.appSel.remove(a.id) } else { m.appSel.insert(a.id) } }
                        Image(nsImage: NSWorkspace.shared.icon(forFile: a.id)).resizable().frame(width: 28, height: 28)
                        VStack(alignment: .leading) { Text(a.name).font(.system(size: 12, weight: .semibold)).lineLimit(1); if !a.used.isEmpty { Text(a.used).font(.system(size: 10)).foregroundStyle(Color.dim) } }.frame(width: 190, alignment: .leading)
                        GeometryReader { g in ZStack(alignment: .leading) { Capsule().fill(Color.white.opacity(0.08)); Capsule().fill(Color.white.opacity(0.55)).frame(width: g.size.width * (a.gb / max(m.appRows.first?.gb ?? 1, 0.01))) } }.frame(height: 4)
                        Text(a.gb >= 1 ? String(format: "%.1f GB", a.gb) : String(format: "%.0f MB", a.gb * 1000)).font(.system(size: 11)).foregroundStyle(Color.dim).frame(width: 60, alignment: .trailing)
                        PillButton(label: "Uninstall") { m.uninstall([a.id]) }
                    }.padding(.vertical, 7).padding(.horizontal, 10)
                    Divider().overlay(Color.white.opacity(0.06))
                }
            } }.background(Color.card, in: RoundedRectangle(cornerRadius: 11)).overlay(RoundedRectangle(cornerRadius: 11).stroke(.white.opacity(0.08)))
        }
    }
    var macCare: some View {
        VStack(spacing: 8) {
            Card { HStack(spacing: 16) {
                RoundedRectangle(cornerRadius: 12).fill(Color.white.opacity(0.04)).overlay(
                    VStack(spacing: 3) { ForEach(0..<5, id: \.self) { _ in HStack(spacing: 3) { ForEach(0..<13, id: \.self) { _ in RoundedRectangle(cornerRadius: 2).fill(Color.white.opacity(0.18)).frame(width: 9, height: 9) } } } })
                    .frame(width: 190, height: 100)
                VStack(alignment: .leading, spacing: 7) {
                    Text("Clean your keyboard").font(.system(size: 14, weight: .semibold))
                    Text("Locks the keys and trackpad so you can wipe them without typing or clicking.").font(.system(size: 11)).foregroundStyle(Color.dim).fixedSize(horizontal: false, vertical: true)
                    HStack { seg(["30s", "1 min", "2 min"], [30, 60, 120].firstIndex(of: m.kbSecs) ?? 1) { m.kbSecs = [30, 60, 120][$0] }.frame(width: 190)
                        Spacer()
                        if AXIsProcessTrusted() { PillButton(label: m.kbLocked ? "Locked · \(m.kbLeft)s" : "Start locking", primary: true) { if !m.kbLocked { m.startKbLock() } } }
                        else { PillButton(label: "Allow Accessibility", primary: true) { m.askAccessibility() } } }
                    HStack { Toggle("", isOn: $m.kbBlack).toggleStyle(.switch).labelsHidden().scaleEffect(0.7); Text("Black screen, shows smudges").font(.system(size: 11)) }
                    Text("Needs Accessibility · never reads your typing · unlocks by itself").font(.system(size: 10)).foregroundStyle(Color.dim)
                }
            } }
            HStack(spacing: 8) {
                Card { HStack(spacing: 12) {
                    ZStack { Circle().trim(from: 0, to: 0.75).stroke(Color.white.opacity(0.1), style: StrokeStyle(lineWidth: 5, lineCap: .round)).rotationEffect(.degrees(135))
                        Circle().trim(from: 0, to: 0.75 * min(m.speedDown / 500, 1)).stroke(Theme.main, style: StrokeStyle(lineWidth: 5, lineCap: .round)).rotationEffect(.degrees(135)) }.frame(width: 44, height: 44)
                    VStack(alignment: .leading) { Text("Internet speed").font(.system(size: 12, weight: .semibold)).lineLimit(1).fixedSize()
                        Text(m.speedRunning ? "Testing…" : m.speedDown > 0 ? String(format: "↓%.0f  ↑%.0f Mbps", m.speedDown, m.speedUp) : "Not tested yet").font(.system(size: 10)).foregroundStyle(Color.dim).lineLimit(1).minimumScaleFactor(0.7) }
                    Spacer(minLength: 4)
                    Button { m.runSpeed() } label: { Label("Run a test", systemImage: "speedometer").font(.system(size: 11, weight: .semibold)).lineLimit(1).fixedSize().padding(.horizontal, 12).padding(.vertical, 7).background(Color.white.opacity(0.9), in: RoundedRectangle(cornerRadius: 8)).foregroundStyle(.black) }.buttonStyle(.plain).disabled(m.speedRunning)
                } }.frame(maxWidth: .infinity).frame(height: 70)
                Card { HStack {
                    VStack(alignment: .leading) { Text("Clean screen").font(.system(size: 12, weight: .semibold)); Text("Hides desktop icons").font(.system(size: 10)).foregroundStyle(Color.dim) }
                    Spacer()
                    Toggle("", isOn: Binding(get: { m.cleanScreen }, set: { m.setCleanScreen($0) })).toggleStyle(.switch).labelsHidden().scaleEffect(0.8)
                } }.frame(maxWidth: .infinity).frame(height: 70)
            }
        }
    }
    func fmt(_ s: Int) -> String { String(format: "%02d:%02d", max(s, 0) / 60, max(s, 0) % 60) }
}

// MARK: - Window
final class Panel: NSPanel { static var allowKey = false; override var canBecomeKey: Bool { Panel.allowKey } }

final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = Model()
    var panel: Panel!
    var statusItem: NSStatusItem!
    // the status menu never rendered on this setup (window stayed off-screen), so the icon opens Settings (which has Quit) instead
    @objc func statusClicked() {
        model.showSettings = true; model.open = true; panel.ignoresMouseEvents = false
        model.holdOpen = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { self.model.holdOpen = false }
    }
    var dragging = false
    var screenFrame = NSRect.zero, notchW: CGFloat = 180, notchH: CGFloat = 24

    // dev aid: `MyNotch --snapshot out.png [--style nothing|glow] [--tab N]` renders the open notch to a PNG and exits
    @MainActor func snapshotAndExit(_ a: [String]) {
        func arg(_ k: String) -> String? { a.firstIndex(of: k).flatMap { $0 + 1 < a.count ? a[$0 + 1] : nil } }
        Model.demo = true
        let m = Model(); m.styleMode = arg("--style") == "nothing" ? 1 : 0; m.open = true; m.tab = Int(arg("--tab") ?? "0") ?? 0
        m.sub = Int(arg("--sub") ?? "0") ?? 0; m.codeSub = Int(arg("--codesub") ?? "0") ?? 0; m.macSub = Int(arg("--macsub") ?? "0") ?? 0
        if arg("--settings") != nil { m.showSettings = true }
        // made-up demo data: nothing here comes from the user's Mac
        let now = Date()
        m.title = "Midnight Drive"; m.artist = "Neon Harbor"; m.playing = true; m.musicApp = "Music"; m.elapsed = 96; m.duration = 214; m.volume = 60
        m.sources = [Model.Src(id: "a", wid: 1, idx: 1, app: "Brave Browser", title: "Late Night Lofi", artist: "Chill Collective", paused: false, volume: 70, muted: false, site: "music.youtube.com", art: "", cur: 61, dur: 188, stamp: now),
                     Model.Src(id: "b", wid: 1, idx: 2, app: "Brave Browser", title: "Live: Speedrun Marathon", artist: "Speedrunners", paused: true, volume: 100, muted: false, site: "twitch.tv", art: "", cur: 0, dur: 0, stamp: now)]
        m.clips = [Model.Clip(kind: .text, text: "Remember to renew the domain before Friday", image: nil, file: nil, app: "Notes", date: now.addingTimeInterval(-40)),
                   Model.Clip(kind: .link, text: "https://example.com/articles/design-systems", image: nil, file: nil, app: "Safari", date: now.addingTimeInterval(-300)),
                   Model.Clip(kind: .text, text: "swift build -c release", image: nil, file: nil, app: "Terminal", date: now.addingTimeInterval(-900)),
                   Model.Clip(kind: .file, text: "Quarterly report.pdf", image: nil, file: URL(fileURLWithPath: "/tmp/Quarterly report.pdf"), app: "Finder", date: now.addingTimeInterval(-2400))]
        m.sessions = [Model.Session(id: "1", name: "website-redesign", age: 5, hooked: true), Model.Session(id: "2", name: "api-server", age: 200, hooked: false)]
        m.codeSessions = [Model.CodeSession(id: "1", name: "website-redesign", title: "Fix the mobile nav menu", last: "Editing Header.tsx", tool: "Edit", age: 4, hooked: true),
                          Model.CodeSession(id: "2", name: "api-server", title: "Add rate limiting", last: "Finished", tool: "Bash", age: 400, hooked: false),
                          Model.CodeSession(id: "3", name: "notes-app", title: "Explain the sync bug", last: "Waiting for you", tool: "Read", age: 900, hooked: false)]
        m.servers = [Model.Server(id: 1, port: 3000, label: "Next.js", sub: "website-redesign", pid: 101), Model.Server(id: 2, port: 8000, label: "Python", sub: "api-server", pid: 102)]
        m.prs = [("Add dark mode toggle", "acme/website", "https://example.com/1"), ("Fix login redirect", "acme/api", "https://example.com/2")]; m.prState = 2
        m.todayFiles = 12; m.todayList = [("Screenshots", 5), ("Documents", 4), ("Downloads", 3)]
        m.haLights = [Model.HAItem(id: "light.a", name: "Living room", on: true), Model.HAItem(id: "light.b", name: "Desk lamp", on: true), Model.HAItem(id: "light.c", name: "Hallway", on: false), Model.HAItem(id: "light.d", name: "Bedroom", on: false)]
        m.haURLInput = "http://homeassistant.local:8123"; m.temp = "58°"; m.cityName = "Springfield"; m.reminders = ["Call the dentist", "Pick up parcel"]
        m.cpu = 18; m.memUsed = 9.4; m.memTotal = 16; m.diskFree = 180; m.diskTotal = 500; m.battery = "82%"
        if arg("--alert") != nil { m.alerts = [Model.Alert(icon: "timer", title: "Timer finished", sub: "Tea", kind: "timer", sid: "")] }
        let win = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: 700, height: 420), styleMask: .borderless, backing: .buffered, defer: false)
        let host = NSHostingView(rootView: RootView(m: m, notchW: 180, notchH: 24).frame(width: 700, height: 420, alignment: .top).background(Color(white: 0.14)))
        win.contentView = host; win.orderFrontRegardless()
        RunLoop.main.run(until: Date().addingTimeInterval(2.5))
        host.layoutSubtreeIfNeeded()
        if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) { host.cacheDisplay(in: host.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: arg("--snapshot") ?? "/tmp/mynotch.png")) }
        exit(0)
    }
    func applicationDidFinishLaunching(_ n: Notification) {
        if CommandLine.arguments.contains("--snapshot") { snapshotAndExit(CommandLine.arguments) }
        NSApp.setActivationPolicy(.accessory)
        let s = NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }) ?? NSScreen.screens[0]
        screenFrame = s.frame
        if s.safeAreaInsets.top > 0 { notchH = s.safeAreaInsets.top }
        if let l = s.auxiliaryTopLeftArea, let r = s.auxiliaryTopRightArea { notchW = r.minX - l.maxX }
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.title = "◖◗"
        statusItem.button?.target = self; statusItem.button?.action = #selector(statusClicked)
        panel = Panel(contentRect: NSRect(x: screenFrame.midX - 350, y: screenFrame.maxY - 420, width: 700, height: 420),
                      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = false
        panel.level = .statusBar   // not above status items, so it never covers menu bar icons
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.contentView = NSHostingView(rootView: RootView(m: model, notchW: notchW, notchH: notchH))
        panel.ignoresMouseEvents = true
        panel.orderFrontRegardless()
        NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDragged, .leftMouseUp]) { [weak self] e in self?.dragging = e.type == .leftMouseDragged }
        Timer.scheduledTimer(withTimeInterval: 0.08, repeats: true) { [weak self] _ in self?.checkMouse() }
        model.startHooks()
        Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { [weak self] _ in self?.model.readHooks() }
        Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in self?.model.refreshSessions() }
    }
    func checkMouse() {
        if NSEvent.pressedMouseButtons & 1 == 0 { dragging = false }
        let p = NSEvent.mouseLocation
        let hw = dragging ? max(notchW, 260) : notchW, hh = dragging ? notchH + 40 : notchH + 2
        let hot = NSRect(x: screenFrame.midX - hw / 2 - 10, y: screenFrame.maxY - hh, width: hw + 20, height: hh)
        let box = NSRect(x: screenFrame.midX - 330, y: screenFrame.maxY - 410, width: 660, height: 410)
        let want = model.open ? (box.contains(p) || model.holdOpen) : hot.contains(p)
        if want && !model.open && dragging { model.tab = 2 } // dragging → Files
        Panel.allowKey = want
        if !want && panel.isKeyWindow { panel.orderOut(nil); panel.orderFrontRegardless() }   // never keep keyboard focus while collapsed
        if want != model.open { if !want { model.showSettings = false }; model.open = want; panel.ignoresMouseEvents = !want; if want { model.pollSlow() } }
        if !model.open { // let the alert card catch clicks, nothing else
            let bh: CGFloat = model.perm != nil ? 130 : 70
            let toastBox = NSRect(x: screenFrame.midX - 210, y: screenFrame.maxY - notchH - 14 - bh, width: 420, height: bh)
            panel.ignoresMouseEvents = !((model.toast != nil || model.perm != nil) && toastBox.contains(p))
        }
    }
}

let app = NSApplication.shared
let del = AppDelegate()
app.delegate = del
app.run()
