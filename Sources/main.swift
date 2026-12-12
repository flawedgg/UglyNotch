import SwiftUI
import Combine
import AppKit
import CryptoKit
import Network
import ServiceManagement
import CoreAudio
import AudioToolbox
import IOKit
import IOKit.ps
import UniformTypeIdentifiers
import Contacts
import SQLite3
import MapKit
import CoreLocation
import IOBluetooth
import Carbon.HIToolbox

// MARK: - Defaults (used by views and "Reset to default")

enum D {
    static let all: [String: Any] = [
        "style": "solid", "hex": "#000000", "opacity": 1.0, "radius": 36.0, "smallRadius": 10.0,
        "glassVariant": "clear", "glassHex": "#000000", "glassTint": 0.0, "shadow": true,
        "idleExtra": 20.0, "idleExtraH": 2.0, "sideW": 52.0, "expW": 440.0, "expH": 200.0,
        "openOnHover": true, "hoverDelay": 0.0, "closeDelay": 0.15, "clickOpens": false, "haptics": true,
        "showArt": true, "showBars": true, "barHex": "#30D158", "scrollTitles": true, "showDevice": true, "showLyrics": true, "playlists": "[]",
        "hudVolume": true, "hudBrightness": true, "hudCharging": true, "hudBattery": true, "hudUnlock": true, "showStats": true, "hideSystemHUD": true, "keyStep": 1.0,
        "nudgeOn": true, "nudgeMins": 60.0, "weatherOn": true, "weatherCity": "", "tempUnit": "celsius", "timerMins": 5.0,
        "snapOn": true, "stashOn": true, "tabLeft": "music,timer,shelf", "tabRight": "weather,ask,schedule",
        "larpUnlocked": false, "nbaEntry": 0, "fplEntry": 0, "sport": 0, "sportTab": 0, "paperSol": 10.0, "easyMode": true, "shotFolder": "", "siriHUD": true, "hideBanners": true, "volumeStyle": "island", "volumeSide": "right", "flare": 10.0,
        "schedule": "[]", "schedOn": true, "schedRemind": 5.0, "schedAnchor": 0.0, "callOn": true, "lockPlayer": true, "lockLyrics": true, "lockClock": false, "hudBluetooth": true,
        "alarms": "[]", "shotsToShelf": true, "clipToShelf": true, "notifOn": true,
        "panicOn": true, "panicKey": 35, "panicMods": 2304, "panicName": "⌥⌘P", "backKey": 31, "backMods": 2304, "backName": "⌥⌘O",
        "panicApp": "", "panicProfile": "", "panicURL": "classroom.google.com", "panicHide": true, "panicMute": true, "panicPause": true,
        "backMode": "last", "backApp": "", "backHideTarget": true, "compassURL": "", "compassCount": 0,
    ]
    static func reset(_ keys: [String]) { keys.forEach { UserDefaults.standard.removeObject(forKey: $0) } }
}

// MARK: - Spotify Web API (PKCE) — gives playback from ANY device on the account, with device name

struct SpotifyState {
    var title, artist, device, deviceType, art, uri: String
    var playing: Bool
    var shuffle: Bool
    var repeatOn = false
    var pos, duration: Double
}

extension Data {
    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}

final class SpotifyAPI {
    static let redirect = "http://127.0.0.1:8888/callback"
    var d: UserDefaults { .standard }
    var clientID: String { d.string(forKey: "spotifyClientID") ?? "" }
    var connected: Bool { !(d.string(forKey: "spRefresh") ?? "").isEmpty }
    var listener: NWListener?
    var verifier = ""

    func connect() {
        guard !clientID.isEmpty else { return }
        let chars = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        verifier = String((0..<64).map { _ in chars.randomElement()! })
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URL
        startListener()
        var c = URLComponents(string: "https://accounts.spotify.com/authorize")!
        c.queryItems = [
            .init(name: "client_id", value: clientID), .init(name: "response_type", value: "code"),
            .init(name: "redirect_uri", value: Self.redirect),
            .init(name: "scope", value: "user-read-playback-state user-modify-playback-state user-library-read user-library-modify"),
            .init(name: "code_challenge_method", value: "S256"), .init(name: "code_challenge", value: challenge),
        ]
        NSWorkspace.shared.open(c.url!)
    }

    func disconnect() { for k in ["spRefresh", "spAccess", "spExp"] { d.removeObject(forKey: k) } }

    // Tiny one-shot HTTP server that catches the ?code= redirect from Spotify.
    func startListener() {
        listener?.cancel()
        guard let l = try? NWListener(using: .tcp, on: 8888) else { return }
        listener = l
        l.newConnectionHandler = { [self] c in
            c.start(queue: .global())
            c.receive(minimumIncompleteLength: 1, maximumLength: 4096) { data, _, _, _ in
                let req = String(decoding: data ?? Data(), as: UTF8.self)
                let path = req.components(separatedBy: " ").dropFirst().first ?? ""
                let code = URLComponents(string: "http://x" + path)?.queryItems?.first(where: { $0.name == "code" })?.value
                let body = "<html><body style='font-family:-apple-system;text-align:center;margin-top:20vh'>UglyNotch is connected. You can close this tab.</body></html>"
                let resp = "HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n" + body
                c.send(content: resp.data(using: .utf8), completion: .contentProcessed { _ in c.cancel() })
                if let code {
                    Task {
                        _ = await self.token(["grant_type": "authorization_code", "code": code, "redirect_uri": Self.redirect,
                                              "client_id": self.clientID, "code_verifier": self.verifier])
                        self.listener?.cancel()
                    }
                }
            }
        }
        l.start(queue: .global())
    }

    func token(_ params: [String: String]) async -> Bool {
        var r = URLRequest(url: URL(string: "https://accounts.spotify.com/api/token")!)
        r.httpMethod = "POST"
        r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var comp = URLComponents()
        comp.queryItems = params.map { URLQueryItem(name: $0.key, value: $0.value) }
        r.httpBody = comp.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B").data(using: .utf8)
        guard let res = try? await URLSession.shared.data(for: r),
              let j = try? JSONSerialization.jsonObject(with: res.0) as? [String: Any],
              let at = j["access_token"] as? String else { return false }
        d.set(at, forKey: "spAccess")
        d.set(Date().timeIntervalSince1970 + ((j["expires_in"] as? NSNumber)?.doubleValue ?? 3600), forKey: "spExp")
        // shortcut: tokens live in UserDefaults, move to Keychain if you share this app
        if let rt = j["refresh_token"] as? String { d.set(rt, forKey: "spRefresh") }
        return true
    }

    func access() async -> String? {
        if d.double(forKey: "spExp") < Date().timeIntervalSince1970 + 30 {
            guard let rt = d.string(forKey: "spRefresh"),
                  await token(["grant_type": "refresh_token", "refresh_token": rt, "client_id": clientID]) else { return nil }
        }
        return d.string(forKey: "spAccess")
    }

    func state() async -> SpotifyState? {
        guard let t = await access() else { return nil }
        var r = URLRequest(url: URL(string: "https://api.spotify.com/v1/me/player")!)
        r.setValue("Bearer " + t, forHTTPHeaderField: "Authorization")
        guard let res = try? await URLSession.shared.data(for: r),
              (res.1 as? HTTPURLResponse)?.statusCode == 200,
              let j = try? JSONSerialization.jsonObject(with: res.0) as? [String: Any],
              let item = j["item"] as? [String: Any] else { return nil }
        let dev = j["device"] as? [String: Any]
        let imgs = (item["album"] as? [String: Any])?["images"] as? [[String: Any]]
        func num(_ v: Any?) -> Double { (v as? NSNumber)?.doubleValue ?? 0 }
        return SpotifyState(
            title: item["name"] as? String ?? "",
            artist: (item["artists"] as? [[String: Any]])?.compactMap { $0["name"] as? String }.joined(separator: ", ") ?? "",
            device: dev?["name"] as? String ?? "", deviceType: dev?["type"] as? String ?? "",
            art: imgs?.first?["url"] as? String ?? "", uri: item["uri"] as? String ?? "",
            playing: j["is_playing"] as? Bool ?? false, shuffle: j["shuffle_state"] as? Bool ?? false, repeatOn: (j["repeat_state"] as? String ?? "off") != "off",
            pos: num(j["progress_ms"]) / 1000, duration: num(item["duration_ms"]) / 1000)
    }

    func send(_ method: String, _ path: String, body: [String: Any]? = nil) {
        Task {
            guard let t = await access() else { return }
            var r = URLRequest(url: URL(string: "https://api.spotify.com/v1" + path)!)
            r.httpMethod = method
            if let body {
                r.httpBody = try? JSONSerialization.data(withJSONObject: body)
                r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            } else { r.httpBody = Data() }
            r.setValue("Bearer " + t, forHTTPHeaderField: "Authorization")
            _ = try? await URLSession.shared.data(for: r)
        }
    }

    func get(_ path: String) async -> Any? {
        guard let t = await access() else { return nil }
        var r = URLRequest(url: URL(string: "https://api.spotify.com/v1" + path)!)
        r.setValue("Bearer " + t, forHTTPHeaderField: "Authorization")
        guard let res = try? await URLSession.shared.data(for: r), (res.1 as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return try? JSONSerialization.jsonObject(with: res.0)
    }
}

// MARK: - System readings (battery, RAM, volume, brightness)

enum Sys {
    struct Battery { var pct: Int; var charging: Bool; var ac: Bool }

    static func battery() -> Battery? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for ps in list {
            guard let d = IOPSGetPowerSourceDescription(info, ps)?.takeUnretainedValue() as? [String: Any],
                  let cur = d[kIOPSCurrentCapacityKey] as? Int, let max = d[kIOPSMaxCapacityKey] as? Int, max > 0 else { continue }
            return Battery(pct: cur * 100 / max, charging: d[kIOPSIsChargingKey] as? Bool ?? false,
                           ac: (d[kIOPSPowerSourceStateKey] as? String) == kIOPSACPowerValue)
        }
        return nil
    }

    // Raw battery numbers (mAh, mA), available the moment you plug in.
    static func smart() -> (cur: Double, max: Double, amps: Double)? {
        let s = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard s != 0 else { return nil }
        defer { IOObjectRelease(s) }
        func v(_ k: String) -> Double? { (IORegistryEntryCreateCFProperty(s, k as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber)?.doubleValue }
        guard let c = v("AppleRawCurrentCapacity"), let m = v("AppleRawMaxCapacity"), let a = v("InstantAmperage") ?? v("Amperage") else { return nil }
        return (c, m, a)
    }

    static func ram() -> (used: Double, total: Double) {
        var s = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let r = withUnsafeMutablePointer(to: &s) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count) } }
        let gb = 1_073_741_824.0, total = Double(ProcessInfo.processInfo.physicalMemory) / gb
        guard r == KERN_SUCCESS else { return (0, total) }
        let pages = UInt64(s.active_count) + UInt64(s.wire_count) + UInt64(s.compressor_page_count)
        return (Double(pages) * Double(vm_kernel_page_size) / gb, total)
    }

    static func outputDevice() -> AudioObjectID {
        var id = AudioObjectID(0), size = UInt32(MemoryLayout<AudioObjectID>.size)
        var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size, &id)
        return id
    }
    static func volAddr() -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume, mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
    }
    static func volume() -> Float? {
        var v = Float32(0), size = UInt32(4), a = volAddr()
        return AudioObjectGetPropertyData(outputDevice(), &a, 0, nil, &size, &v) == noErr ? v : nil
    }
    static func setVolume(_ v: Float) {
        var v = v, a = volAddr()
        AudioObjectSetPropertyData(outputDevice(), &a, 0, nil, 4, &v)
    }

    static func muteAddr() -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute, mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
    }
    static func muted() -> Bool {
        var v = UInt32(0), size = UInt32(4), a = muteAddr()
        AudioObjectGetPropertyData(outputDevice(), &a, 0, nil, &size, &v)
        return v != 0
    }
    static func setMuted(_ on: Bool) {
        var v: UInt32 = on ? 1 : 0, a = muteAddr()
        AudioObjectSetPropertyData(outputDevice(), &a, 0, nil, 4, &v)
    }

    static func inputDevice() -> AudioObjectID {
        var id = AudioObjectID(0), size = UInt32(MemoryLayout<AudioObjectID>.size)
        var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size, &id)
        return id
    }
    static func inputMuted() -> Bool {
        var v = UInt32(0), size = UInt32(4)
        var a = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute, mScope: kAudioDevicePropertyScopeInput, mElement: kAudioObjectPropertyElementMain)
        AudioObjectGetPropertyData(inputDevice(), &a, 0, nil, &size, &v)
        return v != 0
    }
    static func setInputMuted(_ on: Bool) {
        var v: UInt32 = on ? 1 : 0
        var a = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute, mScope: kAudioDevicePropertyScopeInput, mElement: kAudioObjectPropertyElementMain)
        AudioObjectSetPropertyData(inputDevice(), &a, 0, nil, 4, &v)
    }

    // Where macOS saves screenshots (nil = back to the Desktop); SystemUIServer restarts to pick it up.
    static func screenshotFolder(_ path: String?) {
        if let path { try? FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true) }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/defaults")
        p.arguments = path.map { ["write", "com.apple.screencapture", "location", $0] } ?? ["delete", "com.apple.screencapture", "location"]
        try? p.run(); p.waitUntilExit()
        let k = Process()
        k.executableURL = URL(fileURLWithPath: "/usr/bin/killall"); k.arguments = ["SystemUIServer"]
        try? k.run()
    }

    // PIDs of processes recording from any microphone right now (macOS 14.2+).
    static func micPIDs() -> [pid_t] {
        guard #available(macOS 14.2, *) else { return [] }
        let sys = AudioObjectID(kAudioObjectSystemObject)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(sys, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(sys, &addr, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap { id in
            var a = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyIsRunningInput, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            var running: UInt32 = 0, s = UInt32(MemoryLayout<UInt32>.size)
            guard AudioObjectGetPropertyData(id, &a, 0, nil, &s, &running) == noErr, running != 0 else { return nil }
            var pid: pid_t = 0
            s = UInt32(MemoryLayout<pid_t>.size)
            a.mSelector = kAudioProcessPropertyPID
            return AudioObjectGetPropertyData(id, &a, 0, nil, &s, &pid) == noErr ? pid : nil
        }
    }

    // Brightness has no public API; DisplayServices is private, built-in display only.
    typealias GetB = @convention(c) (UInt32, UnsafeMutablePointer<Float>) -> Int32
    typealias SetB = @convention(c) (UInt32, Float) -> Int32
    static let ds = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY)
    static let getB: GetB? = dlsym(ds, "DisplayServicesGetBrightness").map { unsafeBitCast($0, to: GetB.self) }
    static let setB: SetB? = dlsym(ds, "DisplayServicesSetBrightness").map { unsafeBitCast($0, to: SetB.self) }
    static var builtin: UInt32 {
        var ids = [CGDirectDisplayID](repeating: 0, count: 8), n: UInt32 = 0
        CGGetActiveDisplayList(8, &ids, &n)
        return ids.prefix(Int(n)).first { CGDisplayIsBuiltin($0) != 0 } ?? CGMainDisplayID()
    }
    static func brightness() -> Float? {
        var b: Float = 0
        guard let g = getB, g(builtin, &b) == 0 else { return nil }
        return b
    }
    static func setBrightness(_ v: Float) { _ = setB?(builtin, v) }
}

// A short activity shown in the island (volume, charging, low battery, unlock).
struct HUD: Equatable {
    var icon: String
    var color: Color = .white
    var right = ""
    var below = ""
    var level: Double? = nil
    var kind = ""
    var multi = false
    var image: NSImage? = nil
    var tall: Bool { level != nil || !below.isEmpty }
}

// One-click playlist or song.
struct Fav: Codable, Hashable {
    var name: String
    var uri: String
    static func uri(from s: String) -> String? {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.hasPrefix("spotify:") { return t }
        guard let u = URL(string: t), u.host?.contains("spotify.com") == true else { return nil }
        let p = u.pathComponents.filter { $0 != "/" && !$0.hasPrefix("intl-") }
        return p.count >= 2 ? "spotify:\(p[p.count - 2]):\(p[p.count - 1])" : nil
    }
}

enum Tab: String, CaseIterable {
    case home, music, timer, shelf, weather, schedule, map, sports, ask, contacts, alerts, settings
    var icon: String {
        ["home": "square.grid.2x2", "music": "music.note", "timer": "alarm", "shelf": "tray.full", "weather": "cloud.sun",
         "schedule": "graduationcap", "ask": "sparkles", "contacts": "person.crop.circle", "alerts": "bell", "settings": "gearshape", "map": "map", "sports": "sportscourt"][rawValue] ?? "circle"
    }
    var title: String {
        ["home": "Overview", "music": "Music", "timer": "Clock", "shelf": "Shelf", "weather": "Weather",
         "schedule": "Schedule", "ask": "Ask", "contacts": "Contacts", "alerts": "Notifications", "settings": "Settings", "map": "Map", "sports": "Sports"][rawValue] ?? rawValue
    }
    // Placement is set in Settings → Layout: up to three pages each side of the notch, the rest in the overview.
    static func side(_ key: String) -> [Tab] {
        Array((UserDefaults.standard.string(forKey: key) ?? "").split(separator: ",")
            .compactMap { Tab(rawValue: String($0)) }.filter { $0 != .home }.prefix(3))
    }
    static var left: [Tab] { side("tabLeft") }
    static var right: [Tab] { side("tabRight").filter { !left.contains($0) } }
    static var overview: [Tab] { allCases.filter { $0 != .home && !left.contains($0) && !right.contains($0) } }
}

struct Person: Identifiable {
    let id: String
    let name: String
    let handles: [String]   // phone numbers and emails
    let image: NSImage?
}

// Tiny calculator for the Ask page: + − × ÷ % and brackets.
enum Calc {
    static func eval(_ s: String) -> Double? {
        let chars = Array(s.replacingOccurrences(of: "x", with: "*").replacingOccurrences(of: "×", with: "*")
            .replacingOccurrences(of: "÷", with: "/").filter { !$0.isWhitespace })
        var i = 0
        func peek() -> Character? { i < chars.count ? chars[i] : nil }
        func number() -> Double? {
            var j = i
            while j < chars.count, chars[j].isNumber || chars[j] == "." { j += 1 }
            guard j > i, let v = Double(String(chars[i..<j])) else { return nil }
            i = j
            return v
        }
        func factor() -> Double? {
            if peek() == "-" { i += 1; return factor().map { -$0 } }
            if peek() == "(" {
                i += 1
                let v = expr()
                guard peek() == ")" else { return nil }
                i += 1
                return v
            }
            return number()
        }
        func term() -> Double? {
            guard var v = factor() else { return nil }
            while let c = peek(), c == "*" || c == "/" || c == "%" {
                i += 1
                guard let r = factor() else { return nil }
                v = c == "*" ? v * r : c == "/" ? v / r : v.truncatingRemainder(dividingBy: r)
            }
            return v
        }
        func expr() -> Double? {
            guard var v = term() else { return nil }
            while let c = peek(), c == "+" || c == "-" {
                i += 1
                guard let r = term() else { return nil }
                v = c == "+" ? v + r : v - r
            }
            return v
        }
        let v = expr()
        return i == chars.count ? v : nil
    }
    static func format(_ v: Double) -> String { v == v.rounded() && abs(v) < 1e15 ? String(Int(v)) : String(format: "%.6g", v) }
}

// One class in a two-week timetable. day: 1 = Monday … 7 = Sunday, times in minutes after midnight.
struct Lesson: Codable, Hashable {
    var week: String, day: Int, start: Int, end: Int, subject: String, room: String
    var teacher: String? = nil
    // CSV rows: week,day,start,end,subject,room,teacher   e.g.  A,Mon,09:00,09:50,Maths,B12,Mr Smith
    static func parseCSV(_ text: String) -> [Lesson] {
        let days = ["mon": 1, "tue": 2, "wed": 3, "thu": 4, "fri": 5, "sat": 6, "sun": 7]
        func mins(_ s: String) -> Int? {
            let p = s.split(separator: ":")
            guard p.count == 2, let h = Int(p[0]), let m = Int(p[1]) else { return nil }
            return h * 60 + m
        }
        return text.split(whereSeparator: \.isNewline).compactMap { line -> Lesson? in
            let c = line.split(separator: ",", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            guard c.count >= 5, let d = days[String(c[1].prefix(3)).lowercased()], let s = mins(c[2]), let e = mins(c[3]) else { return nil }
            let w = c[0].uppercased()
            return Lesson(week: w == "2" || w == "B" ? "B" : "A", day: d, start: s, end: e, subject: c[4], room: c.count > 5 ? c[5] : "",
                          teacher: c.count > 6 && !c[6].isEmpty ? c[6] : nil)
        }
    }
    static let template = "week,day,start,end,subject,room,teacher\nA,Mon,09:00,09:50,Maths,B12,Mr Smith\nA,Mon,10:00,10:50,English,C4,Ms Lee\nB,Mon,09:00,10:30,Science,Lab 2,Mrs Patel\n"
}

struct Weather {
    var icon: String, temp: Int, hi: Int, lo: Int, text: String, name: String
    var days: [(date: Date, icon: String, hi: Int, lo: Int)] = []
}

struct Alarm: Codable, Hashable, Identifiable {
    var id = UUID()
    var minutes: Int
    var label: String
    var on: Bool
}

// Liquid Glass: the real thing on macOS 26, a blur on older systems, plus a light edge and sheen either way.
struct Glassy: ViewModifier {
    var shape: AnyShape
    var clear = false
    var tint: Color? = nil
    func body(content: Content) -> some View {
        content
            .background {
                ZStack {
                    glass
                    // The sheen only helps the old blur; real Liquid Glass already has its own light.
                    if !Self.real { LinearGradient(colors: [.white.opacity(0.10), .clear], startPoint: .top, endPoint: .center).clipShape(shape) }
                }
            }
            .overlay {
                shape.stroke(LinearGradient(colors: [.white.opacity(Self.real ? 0.35 : 0.55), .white.opacity(0.04), .white.opacity(Self.real ? 0.15 : 0.22)],
                                            startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: Self.real ? 0.6 : 1)
            }
    }
    static var real: Bool {
        #if compiler(>=6.2)
        if #available(macOS 26, *) { return true }
        #endif
        return false
    }
    @ViewBuilder var glass: some View {
        #if compiler(>=6.2)
        if #available(macOS 26, *) {
            let base: Glass = clear ? .clear : .regular
            Color.clear.glassEffect(tint.map { base.tint($0) } ?? base, in: shape)
        } else { VisualEffect().clipShape(shape) }
        #else
        VisualEffect().clipShape(shape)
        #endif
    }
}

// A window hidden in the notch, restored by clicking it.
struct Stashed: Identifiable {
    let id = UUID()
    let el: AXUIElement
    let pid: pid_t
    let title: String
    var icon: NSImage? { NSRunningApplication(processIdentifier: pid)?.icon }
}

// File conversion with tools built into macOS (sips, afconvert, avconvert, textutil).
enum Convert {
    static let image = ["png", "jpg", "jpeg", "heic", "tiff", "tif", "gif", "bmp", "webp"]
    static let audio = ["mp3", "m4a", "wav", "aiff", "aif", "caf", "aac", "flac"]
    static let video = ["mov", "mp4", "m4v"]
    static let doc = ["txt", "rtf", "docx", "doc", "html", "odt"]

    static func targets(_ u: URL) -> [String] {
        let e = u.pathExtension.lowercased()
        let all: [String]
        if image.contains(e) { all = ["png", "jpg", "heic", "tiff", "pdf"] }
        else if audio.contains(e) { all = ["m4a", "wav", "aiff"] }
        else if video.contains(e) { all = ["mp4", "mov", "m4a"] }
        else if doc.contains(e) { all = ["docx", "rtf", "txt", "html"] }
        else { return [] }
        let same = ["jpeg": "jpg", "tif": "tiff", "aif": "aiff"][e] ?? e
        return all.filter { $0 != same }
    }
    static func command(_ u: URL, _ out: URL, _ ext: String) -> (String, [String]) {
        let e = u.pathExtension.lowercased()
        if image.contains(e) { return ("/usr/bin/sips", ["-s", "format", ext == "jpg" ? "jpeg" : ext, u.path, "--out", out.path]) }
        if audio.contains(e) {
            let f = ["m4a": ["m4af", "aac"], "wav": ["WAVE", "LEI16"], "aiff": ["AIFF", "BEI16"]][ext] ?? ["m4af", "aac"]
            return ("/usr/bin/afconvert", ["-f", f[0], "-d", f[1], u.path, out.path])
        }
        if video.contains(e) {
            return ("/usr/bin/avconvert", ["--source", u.path, "--output", out.path, "--preset", ext == "m4a" ? "PresetAppleM4A" : "PresetHighestQuality", "--replace"])
        }
        return ("/usr/bin/textutil", ["-convert", ext, u.path, "-output", out.path])
    }
    // Next to the original, never overwriting; Downloads if that folder is read-only.
    static func output(_ u: URL, _ ext: String) -> URL {
        let fm = FileManager.default
        var dir = u.deletingLastPathComponent()
        if !fm.isWritableFile(atPath: dir.path) { dir = fm.urls(for: .downloadsDirectory, in: .userDomainMask)[0] }
        let base = u.deletingPathExtension().lastPathComponent
        var out = dir.appendingPathComponent(base).appendingPathExtension(ext), i = 2
        while fm.fileExists(atPath: out.path) { out = dir.appendingPathComponent("\(base) \(i)").appendingPathExtension(ext); i += 1 }
        return out
    }
}

// MARK: - Model

final class Model: ObservableObject {
    @Published var expanded = false {
        didSet { if expanded && !oldValue && UserDefaults.standard.bool(forKey: "haptics") { NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now) } }
    }
    @Published var title = ""
    @Published var artist = ""
    @Published var device = ""
    @Published var deviceType = ""
    @Published var playing = false
    @Published var shuffle = false
    @Published var repeatOn = false
    @Published var liked = false
    @Published var art: NSImage?
    @Published var duration = 0.0
    @Published var now = Date()
    @Published var lyrics: [(t: Double, line: String)] = []
    @Published var hud: HUD?
    @Published var battery = -1
    @Published var charging = false
    @Published var ram = (used: 0.0, total: 0.0)
    @Published var tab: Tab = .music
    @Published var timerEnd: Date?
    @Published var timerPaused: Double?
    @Published var swStart: Date?
    @Published var swAccum = 0.0
    @Published var shelf: [URL] = [] { didSet { UserDefaults.standard.set(shelf.map(\.path), forKey: "shelf") } }
    @Published var converting: Set<URL> = []
    @Published var wx: Weather?
    @Published var artColor: Color?
    @Published var stash: [Stashed] = []
    @Published var devices: [(name: String, battery: String)] = []
    var remindedKey = ""
    @Published var askReply = ""
    @Published var notifs: [(app: String, icon: NSImage?, text: String, date: Date)] = []
    @Published var contacts: [Person] = []
    var typing = false   // a text field in the island has focus: don't close it under the user
    @Published var ringing: Alarm?
    @Published var incoming: (title: String, subtitle: String)?
    @Published var clips: [String] = []
    @Published var micMuted = false
    var acceptEl: (el: AXUIElement, action: String)?, declineEl: (el: AXUIElement, action: String)?, notifEl: AXUIElement?
    var autoCallUntil = Date.distantPast
    @Published var chat: [Messages.Msg] = []
    @Published var lockBig = false   // lock screen showing the full-screen player
    @Published var calEvents: [CalEvent] = []
    var calURL = "", calFetchedAt = Date.distantPast
    var shotSeen: Set<String> = [], shotDir = ""
    var modeHoldUntil = Date.distantPast   // after you press shuffle/repeat, don't let a stale poll flip it back
    var lastNotif = ""
    var alarmSound: NSSound?, snoozeUntil: Date?, lastAlarmMinute = -1
    var pbCount = NSPasteboard.general.changeCount
    let shotQuery = NSMetadataQuery()
    let location = CLLocationManager()
    @Published var snapMode = false
    @Published var snapHover: Int?
    @Published var call: (name: String, icon: NSImage, url: URL, since: Date)?
    var weatherAt = Date.distantPast, weatherCity = ""
    // Snap layouts shown in the island while dragging a window: x offset and width as fractions of the screen.
    static let layouts: [(x: CGFloat, w: CGFloat, name: String)] = [
        (0, 0.5, "Left half"), (0.5, 0.5, "Right half"), (0, 1 / 3.0, "Left third"),
        (1 / 3.0, 1 / 3.0, "Middle third"), (2 / 3.0, 1 / 3.0, "Right third"), (0, 1, "Full screen"),
    ]
    static let snapW: CGFloat = 7 * 50 + 6 * 8 + 40
    var screenSecs = 0, lastNudge = 0, screenDay = Calendar.current.component(.day, from: Date())
    var hudUntil = Date()
    var pos = 0.0, posAt = Date()
    var player = "", openURI = "", artKey = "", trackID = "", lyricsKey = ""
    var viaAPI = false, tickCount = 0
    var onAC: Bool?, warnedAt = 101
    var notchW: CGFloat = 150, notchH: CGFloat = 32
    let spotify = SpotifyAPI()

    init() {
        shelf = (UserDefaults.standard.stringArray(forKey: "shelf") ?? []).map { URL(fileURLWithPath: $0) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
        micMuted = Sys.inputMuted()
    }

    var hasTrack: Bool { !title.isEmpty }
    var timerOn: Bool { timerEnd != nil || timerPaused != nil }
    var swOn: Bool { swStart != nil || swAccum > 0 }
    var active: Bool { playing || timerOn || swStart != nil || call != nil }
    func timerLeft(_ at: Date = Date()) -> Double { timerEnd.map { max(0, $0.timeIntervalSince(at)) } ?? timerPaused ?? 0 }
    func swTime(_ at: Date = Date()) -> Double { swAccum + (swStart.map { at.timeIntervalSince($0) } ?? 0) }
    var canLike: Bool { viaAPI || player == "Music" }
    var elapsed: Double {
        let e = pos + (playing ? now.timeIntervalSince(posAt) : 0)
        return duration > 0 ? min(duration, e) : e
    }
    var currentLyric: String {
        let line = lyrics.last(where: { $0.t <= elapsed + 0.3 })?.line ?? ""
        return line.isEmpty ? "♪" : line
    }
    var favs: [Fav] {
        (try? JSONDecoder().decode([Fav].self, from: Data((UserDefaults.standard.string(forKey: "playlists") ?? "[]").utf8))) ?? []
    }

    // Island size per state. The closed island always covers the notch plus `idleExtra`,
    // and every open state is wide enough that its side columns never reach under the notch.
    var size: CGSize {
        let d = UserDefaults.standard
        let closedW = notchW + d.double(forKey: "idleExtra"), side = d.double(forKey: "sideW")
        let closedH = notchH + d.double(forKey: "idleExtraH")
        if snapMode { return CGSize(width: Self.snapW, height: notchH + 82) }
        if ringing != nil { return CGSize(width: 380, height: notchH + 96) }
        if incoming != nil { return CGSize(width: 400, height: notchH + 70) }
        if let h = hud {
            return CGSize(width: h.tall ? max(closedW + 2 * side, 340) : closedW + 2 * side, height: closedH + (h.tall ? 42 : 0))
        }
        if expanded {
            // Three tab icons each side of the notch need ~100pt per side.
            let w = max(d.double(forKey: "expW"), closedW + 2 * 104 + 36), top = notchH + 8 + (call != nil ? 44 : 0)
            switch tab {
            case .music:
                guard hasTrack else { return CGSize(width: w, height: top + 120) }
                var h = d.double(forKey: "expH") - 30
                if !favs.isEmpty { h += 36 }
                if d.bool(forKey: "showLyrics") && !lyrics.isEmpty { h += 28 }
                return CGSize(width: w, height: top + h)
            case .shelf: return CGSize(width: w, height: top + 130 + (stash.isEmpty ? 0 : 42) + (clips.isEmpty ? 0 : 40))
            case .schedule: return CGSize(width: max(w, 620), height: top + 212)
            case .timer: return CGSize(width: max(w, 470), height: top + 150)
            case .ask: return CGSize(width: w, height: top + 130)
            case .contacts: return CGSize(width: w, height: top + 240)
            case .alerts: return CGSize(width: w, height: top + 170)
            case .settings: return CGSize(width: w, height: top + 220)
            case .map: return CGSize(width: max(w, 640), height: top + 320)
            case .sports: return CGSize(width: max(w, 620), height: top + 270)
            case .weather: return CGSize(width: max(w, 480), height: top + 150)
            default: return CGSize(width: w, height: top + 120)
            }
        }
        return CGSize(width: closedW + (active ? 2 * side : 0), height: closedH)
    }
    var weatherHUD: HUD? { wx.map { HUD(icon: $0.icon, right: "↑\($0.hi)°  ↓\($0.lo)°", kind: "weather", multi: true) } }

    @Published var sideHUD: HUD?
    var sideUntil = Date()
    func show(_ h: HUD, for t: Double = 2.5) {
        if h.kind == "volume" || h.kind == "brightness", UserDefaults.standard.string(forKey: "volumeStyle") == "side" {
            sideHUD = h; sideUntil = Date().addingTimeInterval(t)
            return
        }
        hud = h; hudUntil = Date().addingTimeInterval(t)
    }
    func setLevel(_ v: Double) {
        let side = sideHUD != nil && UserDefaults.standard.string(forKey: "volumeStyle") == "side"
        guard var h = side ? sideHUD : hud else { return }
        h.level = v; h.right = "\(Int((v * 100).rounded()))%"
        if side { sideHUD = h; sideUntil = Date().addingTimeInterval(2.5) } else { hud = h; hudUntil = Date().addingTimeInterval(2.5) }
        if h.kind == "volume" { Sys.setVolume(Float(v)) } else { Sys.setBrightness(Float(v)) }
    }

    func tick() {
        now = Date(); tickCount += 1
        if spotify.connected { if tickCount % 3 == 1 { pollSpotify() } } else { pollLocal() }
        ram = Sys.ram()
        if let b = Sys.battery() { power(b) }
        if let e = timerEnd, e <= now {
            timerEnd = nil
            NSSound(named: "Glass")?.play()
            show(HUD(icon: "timer", color: .orange, right: "Done", below: "Timer finished", kind: "timer"), for: 6)
        }
        screenTime()
        classReminder()
        if tickCount % 2 == 1 { scanScreenshots() }
        let feed = (UserDefaults.standard.string(forKey: "compassURL") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if feed != calURL || now.timeIntervalSince(calFetchedAt) > 1800 { fetchCalendar() }
        if tickCount % 2 == 0 { checkCall() }
        checkIncoming()
        checkAlarms()
        if tickCount % 60 == 2 { refreshDevices() }
        let d = UserDefaults.standard, city = d.string(forKey: "weatherCity") ?? ""
        if d.bool(forKey: "weatherOn"), !city.isEmpty, city != weatherCity || now.timeIntervalSince(weatherAt) > 1800 { fetchWeather(city) }
    }

    func timerStart(_ secs: Double) { timerEnd = Date().addingTimeInterval(secs); timerPaused = nil }
    func timerToggle() {
        if let e = timerEnd { timerPaused = max(0, e.timeIntervalSinceNow); timerEnd = nil }
        else if let p = timerPaused { timerEnd = Date().addingTimeInterval(p); timerPaused = nil }
    }
    func timerCancel() { timerEnd = nil; timerPaused = nil }
    func swToggle() {
        if let s = swStart { swAccum += Date().timeIntervalSince(s); swStart = nil } else { swStart = Date() }
    }
    func swReset() { swStart = nil; swAccum = 0 }

    // Counts seconds of actual use today (input in the last 2 minutes) and nudges every N minutes.
    func screenTime() {
        let d = UserDefaults.standard
        let day = Calendar.current.component(.day, from: now)
        if day != screenDay { screenDay = day; screenSecs = 0; lastNudge = 0 }
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        guard idle < 120 else { return }
        screenSecs += 1
        let every = Int(d.double(forKey: "nudgeMins")) * 60
        if d.bool(forKey: "nudgeOn"), every > 0, screenSecs - lastNudge >= every {
            lastNudge = screenSecs
            let h = screenSecs / 3600, m = screenSecs % 3600 / 60
            show(HUD(icon: "eye", color: .cyan, right: h > 0 ? "\(h)h \(m)m" : "\(m)m", below: "Screen time today. Look away for 20 seconds.", kind: "nudge"), for: 6)
        }
    }

    // Weather from Open-Meteo (free, no key): geocode the city, then current + today's high/low.
    func fetchWeather(_ city: String) {
        weatherCity = city; weatherAt = Date()
        let unit = UserDefaults.standard.string(forKey: "tempUnit") ?? "celsius"
        Task {
            var g = URLComponents(string: "https://geocoding-api.open-meteo.com/v1/search")!
            g.queryItems = [.init(name: "name", value: city), .init(name: "count", value: "1")]
            guard let gd = try? await URLSession.shared.data(from: g.url!).0,
                  let gj = try? JSONSerialization.jsonObject(with: gd) as? [String: Any],
                  let place = (gj["results"] as? [[String: Any]])?.first,
                  let lat = place["latitude"] as? Double, let lon = place["longitude"] as? Double else { return }
            var f = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
            f.queryItems = [.init(name: "latitude", value: "\(lat)"), .init(name: "longitude", value: "\(lon)"),
                            .init(name: "current", value: "temperature_2m,weather_code,is_day"),
                            .init(name: "daily", value: "temperature_2m_max,temperature_2m_min,weather_code"),
                            .init(name: "timezone", value: "auto"), .init(name: "forecast_days", value: "7"),
                            .init(name: "temperature_unit", value: unit)]
            guard let fd = try? await URLSession.shared.data(from: f.url!).0,
                  let fj = try? JSONSerialization.jsonObject(with: fd) as? [String: Any],
                  let cur = fj["current"] as? [String: Any], let daily = fj["daily"] as? [String: Any] else { return }
            func n(_ v: Any?) -> Int { Int(((v as? NSNumber)?.doubleValue ?? 0).rounded()) }
            let (icon, text) = Self.wmo(n(cur["weather_code"]), day: n(cur["is_day"]) == 1)
            let hi = n((daily["temperature_2m_max"] as? [Any])?.first), lo = n((daily["temperature_2m_min"] as? [Any])?.first)
            var w = Weather(icon: icon, temp: n(cur["temperature_2m"]), hi: hi, lo: lo, text: text, name: place["name"] as? String ?? city)
            let df = DateFormatter(); df.dateFormat = "yyyy-MM-dd"
            let dates = daily["time"] as? [String] ?? [], his = daily["temperature_2m_max"] as? [Any] ?? []
            let los = daily["temperature_2m_min"] as? [Any] ?? [], codes = daily["weather_code"] as? [Any] ?? []
            for i in dates.indices where i < his.count && i < los.count && i < codes.count {
                w.days.append((date: df.date(from: dates[i]) ?? Date(), icon: Self.wmo(n(codes[i]), day: true).0, hi: n(his[i]), lo: n(los[i])))
            }
            let result = w
            await MainActor.run { self.wx = result }
        }
    }
    static func wmo(_ c: Int, day: Bool) -> (String, String) {
        switch c {
        case 0: return (day ? "sun.max.fill" : "moon.stars.fill", "Clear")
        case 1, 2: return (day ? "cloud.sun.fill" : "cloud.moon.fill", "Partly cloudy")
        case 3: return ("cloud.fill", "Cloudy")
        case 45, 48: return ("cloud.fog.fill", "Fog")
        case 51...57: return ("cloud.drizzle.fill", "Drizzle")
        case 61...67: return ("cloud.rain.fill", "Rain")
        case 71...77, 85, 86: return ("cloud.snow.fill", "Snow")
        case 80...82: return ("cloud.heavyrain.fill", "Showers")
        case 95...99: return ("cloud.bolt.rain.fill", "Storm")
        default: return ("cloud.fill", "Cloudy")
        }
    }

    // Shelf
    func addToShelf(_ urls: [URL]) { for u in urls where !shelf.contains(u) { shelf.append(u) } }
    func airDrop(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        NSApp.activate(ignoringOtherApps: true)
        NSSharingService(named: .sendViaAirDrop)?.perform(withItems: urls)
    }
    func convert(_ u: URL, to ext: String) {
        let out = Convert.output(u, ext)
        let (exe, args) = Convert.command(u, out, ext)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe); p.arguments = args
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        p.terminationHandler = { p in
            DispatchQueue.main.async {
                self.converting.remove(u)
                if p.terminationStatus == 0, FileManager.default.fileExists(atPath: out.path) { self.addToShelf([out]) }
                else { self.show(HUD(icon: "exclamationmark.triangle.fill", color: .orange, below: "Couldn't convert \(u.lastPathComponent)", kind: "error"), for: 3) }
            }
        }
        converting.insert(u)
        do { try p.run() } catch { converting.remove(u) }
    }

    func power(_ b: Sys.Battery) {
        let d = UserDefaults.standard
        battery = b.pct; charging = b.charging
        if let was = onAC, was != b.ac, d.bool(forKey: "hudCharging") {
            show(b.ac ? chargeHUD(b) : HUD(icon: "bolt.slash.fill", color: .orange, right: "\(b.pct)%", kind: "unplug"), for: b.ac ? 4 : 2.5)
        } else if hud?.kind == "charge" { hud = chargeHUD(b) }
        onAC = b.ac
        if b.ac { warnedAt = 101; return }
        for t in [5, 10, 20] where b.pct <= t && warnedAt > t {
            warnedAt = t
            if d.bool(forKey: "hudBattery") {
                show(HUD(icon: t <= 10 ? "battery.0percent" : "battery.25percent", color: t <= 10 ? .red : .orange, right: "\(b.pct)%",
                         below: t <= 5 ? "Battery critically low. Plug in now." : "Low battery", kind: "battery"), for: 5)
            }
            break
        }
    }
    func chargeHUD(_ b: Sys.Battery) -> HUD {
        var t = b.charging ? "Charging" : "Plugged in"
        if b.pct >= 80 { t = b.charging ? "Above 80%" : "Plugged in" }
        else if let s = Sys.smart(), s.amps > 0, s.amps < 20_000 {
            // minutes to 80% = charge still needed (mAh) ÷ charging current (mA) × 60
            let mins = max(1, Int(((0.8 * s.max - s.cur) / s.amps * 60).rounded()))
            t = "80% in " + (mins >= 60 ? "\(mins / 60)h \(mins % 60)m" : "\(mins)m")
        }
        return HUD(icon: "bolt.fill", color: .green, right: "\(b.pct)%", below: t, kind: "charge")
    }

    func pollSpotify() {
        Task {
            let s = await spotify.state()
            await MainActor.run { if let s { self.apply(s) } else { self.pollLocal() } }
        }
    }
    func apply(_ s: SpotifyState) {
        viaAPI = true; player = "Spotify"
        title = s.title; artist = s.artist; device = s.device; deviceType = s.deviceType
        if Date() > modeHoldUntil { shuffle = s.shuffle; repeatOn = s.repeatOn }
        playing = s.playing; pos = s.pos; posAt = Date(); duration = s.duration; openURI = s.uri
        loadArt(url: s.art); fetchLyrics()
        if let id = s.uri.components(separatedBy: ":").last, id != trackID {
            trackID = id
            Task {
                let ok = (await spotify.get("/me/library/contains?uris=\(Self.enc(s.uri))") as? [Bool])?.first ?? false
                await MainActor.run { self.liked = ok }
            }
        }
    }

    func pollLocal() {
        DispatchQueue.global().async { [self] in
            for (app, id) in [("Spotify", "com.spotify.client"), ("Music", "com.apple.Music")]
            where !NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty {
                // fields: state, name, artist, duration, position, art url, shuffle, liked, id
                let src = app == "Spotify"
                    ? "tell application \"Spotify\" to return (player state as text) & tab & name of current track & tab & artist of current track & tab & ((duration of current track) / 1000) & tab & player position & tab & artwork url of current track & tab & shuffling & tab & \"\" & tab & id of current track & tab & repeating"
                    : """
                      tell application "Music"
                        set f to ""
                        try
                          set f to (favorited of current track) as text
                        on error
                          try
                            set f to (loved of current track) as text
                          end try
                        end try
                        return (player state as text) & tab & name of current track & tab & artist of current track & tab & duration of current track & tab & player position & tab & "" & tab & shuffle enabled & tab & f & tab & "" & tab & ((song repeat as text) is not "off")
                      end tell
                      """
                let p = (Self.script(src)?.stringValue ?? "").components(separatedBy: "\t")
                if p.count >= 10, p[0] == "playing" || p[0] == "paused" {
                    DispatchQueue.main.async { self.setLocal(app, p) }
                    return
                }
            }
            DispatchQueue.main.async {
                self.playing = false; self.title = ""; self.artist = ""; self.art = nil; self.artKey = ""; self.device = ""; self.lyrics = []
            }
        }
    }
    func setLocal(_ app: String, _ p: [String]) {
        viaAPI = false; player = app; device = "This Mac"; deviceType = "Computer"; openURI = ""
        playing = p[0] == "playing"; title = p[1]; artist = p[2]
        duration = Double(p[3].replacingOccurrences(of: ",", with: ".")) ?? 0
        pos = Double(p[4].replacingOccurrences(of: ",", with: ".")) ?? 0; posAt = Date()
        liked = p[7] == "true"
        if Date() > modeHoldUntil {
            shuffle = p[6] == "true"
            // Spotify's own repeat setting often reads back wrong over AppleScript, so for Spotify keep the button's state.
            if app != "Spotify" { repeatOn = p[9] == "true" }
        }
        if app == "Spotify" { loadArt(url: p[5]) }
        else {
            let key = p[1] + p[2]
            if key != artKey { artKey = key; art = nil; musicArt(key) }
        }
        fetchLyrics()
    }
    func musicArt(_ key: String) {
        DispatchQueue.global().async {
            let d = Self.script("tell application \"Music\" to return data of artwork 1 of current track")?.data
            var img = d.flatMap { NSImage(data: $0) }
            if img == nil, let d, d.count > 4 { img = NSImage(data: d.dropFirst(4)) }   // strip AppleScript type tag
            let c = img.flatMap { Self.mainColor($0) }
            DispatchQueue.main.async { if self.artKey == key { self.art = img; if let c { self.artColor = c } } }
        }
    }
    func loadArt(url: String) {
        guard url != artKey else { return }
        artKey = url; art = nil
        guard let u = URL(string: url) else { return }
        Task {
            if let d = try? await URLSession.shared.data(from: u).0, let img = NSImage(data: d) {
                let c = Self.mainColor(img)
                await MainActor.run { if self.artKey == url { self.art = img; if let c { self.artColor = c } } }
            }
        }
    }

    // Synced lyrics from LRCLIB (free, no key).
    func fetchLyrics() {
        let key = title + "|" + artist
        guard key != lyricsKey, !title.isEmpty else { return }
        guard UserDefaults.standard.bool(forKey: "showLyrics") else { lyrics = []; return }
        lyricsKey = key; lyrics = []
        var c = URLComponents(string: "https://lrclib.net/api/get")!
        c.queryItems = [.init(name: "track_name", value: title), .init(name: "artist_name", value: artist.components(separatedBy: ", ").first)]
        if duration > 0 { c.queryItems?.append(.init(name: "duration", value: String(Int(duration.rounded())))) }
        var r = URLRequest(url: c.url!)
        r.setValue("UglyNotch/0.4", forHTTPHeaderField: "User-Agent")
        Task {
            guard let (d, _) = try? await URLSession.shared.data(for: r),
                  let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                  let lrc = j["syncedLyrics"] as? String else { return }
            let parsed = Self.parseLRC(lrc)
            await MainActor.run { if self.lyricsKey == key { self.lyrics = parsed } }
        }
    }
    static func parseLRC(_ s: String) -> [(t: Double, line: String)] {
        s.split(separator: "\n").compactMap { l -> (t: Double, line: String)? in
            guard l.hasPrefix("["), let close = l.firstIndex(of: "]") else { return nil }
            let ts = l[l.index(after: l.startIndex)..<close].split(separator: ":")
            guard ts.count == 2, let m = Double(ts[0]), let sec = Double(ts[1]) else { return nil }
            return (m * 60 + sec, l[l.index(after: close)...].trimmingCharacters(in: .whitespaces))
        }
    }

    // Main colour of a cover: vivid pixels count more than greys, then kept dark enough for white text.
    static func mainColor(_ img: NSImage) -> Color? {
        guard let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let n = 16
        guard let ctx = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: n, height: n))
        guard let px = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        var r = 0.0, g = 0.0, b = 0.0, w = 0.0
        for i in 0..<(n * n) {
            let pr = Double(px[i * 4]) / 255, pg = Double(px[i * 4 + 1]) / 255, pb = Double(px[i * 4 + 2]) / 255
            let hi = max(pr, pg, pb), lo = min(pr, pg, pb)
            let wt = 0.05 + (hi - lo) * hi
            r += pr * wt; g += pg * wt; b += pb * wt; w += wt
        }
        var h: CGFloat = 0, sat: CGFloat = 0, br: CGFloat = 0, a: CGFloat = 0
        NSColor(red: r / w, green: g / w, blue: b / w, alpha: 1).getHue(&h, saturation: &sat, brightness: &br, alpha: &a)
        return Color(nsColor: NSColor(hue: h, saturation: min(1, sat * 1.15), brightness: min(br, 0.5), alpha: 1))
    }

    func refreshDevices(_ done: (() -> Void)? = nil) {
        DispatchQueue.global().async {
            let p = Process(), pipe = Pipe()
            p.executableURL = URL(fileURLWithPath: "/usr/sbin/system_profiler")
            p.arguments = ["SPBluetoothDataType", "-json"]
            p.standardOutput = pipe; p.standardError = FileHandle.nullDevice
            guard (try? p.run()) != nil else { return }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            var out: [(name: String, battery: String)] = []
            let root = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["SPBluetoothDataType"] as? [[String: Any]]
            for list in root?.compactMap({ $0["device_connected"] as? [[String: Any]] }) ?? [] {
                for entry in list {
                    for (name, v) in entry {
                        guard let info = v as? [String: Any] else { continue }
                        let parts = [("L", "device_batteryLevelLeft"), ("R", "device_batteryLevelRight"), ("Case", "device_batteryLevelCase"), ("", "device_batteryLevelMain")]
                            .compactMap { lbl, k in (info[k] as? String).map { lbl.isEmpty ? $0 : "\(lbl) \($0)" } }
                        out.append((name, parts.joined(separator: "  ")))
                    }
                }
            }
            DispatchQueue.main.async { self.devices = out; done?() }
        }
    }

    // MARK: Schedule
    var lessons: [Lesson] {
        (try? JSONDecoder().decode([Lesson].self, from: Data((UserDefaults.standard.string(forKey: "schedule") ?? "[]").utf8))) ?? []
    }
    // Week A / B alternates from the Monday of the week you set as Week A.
    func week(_ date: Date = Date()) -> String {
        let cal = Calendar(identifier: .iso8601)
        let anchor = UserDefaults.standard.double(forKey: "schedAnchor")
        guard anchor > 0, let a = cal.dateInterval(of: .weekOfYear, for: Date(timeIntervalSince1970: anchor))?.start,
              let b = cal.dateInterval(of: .weekOfYear, for: date)?.start else { return "A" }
        let weeks = Int((b.timeIntervalSince(a) / 604_800).rounded())
        return ((weeks % 2) + 2) % 2 == 0 ? "A" : "B"
    }
    func todaysLessons(_ date: Date = Date()) -> [Lesson] {
        let wd = (Calendar.current.component(.weekday, from: date) + 5) % 7 + 1
        let w = week(date)
        return lessons.filter { $0.week == w && $0.day == wd }.sorted { $0.start < $1.start }
    }
    var nowMinutes: Int { let c = Calendar.current.dateComponents([.hour, .minute], from: Date()); return (c.hour ?? 0) * 60 + (c.minute ?? 0) }
    // Timetable classes and calendar events for a day, merged. A class that Compass already lists isn't shown twice.
    func agenda(_ day: Date = Date()) -> [AgendaItem] {
        let cal = Calendar.current, sod = cal.startOfDay(for: day)
        let events = calEvents.filter { !$0.allDay && cal.isDate($0.start, inSameDayAs: day) }
            .map { e in
                // A short description is usually the teacher's name; long ones are notices.
                let teacher = e.notes.count <= 40 ? e.notes : ""
                return AgendaItem(title: e.title, room: e.location, start: e.start, end: e.end, isClass: false, teacher: teacher)
            }
        let lessons = todaysLessons(day)
            .map { AgendaItem(title: $0.subject, room: $0.room, start: sod.addingTimeInterval(Double($0.start * 60)), end: sod.addingTimeInterval(Double($0.end * 60)),
                              isClass: true, teacher: $0.teacher ?? "") }
            .filter { l in !events.contains { abs($0.start.timeIntervalSince(l.start)) < 300 } }
        return (events + lessons).sorted { $0.start < $1.start }
    }
    // Most common teacher and room per subject across everything loaded; anything else is a change (relief teacher, room swap).
    var usualCache: (key: Int, map: [String: (teacher: String, room: String)]) = (-1, [:])
    func usual(_ title: String) -> (teacher: String, room: String) {
        let key = calEvents.count &* 31 &+ lessons.count
        if usualCache.key != key {
            var counts: [String: (t: [String: Int], r: [String: Int])] = [:]
            func add(_ title: String, _ t: String, _ r: String) {
                var c = counts[title] ?? (t: [:], r: [:])
                if !t.isEmpty { c.t[t, default: 0] += 1 }
                if !r.isEmpty { c.r[r, default: 0] += 1 }
                counts[title] = c
            }
            for e in calEvents where !e.allDay { add(e.title, e.notes.count <= 40 ? e.notes : "", e.location) }
            for l in lessons { add(l.subject, l.teacher ?? "", l.room) }
            usualCache = (key, counts.mapValues { c in
                (teacher: c.t.max { $0.value < $1.value }?.key ?? "", room: c.r.max { $0.value < $1.value }?.key ?? "")
            })
        }
        return usualCache.map[title] ?? (teacher: "", room: "")
    }
    var allDayToday: [CalEvent] { calEvents.filter { $0.allDay && Calendar.current.isDateInToday($0.start) } }
    var nextItem: AgendaItem? { agenda().first { $0.end > Date() } }
    func classReminder() {
        let d = UserDefaults.standard
        guard d.bool(forKey: "schedOn"), let it = agenda().first(where: { $0.start > Date().addingTimeInterval(-30) }) else { return }
        let mins = Int(ceil(it.start.timeIntervalSinceNow / 60)), lead = Int(d.double(forKey: "schedRemind"))
        let key = "\(Int(it.start.timeIntervalSince1970))-\(it.title)"
        guard mins >= 0, mins <= lead, remindedKey != key else { return }
        remindedKey = key
        show(HUD(icon: it.isClass ? "graduationcap.fill" : "calendar", color: .purple, right: mins <= 0 ? "Now" : "in \(mins)m",
                 below: [it.title, it.room, it.start.formatted(date: .omitted, time: .shortened)].filter { !$0.isEmpty }.joined(separator: "  ·  "),
                 kind: "class"), for: 8)
    }
    static func hm(_ m: Int) -> String { String(format: "%d:%02d", m / 60, m % 60) }

    func fetchCalendar() {
        let raw = (UserDefaults.standard.string(forKey: "compassURL") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        calURL = raw; calFetchedAt = Date()
        guard !raw.isEmpty, let u = URL(string: raw.replacingOccurrences(of: "webcal://", with: "https://")) else { calEvents = []; return }
        Task {
            guard let (data, resp) = try? await URLSession.shared.data(from: u), (resp as? HTTPURLResponse)?.statusCode ?? 200 < 400,
                  let text = String(data: data, encoding: .utf8), text.contains("BEGIN:VCALENDAR") else {
                await MainActor.run { UserDefaults.standard.set(-1, forKey: "compassCount") }
                return
            }
            let ev = ICS.parse(text)
            await MainActor.run {
                self.calEvents = ev
                UserDefaults.standard.set(ev.count, forKey: "compassCount")
            }
        }
    }

    // New screenshots land on the Shelf: watch the folder macOS saves them to.
    func scanScreenshots() {
        guard UserDefaults.standard.bool(forKey: "shotsToShelf") else { return }
        let loc = UserDefaults(suiteName: "com.apple.screencapture")?.string(forKey: "location").map { ($0 as NSString).expandingTildeInPath }
            ?? NSHomeDirectory() + "/Desktop"
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: loc) else { return }
        let images = Set(names.filter { !$0.hasPrefix(".") && ["png", "jpg", "jpeg", "heic", "tiff", "mov"].contains(($0 as NSString).pathExtension.lowercased()) })
        if loc != shotDir { shotDir = loc; shotSeen = images; return }   // first look: remember what was already there
        let fresh = images.subtracting(shotSeen)
        shotSeen = images
        let urls = fresh.map { URL(fileURLWithPath: loc).appendingPathComponent($0) }
            .filter { ((try? $0.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast) > Date().addingTimeInterval(-60) }
        guard !urls.isEmpty else { return }
        let before = shelf.count
        addToShelf(urls)
        if shelf.count > before { show(HUD(icon: "camera.viewfinder", right: "Shelf", kind: "shelf"), for: 1.5) }
    }

    // MARK: Ask: typed commands in the island
    func ask(_ raw: String) {
        let q = raw.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return }
        let l = q.lowercased()
        let words = l.split(separator: " ").map(String.init)
        let rest = q.split(separator: " ").dropFirst().joined(separator: " ")
        func reply(_ s: String) { askReply = s }

        let mathy = l.replacingOccurrences(of: "x", with: "*")
        if mathy.rangeOfCharacter(from: .letters) == nil, mathy.rangeOfCharacter(from: .decimalDigits) != nil, let v = Calc.eval(mathy) {
            reply("\(q) = \(Calc.format(v))"); return
        }
        switch words.first ?? "" {
        case "timer":
            let n = words.dropFirst().compactMap { Double($0) }.first ?? 5
            let secs = l.contains("sec") ? n : l.contains("hour") ? n * 3600 : n * 60
            timerStart(secs)
            reply("Timer set for \(Self.duration(secs)).")
        case "stopwatch":
            swToggle()
            reply(swStart != nil ? "Stopwatch started." : "Stopwatch paused.")
        case "alarm":
            if let t = Self.parseTime(rest) {
                alarms = alarms + [Alarm(minutes: t, label: "", on: true)]
                reply("Alarm set for \(Self.hm(t)).")
            } else { reply("Try “alarm 7:30” or “alarm 6pm”.") }
        case "open", "launch":
            reply(openApp(rest) ? "Opening \(rest)." : "Couldn't find “\(rest)”.")
        case "search", "google":
            web(rest); reply("Searching for “\(rest)”.")
        case "play", "pause", "resume":
            control("playpause"); reply(playing ? "Paused." : "Playing.")
        case "next", "skip":
            control("next track"); reply("Skipped.")
        case "previous":
            control("previous track"); reply("Going back.")
        case "volume":
            if let n = words.compactMap({ Double($0) }).first {
                Sys.setVolume(Float(min(100, max(0, n)) / 100)); reply("Volume \(Int(min(100, max(0, n))))%.")
            } else { reply("Try “volume 40”.") }
        case "weather":
            reply(wx.map { "\($0.temp)° and \($0.text.lowercased()) in \($0.name). High \($0.hi)°, low \($0.lo)°." } ?? "Add your city in Settings → Tools first.")
        case "call", "facetime":
            guard let p = person(rest), let h = p.person.handles.first else { reply("Couldn't find “\(rest)” in Contacts."); return }
            dial(h, video: words.first == "facetime"); reply("Calling \(p.person.name).")
        case "message", "text", "imessage":
            guard let p = person(rest), let h = p.person.handles.first, !p.remainder.isEmpty else {
                reply("Try “message Mum on my way”."); return
            }
            message(h, p.remainder); reply("Sending to \(p.person.name)…")
        case "time":
            reply("It's \(Date().formatted(date: .omitted, time: .shortened)).")
        case "date", "today":
            reply(Date().formatted(date: .complete, time: .omitted))
        default:
            if l.hasPrefix("what time") { reply("It's \(Date().formatted(date: .omitted, time: .shortened)).") }
            else { web(q); reply("Searching the web for “\(q)”.") }
        }
    }
    static func duration(_ s: Double) -> String {
        s >= 3600 ? "\(Int(s / 3600)) h \(Int(s) % 3600 / 60) min" : s >= 60 ? "\(Int(s / 60)) min" : "\(Int(s)) s"
    }
    static func parseTime(_ s: String) -> Int? {
        let t = s.lowercased().replacingOccurrences(of: " ", with: "").replacingOccurrences(of: ".", with: ":")
        let pm = t.hasSuffix("pm"), am = t.hasSuffix("am")
        let parts = (pm || am ? String(t.dropLast(2)) : t).split(separator: ":").map { Int($0) }
        guard let first = parts.first, let h0 = first, h0 < 24 else { return nil }
        let mins = parts.count > 1 ? (parts[1] ?? 99) : 0
        guard mins < 60 else { return nil }
        var h = h0
        if pm && h < 12 { h += 12 }
        if am && h == 12 { h = 0 }
        return h * 60 + mins
    }
    func openApp(_ name: String) -> Bool {
        let n = name.lowercased().trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty else { return false }
        let dirs = ["/Applications", "/System/Applications", "/System/Applications/Utilities", NSHomeDirectory() + "/Applications"]
        for d in dirs {
            let items = (try? FileManager.default.contentsOfDirectory(atPath: d)) ?? []
            if let hit = items.first(where: { $0.lowercased() == n + ".app" }) ?? items.first(where: { $0.lowercased().hasPrefix(n) && $0.hasSuffix(".app") }) {
                NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: d + "/" + hit), configuration: NSWorkspace.OpenConfiguration())
                return true
            }
        }
        if n.contains("."), let u = URL(string: n.contains("://") ? n : "https://" + n) { NSWorkspace.shared.open(u); return true }
        return false
    }
    func web(_ q: String) {
        var c = URLComponents(string: "https://www.google.com/search")!
        c.queryItems = [.init(name: "q", value: q)]
        if let u = c.url { NSWorkspace.shared.open(u) }
    }

    // MARK: Contacts, messages and calls
    func loadContacts() {
        // Asking without the Info.plist text would stop the app, so only UglyNotch.app asks.
        guard contacts.isEmpty, Bundle.main.object(forInfoDictionaryKey: "NSContactsUsageDescription") != nil else { return }
        let store = CNContactStore()
        store.requestAccess(for: .contacts) { ok, _ in
            guard ok else { return }
            let keys = [CNContactGivenNameKey, CNContactFamilyNameKey, CNContactNicknameKey, CNContactPhoneNumbersKey,
                        CNContactEmailAddressesKey, CNContactThumbnailImageDataKey] as [CNKeyDescriptor]
            var out: [Person] = []
            try? store.enumerateContacts(with: CNContactFetchRequest(keysToFetch: keys)) { c, _ in
                let handles = c.phoneNumbers.map { $0.value.stringValue } + c.emailAddresses.map { $0.value as String }
                guard !handles.isEmpty else { return }
                let full = [c.givenName, c.familyName].filter { !$0.isEmpty }.joined(separator: " ")
                out.append(Person(id: c.identifier, name: full.isEmpty ? (c.nickname.isEmpty ? handles[0] : c.nickname) : full,
                                  handles: handles, image: c.thumbnailImageData.flatMap { NSImage(data: $0) }))
            }
            out.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            DispatchQueue.main.async { self.contacts = out }
        }
    }
    // The longest full name at the start of the text wins, then a first name: "message Mum on my way".
    func person(_ text: String) -> (person: Person, remainder: String)? {
        let t = text.lowercased()
        if let p = contacts.filter({ t.hasPrefix($0.name.lowercased()) }).max(by: { $0.name.count < $1.name.count }) {
            return (p, String(text.dropFirst(p.name.count)).trimmingCharacters(in: .whitespaces))
        }
        for p in contacts {
            if let f = p.name.split(separator: " ").first, t.hasPrefix(f.lowercased()) {
                return (p, String(text.dropFirst(f.count)).trimmingCharacters(in: .whitespaces))
            }
        }
        return nil
    }
    func dial(_ handle: String, video: Bool) {
        let isPhone = handle.contains(where: \.isNumber) && !handle.contains("@")
        let h = isPhone ? handle.filter { "+0123456789".contains($0) } : handle
        let url = video ? "facetime://" + h : (isPhone ? "tel:" + h : "facetime-audio://" + h)
        guard !h.isEmpty, let u = URL(string: url) else { return }
        autoCallUntil = Date().addingTimeInterval(10)   // checkIncoming presses macOS's "Call" button for you
        NSWorkspace.shared.open(u)
    }
    func loadChat(_ p: Person) {
        guard Messages.canRead else { return }
        DispatchQueue.global().async {
            let h = Messages.history(p.handles)
            DispatchQueue.main.async { self.chat = h }
        }
    }
    func message(_ handle: String, _ text: String) {
        func esc(_ s: String) -> String { s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") }
        let src = """
        tell application "Messages"
            try
                set s to 1st account whose service type = iMessage
                send "\(esc(text))" to participant "\(esc(handle))" of s
            on error
                set s to 1st service whose service type = iMessage
                send "\(esc(text))" to buddy "\(esc(handle))" of s
            end try
        end tell
        """
        DispatchQueue.global().async {
            let ok = Self.script(src) != nil
            DispatchQueue.main.async {
                self.show(ok ? HUD(icon: "paperplane.fill", color: .blue, right: "Sent", kind: "msg")
                             : HUD(icon: "exclamationmark.triangle.fill", color: .orange, below: "Couldn't send. Is Messages signed in?", kind: "msg"), for: 2)
            }
        }
    }

    // MARK: Alarms
    var alarms: [Alarm] {
        get { (try? JSONDecoder().decode([Alarm].self, from: Data((UserDefaults.standard.string(forKey: "alarms") ?? "[]").utf8))) ?? [] }
        set {
            UserDefaults.standard.set((try? JSONEncoder().encode(newValue.sorted { $0.minutes < $1.minutes })).flatMap { String(data: $0, encoding: .utf8) } ?? "[]", forKey: "alarms")
            objectWillChange.send()
        }
    }
    func checkAlarms() {
        if let s = snoozeUntil, s <= now, let a = snoozed { snoozeUntil = nil; snoozed = nil; ring(a) }
        let nm = nowMinutes
        guard nm != lastAlarmMinute else { return }
        lastAlarmMinute = nm
        if let a = alarms.first(where: { $0.on && $0.minutes == nm }) { ring(a) }
    }
    func ring(_ a: Alarm) {
        ringing = a; expanded = false
        alarmSound?.stop()
        alarmSound = NSSound(named: "Radar") ?? NSSound(named: "Glass")
        alarmSound?.loops = true
        alarmSound?.play()
    }
    func stopAlarm(snooze: Bool) {
        alarmSound?.stop(); alarmSound = nil
        snoozeUntil = snooze ? Date().addingTimeInterval(9 * 60) : nil
        if !snooze { ringing = nil } else { let a = ringing; ringing = nil; snoozed = a }
    }
    var snoozed: Alarm?

    // MARK: Incoming calls: mirror the macOS call banner (FaceTime, iPhone calls) and press its buttons.
    // Reads Apple's notification banners (and FaceTime's call window) with Accessibility.
    // Incoming calls get Accept/Decline in the island, the "Call" prompt is pressed for you after dialling,
    // and other notifications move into the island (the macOS banner is closed if you choose).
    func checkIncoming() {
        let d = UserDefaults.standard
        let dialling = autoCallUntil > Date()
        guard d.bool(forKey: "callOn") || d.bool(forKey: "notifOn") || dialling, AXIsProcessTrusted() else {
            if incoming != nil { incoming = nil }
            return
        }
        typealias Act = (el: AXUIElement, action: String)
        struct Banner { var el: AXUIElement; var texts: [String] = []; var accept: Act?; var decline: Act?; var callBtn: Act?; var close: Act? }
        func attr(_ e: AXUIElement, _ k: String) -> String {
            var v: CFTypeRef?
            AXUIElementCopyAttributeValue(e, k as CFString, &v)
            return v as? String ?? ""
        }
        func kids(_ e: AXUIElement) -> [AXUIElement] {
            var v: CFTypeRef?
            guard AXUIElementCopyAttributeValue(e, kAXChildrenAttribute as CFString, &v) == .success else { return [] }
            return v as? [AXUIElement] ?? []
        }
        func classify(_ name: String, _ e: AXUIElement, _ action: String, _ b: inout Banner) {
            let n = name.lowercased()
            if n.contains("accept") || n.contains("answer") { b.accept = (e, action) }
            else if n.contains("decline") { b.decline = (e, action) }
            else if n.contains("call") && !n.contains("cancel") { b.callBtn = (e, action) }
            else if n.contains("close") || n.contains("clear") { b.close = (e, action) }
        }
        func fill(_ e: AXUIElement, _ b: inout Banner, _ depth: Int) {
            guard depth < 20 else { return }
            // Newer macOS puts Accept/Decline/Close on the banner as named actions; older versions use buttons.
            var names: CFArray?
            if AXUIElementCopyActionNames(e, &names) == .success, let list = names as? [String] {
                for a in list where !a.hasPrefix("AX") { classify(a, e, a, &b) }
            }
            let role = attr(e, kAXRoleAttribute)
            if role == kAXButtonRole {
                classify(attr(e, kAXTitleAttribute) + " " + attr(e, kAXDescriptionAttribute), e, kAXPressAction, &b)
            } else if role == kAXStaticTextRole {
                let v = attr(e, kAXValueAttribute)
                if !v.isEmpty { b.texts.append(v) }
            }
            for k in kids(e) { fill(k, &b, depth + 1) }
        }
        var banners: [Banner] = []
        func find(_ e: AXUIElement, _ depth: Int, facetime: Bool) {
            guard depth < 14 else { return }
            if attr(e, kAXSubroleAttribute).hasPrefix("AXNotificationCenter") || (facetime && attr(e, kAXRoleAttribute) == kAXWindowRole) {
                var b = Banner(el: e)
                fill(e, &b, 0)
                banners.append(b)
                return
            }
            for k in kids(e) { find(k, depth + 1, facetime: facetime) }
        }
        for id in Self.callApps {
            for app in NSRunningApplication.runningApplications(withBundleIdentifier: id) {
                find(AXUIElementCreateApplication(app.processIdentifier), 0, facetime: id != "com.apple.notificationcenterui")
            }
        }

        // After you dial, macOS asks "Call … using iPhone?": press Call for you.
        if dialling, let c = banners.first(where: { $0.callBtn != nil })?.callBtn {
            AXUIElementPerformAction(c.el, c.action as CFString)
            autoCallUntil = .distantPast
            return
        }
        // A call: Accept and Decline found, or a notification banner whose words say it's a call (its buttons only appear on hover).
        func saysCall(_ b: Banner) -> Bool {
            guard attr(b.el, kAXSubroleAttribute).hasPrefix("AXNotificationCenter") else { return false }
            let t = b.texts.joined(separator: " ").lowercased()
            return ["incoming", "is calling", "facetime audio", "facetime video", "audio call", "video call", "wants to facetime"].contains { t.contains($0) }
        }
        if d.bool(forKey: "callOn"), let c = banners.first(where: { ($0.accept != nil && $0.decline != nil) || saysCall($0) }) {
            acceptEl = c.accept ?? (el: c.el, action: kAXPressAction)   // pressing the call banner itself answers it
            declineEl = c.decline ?? c.close
            let words = c.texts.filter { !["FaceTime", "Phone", "Notification Center"].contains($0) }
            let t = (title: words.first ?? "Incoming call", subtitle: words.dropFirst().first ?? "")
            if incoming?.title != t.title { incoming = t }
            return
        }
        if incoming != nil { incoming = nil }

        // Only notification banners (not FaceTime windows), and only one at a time, so the full list doesn't flood the island.
        let notes = banners.filter { attr($0.el, kAXSubroleAttribute).hasPrefix("AXNotificationCenter") }
        guard d.bool(forKey: "notifOn"), notes.count == 1, let b = notes.first, !b.texts.isEmpty else {
            if notes.isEmpty { lastNotif = "" }
            return
        }
        let key = b.texts.joined(separator: "|")
        guard key != lastNotif else { return }
        lastNotif = key; notifEl = b.el
        let app = NSWorkspace.shared.runningApplications.first { $0.localizedName == b.texts.first }
        let rest = Array(b.texts.dropFirst(app != nil ? 1 : 0))
        var parts: [String] = []
        if let first = rest.first { parts.append(rest.count > 1 ? first + ":" : first) }
        parts += rest.dropFirst()
        let text = parts.joined(separator: " ")
        // The sender's contact photo if we know them, otherwise the app's icon.
        let face = rest.first.flatMap { s in contacts.first { $0.name.caseInsensitiveCompare(s) == .orderedSame }?.image }
        let pic = face ?? app?.icon
        show(HUD(icon: "bell.fill", right: app?.localizedName ?? "now", below: text, kind: "notif", image: pic), for: min(12, 4 + Double(text.count) / 18))
        notifs.insert((app: app?.localizedName ?? "Notification", icon: pic, text: text, date: Date()), at: 0)
        if notifs.count > 30 { notifs.removeLast(notifs.count - 30) }
        if d.bool(forKey: "hideBanners"), let c = b.close { AXUIElementPerformAction(c.el, c.action as CFString) }
    }
    static let callApps = ["com.apple.notificationcenterui", "com.apple.FaceTime", "com.apple.mobilephone", "com.apple.TelephonyUtilities"]

    // Writes what Accessibility sees in the notification and call apps to Downloads, so call detection can be fixed for this Mac.
    func dumpAX() {
        var out = "UglyNotch notification/call layout — \(Date())\nAccessibility allowed: \(AXIsProcessTrusted())\n\n"
        var count = 0
        func attr(_ e: AXUIElement, _ k: String) -> String {
            var v: CFTypeRef?
            AXUIElementCopyAttributeValue(e, k as CFString, &v)
            if let s = v as? String { return s }
            return v.map { "\($0)" } ?? ""
        }
        func kids(_ e: AXUIElement) -> [AXUIElement] {
            var v: CFTypeRef?
            guard AXUIElementCopyAttributeValue(e, kAXChildrenAttribute as CFString, &v) == .success else { return [] }
            return v as? [AXUIElement] ?? []
        }
        func walk(_ e: AXUIElement, _ depth: Int) {
            guard depth < 30, count < 4000 else { return }
            count += 1
            var names: CFArray?
            AXUIElementCopyActionNames(e, &names)
            let acts = (names as? [String] ?? []).map { $0.components(separatedBy: "\n").first ?? $0 }.joined(separator: ", ")
            let line = [attr(e, kAXRoleAttribute), attr(e, kAXSubroleAttribute), "title=" + attr(e, kAXTitleAttribute),
                        "desc=" + attr(e, kAXDescriptionAttribute), "value=" + String(attr(e, kAXValueAttribute).prefix(80)), "actions=[" + acts + "]"]
            out += String(repeating: "  ", count: depth) + line.joined(separator: " | ") + "\n"
            for k in kids(e) { walk(k, depth + 1) }
        }
        for id in Self.callApps {
            let apps = NSRunningApplication.runningApplications(withBundleIdentifier: id)
            if apps.isEmpty { out += "== \(id): not running ==\n\n"; continue }
            for a in apps { out += "== \(id) ==\n"; walk(AXUIElementCreateApplication(a.processIdentifier), 0); out += "\n" }
        }
        let u = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0].appendingPathComponent("UglyNotch call layout.txt")
        try? out.write(to: u, atomically: true, encoding: .utf8)
        NSWorkspace.shared.activateFileViewerSelecting([u])
        show(HUD(icon: "doc.text.magnifyingglass", right: "Saved", below: "UglyNotch call layout.txt is in Downloads", kind: "dump"), for: 3)
    }

    func openNotif() {
        if let e = notifEl { AXUIElementPerformAction(e, kAXPressAction as CFString) }
        hud = nil
    }
    func answer(_ yes: Bool) {
        if let a = yes ? acceptEl : declineEl { AXUIElementPerformAction(a.el, a.action as CFString) }
        incoming = nil
    }
    func toggleMic() { micMuted.toggle(); Sys.setInputMuted(micMuted) }

    // MARK: Shelf feeds: new screenshots and anything copied
    func startFeeds() {
        shotQuery.predicate = NSPredicate(format: "kMDItemIsScreenCapture == 1")
        shotQuery.searchScopes = [NSMetadataQueryUserHomeScope]
        NotificationCenter.default.addObserver(forName: .NSMetadataQueryDidUpdate, object: shotQuery, queue: .main) { [weak self] n in
            guard let self, UserDefaults.standard.bool(forKey: "shotsToShelf") else { return }
            let added = (n.userInfo?[NSMetadataQueryUpdateAddedItemsKey] as? [NSMetadataItem]) ?? []
            let urls = added.compactMap { ($0.value(forAttribute: NSMetadataItemPathKey) as? String).map { URL(fileURLWithPath: $0) } }
            guard !urls.isEmpty else { return }
            self.addToShelf(urls)
            self.show(HUD(icon: "camera.viewfinder", right: "Shelf", kind: "shelf"), for: 1.5)
        }
        shotQuery.start()
    }
    func checkClipboard() {
        let pb = NSPasteboard.general
        guard pb.changeCount != pbCount else { return }
        pbCount = pb.changeCount
        guard UserDefaults.standard.bool(forKey: "clipToShelf") else { return }
        let types = (pb.types ?? []).map(\.rawValue)
        // Never keep passwords: password managers mark them concealed or transient.
        if types.contains(where: { $0.hasPrefix("org.nspasteboard.") || $0.contains("onepassword") }) { return }
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            addToShelf(urls); return
        }
        if types.contains(NSPasteboard.PasteboardType.png.rawValue) || types.contains(NSPasteboard.PasteboardType.tiff.rawValue),
           let img = NSImage(pasteboard: pb), let tiff = img.tiffRepresentation,
           let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
            let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("UglyNotch/Clipboard")
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let df = DateFormatter(); df.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
            let u = dir.appendingPathComponent("Copied image \(df.string(from: Date())).png")
            if (try? png.write(to: u)) != nil { addToShelf([u]) }
            return
        }
        if let str = pb.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines), !str.isEmpty {
            clips.removeAll { $0 == str }
            clips.insert(str, at: 0)
            if clips.count > 20 { clips.removeLast(clips.count - 20) }
        }
    }
    func copyClip(_ str: String) {
        let pb = NSPasteboard.general
        pb.clearContents(); pb.setString(str, forType: .string)
        pbCount = pb.changeCount
        show(HUD(icon: "doc.on.clipboard", right: "Copied", kind: "copied"), for: 1.2)
    }

    // MARK: Calls (any app using the microphone: FaceTime, Discord, Zoom, Teams…)
    func checkCall() {
        guard UserDefaults.standard.bool(forKey: "callOn") else { if call != nil { call = nil }; return }
        let app = Sys.micPIDs().lazy.compactMap { Self.outerApp($0) }.first
        if let a = app {
            if call?.url != a.url { call = (name: a.name, icon: a.icon, url: a.url, since: Date()) }
        } else if call != nil { call = nil }
    }
    // Helper processes (e.g. "Discord Helper") belong to the app bundle that contains them.
    static func outerApp(_ pid: pid_t) -> (name: String, icon: NSImage, url: URL)? {
        guard pid != getpid(), let path = NSRunningApplication(processIdentifier: pid)?.bundleURL?.path else { return nil }
        let outer = path.range(of: ".app/").map { String(path[..<$0.lowerBound]) + ".app" } ?? path
        let name = FileManager.default.displayName(atPath: outer).replacingOccurrences(of: ".app", with: "")
        return (name: name, icon: NSWorkspace.shared.icon(forFile: outer), url: URL(fileURLWithPath: outer))
    }

    func elapsed(at date: Date) -> Double {
        let e = pos + (playing ? date.timeIntervalSince(posAt) : 0)
        return duration > 0 ? min(duration, e) : e
    }
    func lyricIndex(at date: Date) -> Int? { lyrics.lastIndex { $0.t <= elapsed(at: date) + 0.3 } }

    // MARK: Windows hidden in the notch
    func restore(_ w: Stashed) {
        AXUIElementSetAttributeValue(w.el, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        AXUIElementPerformAction(w.el, kAXRaiseAction as CFString)
        NSRunningApplication(processIdentifier: w.pid)?.activate()
        stash.removeAll { $0.id == w.id }
    }

    func control(_ cmd: String) {
        if viaAPI {
            switch cmd {
            case "playpause":
                spotify.send("PUT", playing ? "/me/player/pause" : "/me/player/play")
                pos = elapsed; posAt = Date(); playing.toggle()
            case "next track": spotify.send("POST", "/me/player/next")
            default: spotify.send("POST", "/me/player/previous")
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { self.pollSpotify() }
        } else if !player.isEmpty {
            run("tell application \"\(player)\" to \(cmd)")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self.pollLocal() }
        }
    }
    // One button, three states like Spotify: off → shuffle → repeat → off.
    func cycleMode() {
        let (sh, rp) = !shuffle && !repeatOn ? (true, false) : shuffle ? (false, true) : (false, false)
        shuffle = sh; repeatOn = rp
        modeHoldUntil = Date().addingTimeInterval(6)
        if viaAPI {
            spotify.send("PUT", "/me/player/shuffle?state=\(sh)")
            spotify.send("PUT", "/me/player/repeat?state=\(rp ? "context" : "off")")
        } else if player == "Spotify" {
            run("tell application \"Spotify\"\nset shuffling to \(sh)\nset repeating to \(rp)\nend tell")
        } else if player == "Music" {
            run("tell application \"Music\"\nset shuffle enabled to \(sh)\nset song repeat to \(rp ? "all" : "off")\nend tell")
        }
    }
    func toggleLike() {
        liked.toggle()
        if viaAPI { spotify.send(liked ? "PUT" : "DELETE", "/me/library?uris=\(Self.enc(openURI))") }
        else if player == "Music" {
            run("tell application \"Music\"\ntry\nset favorited of current track to \(liked)\non error\nset loved of current track to \(liked)\nend try\nend tell")
        }
    }
    func seek(_ t: Double) {
        pos = t; posAt = Date()
        if viaAPI { spotify.send("PUT", "/me/player/seek?position_ms=\(Int(t * 1000))") }
        else if !player.isEmpty { run("tell application \"\(player)\" to set player position to \(t)") }
    }
    func play(_ f: Fav) {
        if viaAPI { spotify.send("PUT", "/me/player/play", body: f.uri.contains(":track:") ? ["uris": [f.uri]] : ["context_uri": f.uri]) }
        else { run("tell application \"Spotify\" to play track \"\(f.uri)\"") }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.tick() }
    }
    func run(_ s: String) { DispatchQueue.global().async { _ = Self.script(s) } }
    static func enc(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? s }

    // Click on the cover: open whatever is playing.
    func openCurrent() {
        if viaAPI, let u = URL(string: openURI), !openURI.isEmpty {
            if NSWorkspace.shared.urlForApplication(toOpen: u) != nil { NSWorkspace.shared.open(u) }
            else if let w = URL(string: "https://open.spotify.com/track/" + trackID) { NSWorkspace.shared.open(w) }
        } else if !player.isEmpty {
            run("tell application \"\(player)\" to activate")
        }
    }

    static func script(_ s: String) -> NSAppleEventDescriptor? {
        var e: NSDictionary?
        guard let sc = NSAppleScript(source: s) else { return nil }
        let d: NSAppleEventDescriptor? = sc.executeAndReturnError(&e)
        return e == nil ? d : nil
    }
}

extension Color {
    init(hex: String) {
        var v: UInt64 = 0
        Scanner(string: String(hex.dropFirst())).scanHexInt64(&v)
        self.init(red: Double(v >> 16 & 255) / 255, green: Double(v >> 8 & 255) / 255, blue: Double(v & 255) / 255)
    }
    var hex: String {
        let c = NSColor(self).usingColorSpace(.sRGB) ?? .black
        return String(format: "#%02X%02X%02X", Int(c.redComponent * 255), Int(c.greenComponent * 255), Int(c.blueComponent * 255))
    }
}

// MARK: - Small views

struct TW: PreferenceKey { static let defaultValue: CGFloat = 0; static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) } }
struct CW: PreferenceKey { static let defaultValue: CGFloat = 0; static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) } }

// Text that scrolls (pause, then loop) only when it doesn't fit.
struct Marquee: View {
    let text: String
    var size: CGFloat = 15
    var weight: Font.Weight = .regular
    var dim = 1.0
    @State var tw: CGFloat = 0
    @State var cw: CGFloat = 0
    @State var start = Date()

    var body: some View {
        let label = Text(text).font(.system(size: size, weight: weight)).lineLimit(1).fixedSize().opacity(dim)
        let gap: CGFloat = 32, speed = 35.0, pause = 2.0
        Color.clear.frame(height: size * 1.35)
            .background(GeometryReader { g in Color.clear.preference(key: CW.self, value: g.size.width) })
            .background(label.hidden().background(GeometryReader { g in Color.clear.preference(key: TW.self, value: g.size.width) }))
            .overlay(alignment: .leading) {
                if tw > cw + 1, cw > 0 {
                    TimelineView(.animation) { t in
                        let loop = pause + Double(tw + gap) / speed
                        let p = t.date.timeIntervalSince(start).truncatingRemainder(dividingBy: loop)
                        HStack(spacing: gap) { label; label }.offset(x: -CGFloat(max(0, p - pause) * speed))
                    }
                } else { label }
            }
            .clipped()
            .onPreferenceChange(TW.self) { tw = $0 }
            .onPreferenceChange(CW.self) { cw = $0 }
            .onChange(of: text) { _, _ in start = Date() }
    }
}

struct Bars: View {   // fake audio waveform, like the iPhone's
    var animate: Bool
    var color: Color = .green
    var body: some View {
        TimelineView(.animation(paused: !animate)) { t in
            HStack(spacing: 2.5) {
                ForEach(0..<4) { i in
                    Capsule().frame(width: 3, height: animate ? 4 + 12 * abs(sin(t.date.timeIntervalSinceReferenceDate * 4 + Double(i) * 1.3)) : 4)
                }
            }.frame(height: 16).foregroundStyle(color)
        }
    }
}

// MARK: - Island

// The island's outline: rounded at the bottom, and curving outwards into the top edge of the screen so it looks attached.
struct IslandShape: Shape {
    var radius: CGFloat
    var flare: CGFloat
    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(radius, flare) }
        set { radius = newValue.first; flare = newValue.second }
    }
    func path(in r: CGRect) -> Path {
        let f = max(0, min(flare, r.height / 2, r.width / 4))
        let rad = max(0, min(radius, (r.width - 2 * f) / 2, r.height - f))
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addQuadCurve(to: CGPoint(x: r.minX + f, y: r.minY + f), control: CGPoint(x: r.minX + f, y: r.minY))
        p.addLine(to: CGPoint(x: r.minX + f, y: r.maxY - rad))
        p.addQuadCurve(to: CGPoint(x: r.minX + f + rad, y: r.maxY), control: CGPoint(x: r.minX + f, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX - f - rad, y: r.maxY))
        p.addQuadCurve(to: CGPoint(x: r.maxX - f, y: r.maxY - rad), control: CGPoint(x: r.maxX - f, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX - f, y: r.minY + f))
        p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.minY), control: CGPoint(x: r.maxX - f, y: r.minY))
        p.closeSubpath()
        return p
    }
}

// The same idea for a bar attached to the right edge of the screen (mirrored for the left).
struct EdgeTab: Shape {
    var flare: CGFloat = 12
    var radius: CGFloat = 18
    func path(in r: CGRect) -> Path {
        let f = flare, rad = radius
        var p = Path()
        p.move(to: CGPoint(x: r.maxX, y: r.minY))
        p.addQuadCurve(to: CGPoint(x: r.maxX - f, y: r.minY + f), control: CGPoint(x: r.maxX, y: r.minY + f))
        p.addLine(to: CGPoint(x: r.minX + rad, y: r.minY + f))
        p.addQuadCurve(to: CGPoint(x: r.minX, y: r.minY + f + rad), control: CGPoint(x: r.minX, y: r.minY + f))
        p.addLine(to: CGPoint(x: r.minX, y: r.maxY - f - rad))
        p.addQuadCurve(to: CGPoint(x: r.minX + rad, y: r.maxY - f), control: CGPoint(x: r.minX, y: r.maxY - f))
        p.addLine(to: CGPoint(x: r.maxX - f, y: r.maxY - f))
        p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.maxY), control: CGPoint(x: r.maxX, y: r.maxY - f))
        p.closeSubpath()
        return p
    }
}

// Volume / brightness as a tall bar attached to the side of the screen.
struct SideHUDView: View {
    @ObservedObject var m: Model
    @AppStorage("volumeSide") var side = "right"
    var body: some View {
        let right = side != "left"
        ZStack {
            if let h = m.sideHUD {
                VStack(spacing: 10) {
                    Text(h.right).font(.system(size: 10, weight: .semibold).monospacedDigit()).minimumScaleFactor(0.6).lineLimit(1)
                    GeometryReader { g in
                        ZStack(alignment: .bottom) {
                            Capsule().fill(.white.opacity(0.22))
                            Capsule().fill(.white).frame(height: max(6, g.size.height * (h.level ?? 0)))
                                .animation(.easeOut(duration: 0.12), value: h.level)
                        }
                        .contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 0).onChanged { v in m.setLevel(min(1, max(0, 1 - v.location.y / g.size.height))) })
                    }
                    .frame(width: 8)
                    Image(systemName: h.icon).font(.system(size: 13, weight: .semibold))
                }
                .padding(.vertical, 30)
                .frame(width: 44)
                .padding(right ? .trailing : .leading, 4)
                .frame(width: 52, height: 250)
                .foregroundStyle(.white)
                .background { EdgeTab().scale(x: right ? 1 : -1, y: 1).fill(Color.black) }
                .transition(.move(edge: right ? .trailing : .leading))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: right ? .trailing : .leading)
        .animation(.spring(response: 0.4, dampingFraction: 0.8), value: m.sideHUD != nil)
    }
}


// Behind-window blur for Macs without Liquid Glass (SwiftUI materials can't see through a clear window).
struct VisualEffect: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView(); v.blendingMode = .behindWindow; v.material = .hudWindow; v.state = .active; return v
    }
    func updateNSView(_ v: NSVisualEffectView, context: Context) {}
}

// Straight level bar; drag it for an exact value.
struct LevelBar: View {
    var value: Double
    var set: (Double) -> Void
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.22))
                Capsule().fill(.white).frame(width: max(6, g.size.width * value))
                    .animation(.easeOut(duration: 0.12), value: value)
            }
            .frame(height: 6).frame(maxHeight: .infinity).contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { set(min(1, max(0, $0.location.x / g.size.width))) })
        }.frame(height: 14)
    }
}

struct IslandView: View {
    @ObservedObject var m: Model
    @AppStorage("style") var style = "solid"
    @AppStorage("hex") var hex = "#000000"
    @AppStorage("opacity") var opacity = 1.0
    @AppStorage("radius") var radius = 36.0
    @AppStorage("smallRadius") var smallRadius = 10.0
    @AppStorage("glassVariant") var glassVariant = "clear"
    @AppStorage("glassHex") var glassHex = "#000000"
    @AppStorage("glassTint") var glassTint = 0.0
    @AppStorage("shadow") var shadow = true
    @AppStorage("idleExtra") var idleExtra = 20.0
    @AppStorage("idleExtraH") var idleExtraH = 2.0
    @AppStorage("sideW") var sideW = 52.0
    @AppStorage("expW") var expW = 440.0
    @AppStorage("expH") var expH = 200.0
    @AppStorage("clickOpens") var clickOpens = false
    @AppStorage("openOnHover") var openOnHover = true
    @AppStorage("showArt") var showArt = true
    @AppStorage("showBars") var showBars = true
    @AppStorage("barHex") var barHex = "#30D158"
    @AppStorage("scrollTitles") var scrollTitles = true
    @AppStorage("showDevice") var showDevice = true
    @AppStorage("showLyrics") var showLyrics = true
    @AppStorage("showStats") var showStats = true
    @AppStorage("playlists") var playlistsJSON = "[]"
    @AppStorage("timerMins") var timerMins = 5.0
    @State var scrub: Double?
    @State var dropping = false
    @State var newAlarm = Calendar.current.date(bySettingHour: 7, minute: 0, second: 0, of: Date()) ?? Date()
    @AppStorage("tabLeft") var tabLeft = "music,timer,shelf"
    @AppStorage("flare") var flare = 10.0
    @AppStorage("haptics") var haptics = true
    @AppStorage("notifOn") var notifOn = true
    @AppStorage("hideBanners") var hideBanners = true
    @AppStorage("callOn") var callOn = true
    @AppStorage("hudVolume") var hudVolume = true
    @AppStorage("snapOn") var snapOn = true
    @AppStorage("shotsToShelf") var shotsToShelf = true
    @AppStorage("clipToShelf") var clipToShelf = true
    @AppStorage("schedOn") var schedOn = true
    @AppStorage("panicOn") var panicOn = true
    @AppStorage("lockPlayer") var lockPlayer = true
    @AppStorage("lockLyrics") var lockLyrics = true
    @AppStorage("tabRight") var tabRight = "weather,ask,schedule"
    @State var askText = ""
    @State var schedDay = Date()
    @State var schedMonth = Date()
    @State var contactQuery = ""
    @State var openChat: Person?
    @State var showKeypad = false
    @State var dialed = ""
    @State var composeText = ""
    @FocusState var focused: Bool

    var body: some View {
        let s = m.size
        let r = m.expanded || m.hud?.tall == true ? radius : smallRadius
        let f = m.expanded || m.hud != nil || m.active ? flare : min(flare, 6)
        let shape = IslandShape(radius: r, flare: f)
        content
            .frame(width: s.width, height: s.height, alignment: .top)
            .frame(width: s.width + 2 * f, height: s.height, alignment: .top)
            .background { background(shape) }
            .clipShape(shape)
            .contentShape(shape)
            .shadow(color: .black.opacity(shadow && (m.expanded || m.hud != nil) ? 0.45 : 0), radius: 14, y: 6)
            .onTapGesture {
                if m.hud?.kind == "notif" { m.openNotif() }
                else if !m.expanded { if !openOnHover { m.expanded = true } }
                else if clickOpens && m.tab == .music { m.openCurrent() }
                else if m.tab != .map { m.tab = .home }   // clicking the island's background shows every feature (not while using the map)
            }
            // Drag files onto the notch to put them on the shelf.
            .onDrop(of: [UTType.fileURL], isTargeted: $dropping) { providers in
                for p in providers {
                    _ = p.loadObject(ofClass: URL.self) { u, _ in if let u { DispatchQueue.main.async { m.addToShelf([u]) } } }
                }
                return true
            }
            .onChange(of: dropping) { _, on in if on { m.tab = .shelf; m.expanded = true } }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .ignoresSafeArea()
            // One spring drives size and content together, close to the iOS feel.
            .animation(.spring(response: 0.5, dampingFraction: 0.78), value: m.size)
    }

    var isGlass: Bool { style == "glass" || style == "mixed" }
    var bar: Color { Color(hex: barHex) }
    var notchBlock: CGFloat { m.notchW + idleExtra }

    @ViewBuilder func background(_ shape: IslandShape) -> some View {
        switch style {
        case "glass": glass(shape)
        case "mixed":
            // Solid black across the full width over the notch, fading into glass further down.
            let h = max(m.size.height, 1)
            glass(shape).overlay {
                LinearGradient(stops: [.init(color: .black, location: 0),
                                       .init(color: .black, location: min(1, m.notchH / h)),
                                       .init(color: .clear, location: min(1, (m.notchH + 50) / h))],
                               startPoint: .top, endPoint: .bottom)
            }
        case "album": shape.fill(m.artColor ?? .black).animation(.easeInOut(duration: 0.6), value: m.artColor)
        default: shape.fill(Color(hex: hex).opacity(opacity))
        }
    }

    func glass(_ shape: IslandShape) -> some View {
        Color.clear.modifier(Glassy(shape: AnyShape(shape), clear: glassVariant == "clear",
                                    tint: glassTint > 0 ? Color(hex: glassHex).opacity(glassTint) : nil))
    }

    @ViewBuilder var content: some View {
        Group {
            if m.snapMode {
                snapView.transition(.blurReplace)
            } else if let a = m.ringing {
                alarmView(a).transition(.blurReplace)
            } else if let c = m.incoming {
                incomingView(c).transition(.blurReplace)
            } else if let h = m.hud {
                hudView(h).transition(.blurReplace)
            } else if m.expanded {
                expanded.transition(.blurReplace.combined(with: .scale(0.8, anchor: .top)))
            } else if m.active {
                strip { compactLeft } right: { compactRight }.transition(.blurReplace)
            }
        }
        .foregroundStyle(.white)
        .shadow(color: .black.opacity(isGlass ? 0.35 : 0), radius: 2)
    }

    @ViewBuilder var compactLeft: some View {
        if let c = m.call { Image(nsImage: c.icon).resizable().frame(width: 20, height: 20) }
        else if m.playing && showArt { cover(min(24, m.notchH - 8)) }
        else if m.timerOn { Image(systemName: "timer").font(.system(size: 13, weight: .semibold)).foregroundStyle(.orange) }
        else if m.swStart != nil { Image(systemName: "stopwatch").font(.system(size: 13, weight: .semibold)).foregroundStyle(bar) }
    }
    @ViewBuilder var compactRight: some View {
        if let c = m.call {
            TimelineView(.periodic(from: .now, by: 1)) { t in
                HStack(spacing: 4) {
                    Image(systemName: "mic.fill").font(.system(size: 10, weight: .bold))
                    Text(clock(t.date.timeIntervalSince(c.since))).font(.system(size: 12, weight: .semibold).monospacedDigit())
                }.foregroundStyle(.green)
            }
        } else if m.timerOn {
            TimelineView(.periodic(from: .now, by: 0.5)) { t in
                Text(clock(m.timerLeft(t.date))).font(.system(size: 12, weight: .semibold).monospacedDigit()).foregroundStyle(.orange)
            }
        } else if m.swStart != nil {
            TimelineView(.periodic(from: .now, by: 0.5)) { t in
                Text(clock(m.swTime(t.date))).font(.system(size: 12, weight: .semibold).monospacedDigit()).foregroundStyle(bar)
            }
        } else if showBars { Bars(animate: m.playing, color: bar) }
    }

    // The row at notch height: nothing ever goes in the middle block, which sits over the notch.
    func strip<L: View, R: View>(@ViewBuilder _ left: () -> L, @ViewBuilder right: () -> R) -> some View {
        HStack(spacing: 0) {
            left().frame(maxWidth: .infinity).clipped()
            Color.clear.frame(width: notchBlock)
            right().frame(maxWidth: .infinity).clipped()
        }.frame(height: m.notchH)
    }

    func hudView(_ h: HUD) -> some View {
        VStack(spacing: 8) {
            strip {
                if let img = h.image { Image(nsImage: img).resizable().scaledToFill().frame(width: 20, height: 20).clipShape(RoundedRectangle(cornerRadius: h.kind == "notif" ? 10 : 5)) }
                else { Image(systemName: h.icon).font(.system(size: 14, weight: .semibold)).symbolRenderingMode(h.multi ? .multicolor : .monochrome).foregroundStyle(h.color) }
            } right: { Text(h.right).font(.system(size: 13, weight: .semibold).monospacedDigit()).foregroundStyle(h.color) }
            if let lv = h.level { LevelBar(value: lv) { m.setLevel($0) }.padding(.horizontal, 22) }
            else if !h.below.isEmpty {
                if h.kind == "notif" { Marquee(text: h.below, size: 12, weight: .medium, dim: 0.9).padding(.horizontal, 16) }
                else { Text(h.below).font(.system(size: 12, weight: .medium)).opacity(0.85).lineLimit(1).padding(.horizontal, 16) }
            }
        }
    }

    var expanded: some View {
        VStack(spacing: 8) {
            // Notch row: three tabs hugging each outer edge, nothing in the middle.
            strip { tabIcons(Tab.left).frame(maxWidth: .infinity, alignment: .leading) } right: { tabIcons(Tab.right).frame(maxWidth: .infinity, alignment: .trailing) }
            if let c = m.call { callBar(c) }
            switch m.tab {
            case .home: homePage
            case .music: musicPage
            case .timer: timerPage
            case .shelf: shelfPage
            case .weather: weatherPage
            case .schedule: schedulePage
            case .ask: askPage
            case .contacts: contactsPage
            case .alerts: alertsPage
            case .settings: settingsPage
            case .map: MapPage(m: m, focus: $focused)
            case .sports: SportsPage(focus: $focused, accent: bar)
            }
        }
        .padding(.horizontal, 18).padding(.bottom, 14)
        .onChange(of: focused) { _, f in m.typing = f }
        .animation(.easeInOut(duration: 0.2), value: m.tab)
    }

    func tabIcons(_ tabs: [Tab]) -> some View {
        HStack(spacing: 2) {
            ForEach(tabs, id: \.self) { t in
                Button { m.tab = t } label: {
                    Image(systemName: t.icon).font(.system(size: 12, weight: .semibold))
                        .frame(width: 30, height: 24)
                        .background(Color.white.opacity(m.tab == t ? 0.18 : 0), in: Capsule())
                        .opacity(m.tab == t ? 1 : 0.5)
                        .contentShape(Rectangle())
                }.buttonStyle(.plain).help(t.title)
            }
        }
    }

    func callBar(_ c: (name: String, icon: NSImage, url: URL, since: Date)) -> some View {
        HStack(spacing: 10) {
            Image(nsImage: c.icon).resizable().frame(width: 22, height: 22)
            VStack(alignment: .leading, spacing: 0) {
                Text(c.name).font(.system(size: 12, weight: .semibold))
                TimelineView(.periodic(from: .now, by: 1)) { t in
                    Text(clock(t.date.timeIntervalSince(c.since))).font(.system(size: 11).monospacedDigit()).foregroundStyle(.green)
                }
            }
            Spacer()
            roundBtn(m.micMuted ? "mic.slash.fill" : "mic.fill", tint: m.micMuted ? .red : .white) { m.toggleMic() }
            roundBtn("arrow.up.forward.app", tint: .green) { NSWorkspace.shared.open(c.url) }
        }
        .padding(.horizontal, 10).frame(height: 40)
        .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    func alarmView(_ a: Alarm) -> some View {
        VStack(spacing: 8) {
            strip { Image(systemName: "alarm.fill").font(.system(size: 14, weight: .semibold)).foregroundStyle(.orange).symbolEffect(.pulse, options: .repeating) } right: { Text(Model.hm(a.minutes)).font(.system(size: 13, weight: .semibold).monospacedDigit()).foregroundStyle(.orange) }
            Text(a.label.isEmpty ? "Alarm" : a.label).font(.system(size: 15, weight: .semibold))
            HStack(spacing: 10) {
                Button { m.stopAlarm(snooze: true) } label: {
                    Text("Snooze").font(.system(size: 13, weight: .semibold)).frame(maxWidth: .infinity, minHeight: 30)
                        .background(.white.opacity(0.15), in: Capsule())
                }.buttonStyle(.plain)
                Button { m.stopAlarm(snooze: false) } label: {
                    Text("Stop").font(.system(size: 13, weight: .semibold)).foregroundStyle(.black).frame(maxWidth: .infinity, minHeight: 30)
                        .background(Color.orange, in: Capsule())
                }.buttonStyle(.plain)
            }.padding(.horizontal, 22)
        }
    }

    func incomingView(_ c: (title: String, subtitle: String)) -> some View {
        VStack(spacing: 6) {
            strip { Image(systemName: "phone.fill").font(.system(size: 13, weight: .semibold)).foregroundStyle(.green).symbolEffect(.pulse, options: .repeating) } right: { Text("Incoming").font(.system(size: 12, weight: .semibold)).foregroundStyle(.green) }
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(c.title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                    if !c.subtitle.isEmpty { Text(c.subtitle).font(.caption).opacity(0.6).lineLimit(1) }
                }
                Spacer()
                Button { m.answer(false) } label: {
                    Image(systemName: "phone.down.fill").font(.system(size: 15, weight: .bold)).frame(width: 40, height: 40).background(Color.red, in: Circle())
                }.buttonStyle(.plain).help("Decline")
                Button { m.answer(true) } label: {
                    Image(systemName: "phone.fill").font(.system(size: 15, weight: .bold)).frame(width: 40, height: 40).background(Color.green, in: Circle())
                }.buttonStyle(.plain).help("Accept")
            }.padding(.horizontal, 18)
        }
    }

    @ViewBuilder var weatherPage: some View {
        if let w = m.wx {
            HStack(spacing: 10) {
                Image(systemName: w.icon).symbolRenderingMode(.multicolor).font(.system(size: 30))
                VStack(alignment: .leading, spacing: 0) {
                    Text("\(w.temp)°").font(.system(size: 26, weight: .semibold, design: .rounded))
                    Text("\(w.text)  ·  \(w.name)").font(.caption).opacity(0.6).lineLimit(1)
                }
                Spacer()
                Text("H \(w.hi)°   L \(w.lo)°").font(.caption.weight(.semibold)).opacity(0.7)
            }
            HStack(spacing: 0) {
                ForEach(Array(w.days.enumerated()), id: \.offset) { i, d in
                    VStack(spacing: 4) {
                        Text(i == 0 ? "Today" : d.date.formatted(.dateTime.weekday(.abbreviated))).font(.caption2.weight(.semibold)).opacity(0.6)
                        Image(systemName: d.icon).symbolRenderingMode(.multicolor).font(.system(size: 16)).frame(height: 20)
                        Text("\(d.hi)°").font(.caption.weight(.semibold))
                        Text("\(d.lo)°").font(.caption).opacity(0.5)
                    }.frame(maxWidth: .infinity)
                }
            }
        } else {
            VStack(spacing: 6) {
                Image(systemName: "cloud.sun").font(.title2).opacity(0.4)
                Text("Add your city in Settings → Tools").font(.callout).opacity(0.5)
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // Shown while a window is being dragged near the notch: drop it on a layout.
    var snapView: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: m.notchH)
            Text(m.snapHover.map { $0 < Model.layouts.count ? Model.layouts[$0].name : "Tuck into the notch" } ?? "Drop the window on a layout")
                .font(.system(size: 11, weight: .semibold)).opacity(0.8).frame(height: 30)
            HStack(spacing: 8) {
                ForEach(0...Model.layouts.count, id: \.self) { i in
                    let on = m.snapHover == i
                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.white.opacity(on ? 0.95 : 0.35), lineWidth: 1.5)
                        if i < Model.layouts.count {
                            let l = Model.layouts[i]
                            RoundedRectangle(cornerRadius: 4, style: .continuous).fill(on ? bar : Color.white.opacity(0.45))
                                .frame(width: 42 * l.w, height: 28).offset(x: 4 + 42 * l.x)
                        } else {
                            Image(systemName: "rectangle.on.rectangle").font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(on ? bar : Color.white.opacity(0.75)).frame(maxWidth: .infinity)
                        }
                    }
                    .frame(width: 50, height: 36)
                    .scaleEffect(on ? 1.1 : 1).animation(.spring(duration: 0.2), value: on)
                }
            }
            Spacer(minLength: 0)
        }
    }

    // Pages that aren't in the top bar; tap one to open it.
    @ViewBuilder var homePage: some View {
        if Tab.overview.isEmpty {
            Text("Every page is in the top bar. Move some to the overview in Settings → Layout.")
                .font(.callout).opacity(0.5).multilineTextAlignment(.center).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            HStack(spacing: 8) {
                ForEach(Tab.overview, id: \.self) { t in
                    Button { m.tab = t } label: {
                        VStack(spacing: 6) {
                            Image(systemName: t.icon).font(.system(size: 18, weight: .semibold)).frame(height: 22)
                            Text(t.title).font(.system(size: 11, weight: .semibold)).lineLimit(1)
                            Text(status(t)).font(.system(size: 10)).opacity(0.55).lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }.frame(maxHeight: .infinity)
        }
    }
    func status(_ t: Tab) -> String {
        switch t {
        case .music: return m.hasTrack ? m.title : "Not playing"
        case .timer: return m.timerOn ? clock(m.timerLeft()) : m.swOn ? clock(m.swTime()) : m.alarms.first(where: \.on).map { "⏰ " + Model.hm($0.minutes) } ?? "Ready"
        case .shelf: return m.shelf.count + m.stash.count == 0 ? "Empty" : "\(m.shelf.count + m.stash.count) items"
        case .weather: return m.wx.map { "\($0.temp)°" } ?? "Set city"
        case .ask: return "Type a command"
        case .contacts: return m.contacts.isEmpty ? "Call or message" : "\(m.contacts.count) people"
        case .alerts: return m.notifs.isEmpty ? "None" : "\(m.notifs.count) recent"
        case .settings: return "Quick toggles"
        case .map: return "Directions"
        case .sports: return "NBA · Premier League"
        case .schedule: return m.nextItem.map { $0.title + " " + $0.start.formatted(date: .omitted, time: .shortened) } ?? "Nothing on"
        case .home: return ""
        }
    }

    // Quick settings inside the island; everything else is one click away.
    var settingsPage: some View {
        ScrollView(.vertical, showsIndicators: true) {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Style").font(.system(size: 12))
                    Spacer()
                    Picker("", selection: $style) {
                        Text("Solid").tag("solid"); Text("Glass").tag("glass"); Text("Fade").tag("mixed"); Text("Album").tag("album")
                    }.pickerStyle(.segmented).labelsHidden().frame(width: 230).controlSize(.small)
                }.padding(.horizontal, 10).padding(.vertical, 4)
                qs("Open on hover", $openOnHover)
                qs("Haptic when it opens", $haptics)
                qs("Synced lyrics", $showLyrics)
                qs("Notifications in the island", $notifOn)
                qs("Hide the macOS banner", $hideBanners)
                qs("Calls", $callOn)
                qs("Volume and brightness", $hudVolume)
                qs("Window snapping", $snapOn)
                qs("Screenshots to the Shelf", $shotsToShelf)
                qs("Copied items to the Shelf", $clipToShelf)
                qs("Class and event reminders", $schedOn)
                qs("Panic keys", $panicOn)
                qs("Lock screen player", $lockPlayer)
                qs("Lock screen lyrics", $lockLyrics)
                HStack {
                    Spacer()
                    pill("All Settings", "gearshape") { (NSApp.delegate as? App)?.showSettings(nil) }
                    Spacer()
                }.padding(.top, 4)
            }
        }
    }
    func qs(_ title: String, _ b: Binding<Bool>) -> some View {
        Toggle(isOn: b) { Text(title).font(.system(size: 12)) }
            .toggleStyle(.switch).controlSize(.mini).tint(bar)
            .padding(.horizontal, 10).padding(.vertical, 4)
            .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    // Schedule: the chosen day's classes and events on the left, a month calendar on the right.
    var schedulePage: some View {
        let items = m.agenda(schedDay), now = Date(), cal = Calendar.current
        let allDay = m.calEvents.filter { $0.allDay && cal.isDate($0.start, inSameDayAs: schedDay) }
        return HStack(alignment: .top, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    dayArrow("chevron.left") { schedDay = cal.date(byAdding: .day, value: -1, to: schedDay) ?? schedDay }
                    VStack(alignment: .leading, spacing: 0) {
                        Text(cal.isDateInToday(schedDay) ? "Today" : cal.isDateInTomorrow(schedDay) ? "Tomorrow" : cal.isDateInYesterday(schedDay) ? "Yesterday"
                             : schedDay.formatted(.dateTime.weekday(.wide)))
                            .font(.system(size: 13, weight: .semibold))
                        Text(schedDay.formatted(.dateTime.day().month(.wide)) + (m.lessons.isEmpty ? "" : "  ·  Week \(m.week(schedDay))"))
                            .font(.system(size: 10)).opacity(0.55)
                    }
                    dayArrow("chevron.right") { schedDay = cal.date(byAdding: .day, value: 1, to: schedDay) ?? schedDay }
                    Spacer()
                    if !cal.isDateInToday(schedDay) { pill("Today", "arrow.uturn.backward") { schedDay = Date() } }
                }
                if !allDay.isEmpty {
                    Text(allDay.map(\.title).joined(separator: "  ·  ")).font(.system(size: 11, weight: .medium)).lineLimit(1)
                        .padding(.horizontal, 8).padding(.vertical, 3).background(Color.purple.opacity(0.3), in: Capsule())
                }
                if items.isEmpty {
                    Text(m.lessons.isEmpty && m.calEvents.isEmpty ? "Add your Compass link or timetable in Settings → Students." : "Nothing on this day.")
                        .font(.callout).opacity(0.5).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(spacing: 4) {
                            ForEach(items, id: \.self) { it in
                                let current = it.start <= now && now < it.end, past = it.end <= now
                                HStack(alignment: .top, spacing: 8) {
                                    VStack(alignment: .trailing, spacing: 0) {
                                        Text(it.start.formatted(date: .omitted, time: .shortened)).font(.system(size: 11, weight: .semibold).monospacedDigit())
                                        Text(it.end.formatted(date: .omitted, time: .shortened)).font(.system(size: 10).monospacedDigit()).opacity(0.5)
                                    }.frame(width: 58, alignment: .trailing)
                                    RoundedRectangle(cornerRadius: 2).fill(it.isClass ? bar : Color.purple).frame(width: 3)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(it.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                                        if !it.teacher.isEmpty || !it.room.isEmpty { details(it).font(.system(size: 11)).lineLimit(1) }
                                    }
                                    Spacer(minLength: 0)
                                    if current { Text("Now").font(.system(size: 9, weight: .bold)).padding(.horizontal, 6).padding(.vertical, 2).background(bar.opacity(0.35), in: Capsule()) }
                                }
                                .padding(.horizontal, 8).padding(.vertical, 5)
                                .background(current ? Color.white.opacity(0.14) : Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                                .opacity(past && cal.isDateInToday(schedDay) ? 0.45 : 1)
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            MiniCalendar(selected: $schedDay, month: $schedMonth, accent: bar, hasItems: { day in !m.agenda(day).isEmpty || m.calEvents.contains { e in e.allDay && cal.isDate(e.start, inSameDayAs: day) } })
                .frame(width: 196)
        }
        .onChange(of: schedDay) { _, d in schedMonth = d }
    }
    // Teacher and room; one that isn't the usual for this subject is bold and orange.
    func details(_ it: AgendaItem) -> Text {
        let u = m.usual(it.title)
        func part(_ v: String, _ usual: String) -> Text {
            let odd = !usual.isEmpty && v != usual
            return Text(v).fontWeight(odd ? .bold : .regular).foregroundColor(odd ? .orange : Color.white.opacity(0.6))
        }
        let pieces = [(it.teacher, u.teacher), (it.room, u.room)].filter { !$0.0.isEmpty }.map { part($0.0, $0.1) }
        return pieces.dropFirst().reduce(pieces.first ?? Text("")) { $0 + Text("  ·  ").foregroundColor(Color.white.opacity(0.4)) + $1 }
    }
    func dayArrow(_ icon: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 11, weight: .bold)).frame(width: 24, height: 24).background(.white.opacity(0.1), in: Circle()).contentShape(Circle())
        }.buttonStyle(.plain)
    }

    var stats: some View {
        HStack(spacing: 8) {
            if m.battery >= 0 {
                HStack(spacing: 3) { Image(systemName: m.charging ? "bolt.fill" : batteryIcon); Text("\(m.battery)%") }
                    .foregroundStyle(m.battery <= 20 && !m.charging ? Color.orange : Color.white)
            }
            if m.ram.total > 0 { HStack(spacing: 3) { Image(systemName: "memorychip"); Text(String(format: "%.1fG", m.ram.used)) } }
        }
        .font(.system(size: 10, weight: .semibold).monospacedDigit()).opacity(0.75).lineLimit(1)
    }

    @ViewBuilder var musicPage: some View {
        if m.hasTrack {
            HStack(spacing: 14) {
                if showArt { cover(64).help("Open \(m.player)") }
                VStack(alignment: .leading, spacing: 1) {
                    title(m.title, 16, .semibold, 1)
                    title(m.artist, 14, .regular, 0.6)
                    if showDevice && !m.device.isEmpty {
                        Label(m.device, systemImage: deviceIcon).font(.caption).foregroundStyle(bar).lineLimit(1)
                    }
                }
                if showBars { Bars(animate: m.playing, color: bar) }
            }
            if showLyrics && !m.lyrics.isEmpty {
                Text(m.currentLyric).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .id(m.currentLyric).transition(.push(from: .bottom))
                    .animation(.easeOut(duration: 0.25), value: m.currentLyric)
                    .clipped()
            }
            progress
            HStack {
                if m.canLike { small(m.liked ? "heart.fill" : "heart", on: m.liked) { m.toggleLike() } }
                else { Color.clear.frame(width: 36, height: 32) }
                Spacer()
                btn("backward.fill", "previous track")
                Spacer()
                btn(m.playing ? "pause.fill" : "play.fill", "playpause", big: true)
                Spacer()
                btn("forward.fill", "next track")
                Spacer()
                small(m.repeatOn ? "repeat" : "shuffle", on: m.shuffle || m.repeatOn) { m.cycleMode() }
            }
            if !m.favs.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(m.favs, id: \.self) { f in
                            pill(f.name, f.uri.contains(":track:") ? "music.note" : "music.note.list") { m.play(f) }
                        }
                    }
                }
            }
        } else {
            Spacer()
            Image(systemName: "music.note").font(.title2).opacity(0.4)
            Text("Nothing playing").font(.callout).opacity(0.5)
            Spacer()
        }
    }

    // Clock: timer, stopwatch and alarms side by side.
    var timerPage: some View {
        HStack(alignment: .top, spacing: 0) {
            column("Timer") {
                TimelineView(.periodic(from: .now, by: 0.25)) { t in
                    Text(clock(m.timerOn ? m.timerLeft(t.date) : timerMins * 60)).font(midFont)
                        .foregroundStyle(m.timerOn ? Color.orange : Color.white)
                }
                HStack(spacing: 6) {
                    if m.timerOn {
                        roundBtn("xmark") { m.timerCancel() }
                        roundBtn(m.timerEnd != nil ? "pause.fill" : "play.fill", tint: .orange) { m.timerToggle() }
                    } else {
                        roundBtn("minus") { timerMins = max(1, timerMins - 1) }
                        roundBtn("play.fill", tint: .orange) { m.timerStart(timerMins * 60) }
                        roundBtn("plus") { timerMins = min(180, timerMins + 1) }
                    }
                }
            }
            Rectangle().fill(.white.opacity(0.1)).frame(width: 1).padding(.vertical, 6)
            column("Stopwatch") {
                TimelineView(.periodic(from: .now, by: 0.05)) { t in
                    Text(stopwatch(m.swTime(t.date))).font(midFont).foregroundStyle(m.swStart != nil ? bar : Color.white)
                }
                HStack(spacing: 6) {
                    roundBtn("arrow.counterclockwise") { m.swReset() }.opacity(m.swOn ? 1 : 0.35)
                    roundBtn(m.swStart != nil ? "pause.fill" : "play.fill", tint: bar) { m.swToggle() }
                }
            }
            Rectangle().fill(.white.opacity(0.1)).frame(width: 1).padding(.vertical, 6)
            column("Alarms") {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 3) {
                        ForEach(m.alarms) { a in
                            HStack(spacing: 4) {
                                Text(Model.hm(a.minutes)).font(.system(size: 14, weight: .semibold, design: .rounded).monospacedDigit())
                                    .opacity(a.on ? 1 : 0.4)
                                Spacer(minLength: 0)
                                Toggle("", isOn: Binding(get: { a.on }, set: { v in
                                    m.alarms = m.alarms.map { $0.id == a.id ? Alarm(id: a.id, minutes: a.minutes, label: a.label, on: v) : $0 }
                                })).toggleStyle(.switch).controlSize(.mini).labelsHidden().tint(.orange)
                                Button { m.alarms = m.alarms.filter { $0.id != a.id } } label: {
                                    Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).opacity(0.45)
                                }.buttonStyle(.plain)
                            }
                        }
                        if m.alarms.isEmpty { Text("None yet").font(.caption2).opacity(0.4) }
                    }
                }.frame(height: 44)
                HStack(spacing: 4) {
                    DatePicker("", selection: $newAlarm, displayedComponents: .hourAndMinute).labelsHidden().datePickerStyle(.stepperField)
                        .controlSize(.small)
                    roundBtn("plus", tint: .orange) {
                        let c = Calendar.current.dateComponents([.hour, .minute], from: newAlarm)
                        m.alarms = m.alarms + [Alarm(minutes: (c.hour ?? 7) * 60 + (c.minute ?? 0), label: "", on: true)]
                    }
                }
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
    func column<V: View>(_ title: String, @ViewBuilder _ v: () -> V) -> some View {
        VStack(spacing: 8) {
            Text(title).font(.system(size: 10, weight: .semibold)).textCase(.uppercase).opacity(0.45)
            v()
        }.frame(maxWidth: .infinity).padding(.horizontal, 4)
    }
    var midFont: Font { .system(size: 22, weight: .semibold, design: .rounded).monospacedDigit() }

    // Ask: type a command or question; the mic opens Siri.
    var askPage: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                SiriOrb(active: focused || !askText.isEmpty)
                TextField("Ask or type a command…", text: $askText)
                    .textFieldStyle(.plain).font(.system(size: 15, weight: .medium)).focused($focused)
                    .onSubmit { m.ask(askText); askText = "" }
                Button {
                    NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: "/System/Applications/Siri.app"), configuration: NSWorkspace.OpenConfiguration())
                } label: { Image(systemName: "mic.fill").font(.system(size: 13, weight: .semibold)).frame(width: 28, height: 28).background(.white.opacity(0.12), in: Circle()) }
                    .buttonStyle(.plain).help("Talk to Siri")
            }
            .padding(.leading, 10).padding(.trailing, 6).frame(height: 40)
            .background(.white.opacity(0.1), in: Capsule())
            if !m.askReply.isEmpty {
                Text(m.askReply).font(.system(size: 13, weight: .medium)).lineLimit(2).padding(.horizontal, 6).transition(.opacity)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(["timer 10 min", "alarm 7am", "open Safari", "weather", "message ", "call ", "volume 30", "48*12"], id: \.self) { s in
                        pill(s.trimmingCharacters(in: .whitespaces), "sparkle") { askText = s; focused = true }
                    }
                }
            }
            Spacer(minLength: 0)
        }
    }

    var contactsPage: some View {
        Group {
            if let p = openChat { chatView(p) }
            else if showKeypad { keypad }
            else { peopleList }
        }
        .onAppear { m.loadContacts() }
    }

    var peopleList: some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").font(.system(size: 12)).opacity(0.5)
                TextField("Search contacts", text: $contactQuery).textFieldStyle(.plain).focused($focused)
            }
            .padding(.horizontal, 12).frame(height: 30).background(.white.opacity(0.1), in: Capsule())
            if m.contacts.isEmpty {
                Text(Bundle.main.bundleIdentifier == nil ? "Contacts work in UglyNotch.app (make-app.sh)." : "Allow UglyNotch to see your contacts when macOS asks.")
                    .font(.callout).opacity(0.5).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 4) {
                        ForEach(Array(filteredContacts.prefix(60))) { p in contactRow(p) }
                    }
                }
            }
            HStack {
                Spacer()
                pill("Keypad", "circle.grid.3x3.fill") { showKeypad = true }
                Spacer()
            }
        }
    }
    var filteredContacts: [Person] {
        contactQuery.isEmpty ? m.contacts : m.contacts.filter { $0.name.localizedCaseInsensitiveContains(contactQuery) }
    }
    func iconBtn(_ icon: String, _ tint: Color, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 12, weight: .semibold)).foregroundStyle(tint)
                .frame(width: 26, height: 26).background(tint.opacity(0.16), in: Circle()).contentShape(Circle())
        }.buttonStyle(.plain)
    }
    func avatar(_ p: Person, _ size: CGFloat) -> some View {
        Group {
            if let img = p.image { Image(nsImage: img).resizable().scaledToFill() }
            else {
                Text(String(p.name.prefix(1))).font(.system(size: size * 0.45, weight: .bold))
                    .frame(maxWidth: .infinity, maxHeight: .infinity).background(.white.opacity(0.15))
            }
        }.frame(width: size, height: size).clipShape(Circle())
    }
    func contactRow(_ p: Person) -> some View {
        HStack(spacing: 10) {
            HStack(spacing: 10) {
                avatar(p, 26)
                Text(p.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Spacer()
            }
            .contentShape(Rectangle())
            .onTapGesture { openChat = p; m.chat = []; m.loadChat(p) }
            iconBtn("phone.fill", .green) { if let h = p.handles.first { m.dial(h, video: false) } }
            iconBtn("video.fill", .green) { if let h = p.handles.first { m.dial(h, video: true) } }
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    // A conversation: your Messages history with this person, newest at the bottom.
    func chatView(_ p: Person) -> some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                Button { openChat = nil } label: { Image(systemName: "chevron.left").font(.system(size: 12, weight: .bold)).frame(width: 20, height: 22) }
                    .buttonStyle(.plain)
                avatar(p, 22)
                Text(p.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Spacer()
                iconBtn("phone.fill", .green) { if let h = p.handles.first { m.dial(h, video: false) } }
                iconBtn("video.fill", .green) { if let h = p.handles.first { m.dial(h, video: true) } }
            }
            if !Messages.canRead {
                VStack(spacing: 6) {
                    Text("To see your messages here, give UglyNotch Full Disk Access.").font(.caption).opacity(0.6).multilineTextAlignment(.center)
                    Button("Open Full Disk Access") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
                    }.controlSize(.small)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(spacing: 4) {
                            ForEach(m.chat) { msg in
                                HStack {
                                    if msg.mine { Spacer(minLength: 50) }
                                    Text(msg.text).font(.system(size: 12)).textSelection(.enabled)
                                        .padding(.horizontal, 10).padding(.vertical, 6)
                                        .background(msg.mine ? Color.blue : Color.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                                    if !msg.mine { Spacer(minLength: 50) }
                                }.id(msg.id)
                            }
                            if m.chat.isEmpty { Text("No messages yet").font(.caption).opacity(0.4).padding(.top, 20) }
                        }
                    }
                    .onChange(of: m.chat.count) { _, _ in if let l = m.chat.last { proxy.scrollTo(l.id, anchor: .bottom) } }
                    .onAppear { if let l = m.chat.last { proxy.scrollTo(l.id, anchor: .bottom) } }
                }
            }
            HStack(spacing: 6) {
                TextField("iMessage", text: $composeText).textFieldStyle(.plain).focused($focused).onSubmit { send(p) }
                iconBtn("arrow.up", .blue) { send(p) }
            }
            .padding(.leading, 12).padding(.trailing, 3).frame(height: 30).background(.white.opacity(0.1), in: Capsule())
        }
        .task(id: p.id) {   // refresh while the conversation is open
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(4))
                m.loadChat(p)
            }
        }
    }
    func send(_ p: Person) {
        guard let h = p.handles.first, !composeText.isEmpty else { return }
        m.message(h, composeText)
        m.chat.append(Messages.Msg(id: -Int64(Date().timeIntervalSince1970 * 1000), mine: true, date: Date(), text: composeText))
        composeText = ""
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { m.loadChat(p) }
    }

    var keypad: some View {
        VStack(spacing: 6) {
            HStack {
                Button { showKeypad = false } label: { Image(systemName: "chevron.left").font(.system(size: 12, weight: .bold)).frame(width: 20, height: 22) }
                    .buttonStyle(.plain)
                Spacer()
                Text(dialed.isEmpty ? "Enter a number" : dialed)
                    .font(.system(size: 18, weight: .semibold, design: .rounded).monospacedDigit()).opacity(dialed.isEmpty ? 0.35 : 1).lineLimit(1)
                Spacer()
                Button { if !dialed.isEmpty { dialed.removeLast() } } label: { Image(systemName: "delete.left").font(.system(size: 13)).frame(width: 20, height: 22) }
                    .buttonStyle(.plain).opacity(dialed.isEmpty ? 0.3 : 1)
            }
            Grid(horizontalSpacing: 8, verticalSpacing: 5) {
                ForEach([["1", "2", "3"], ["4", "5", "6"], ["7", "8", "9"], ["+", "0", "#"]], id: \.self) { row in
                    GridRow {
                        ForEach(row, id: \.self) { k in
                            Button { dialed += k } label: {
                                Text(k).font(.system(size: 15, weight: .medium, design: .rounded))
                                    .frame(width: 60, height: 24).background(.white.opacity(0.1), in: Capsule()).contentShape(Capsule())
                            }.buttonStyle(.plain)
                        }
                    }
                }
            }
            HStack(spacing: 8) {
                Button { m.dial(dialed, video: false) } label: {
                    Label("Call", systemImage: "phone.fill").font(.system(size: 12, weight: .semibold))
                        .frame(width: 130, height: 26).background(Color.green, in: Capsule())
                }.buttonStyle(.plain)
                Button { m.dial(dialed, video: true) } label: {
                    Image(systemName: "video.fill").font(.system(size: 12)).frame(width: 40, height: 26).background(Color.green.opacity(0.3), in: Capsule())
                }.buttonStyle(.plain)
            }.disabled(dialed.isEmpty).opacity(dialed.isEmpty ? 0.5 : 1)
        }
    }

    var alertsPage: some View {
        VStack(spacing: 6) {
            if m.notifs.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "bell.slash").font(.title2).opacity(0.4)
                    Text("No notifications yet").font(.callout).opacity(0.5)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 4) {
                        ForEach(Array(m.notifs.enumerated()), id: \.offset) { _, n in
                            HStack(alignment: .top, spacing: 10) {
                                if let i = n.icon { Image(nsImage: i).resizable().frame(width: 22, height: 22) }
                                else { Image(systemName: "bell.fill").frame(width: 22, height: 22) }
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(n.app).font(.system(size: 11, weight: .semibold))
                                    Text(n.text).font(.system(size: 12)).opacity(0.75).lineLimit(2)
                                }
                                Spacer()
                                Text(n.date, style: .time).font(.system(size: 10)).opacity(0.45)
                            }
                            .padding(8).background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                    }
                }
                HStack { Spacer(); pill("Clear", "xmark") { m.notifs = [] } }
            }
        }
    }

    @ViewBuilder var shelfPage: some View {
        if !m.stash.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(m.stash) { w in
                        Button { m.restore(w) } label: {
                            HStack(spacing: 6) {
                                if let i = w.icon { Image(nsImage: i).resizable().frame(width: 16, height: 16) }
                                Text(w.title.isEmpty ? "Window" : w.title).font(.caption.weight(.semibold)).lineLimit(1).frame(maxWidth: 140)
                            }
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .background(.white.opacity(0.14), in: Capsule())
                        }.buttonStyle(.plain).help("Bring this window back")
                    }
                }
            }.frame(height: 34)
        }
        if !m.clips.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(m.clips, id: \.self) { c in
                        Button { m.copyClip(c) } label: {
                            Label(c.replacingOccurrences(of: "\n", with: " "), systemImage: "doc.on.clipboard")
                                .font(.caption.weight(.medium)).lineLimit(1).frame(maxWidth: 150, alignment: .leading)
                                .padding(.horizontal, 10).padding(.vertical, 6)
                                .background(.white.opacity(0.10), in: Capsule())
                        }.buttonStyle(.plain).help("Copy again")
                    }
                }
            }.frame(height: 32)
        }
        if m.shelf.isEmpty {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(.white.opacity(dropping ? 0.8 : 0.25), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                .overlay {
                    VStack(spacing: 6) {
                        Image(systemName: "tray.and.arrow.down").font(.title2)
                        Text("Drop files here").font(.callout)
                    Text("Drag a window onto the notch to tuck it away").font(.caption2).opacity(0.7)
                    }.opacity(0.6)
                }
                .frame(maxHeight: .infinity)
        } else {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) { ForEach(m.shelf, id: \.self) { u in shelfItem(u) } }
            }.frame(maxHeight: .infinity)
            HStack(spacing: 6) {
                Text("Right-click a file to convert").font(.caption2).opacity(0.45)
                Spacer()
                pill("AirDrop", "dot.radiowaves.left.and.right") { m.airDrop(m.shelf) }
                pill("Clear", "xmark") { m.shelf = [] }
            }
        }
    }

    func shelfItem(_ u: URL) -> some View {
        VStack(spacing: 4) {
            ZStack {
                Image(nsImage: NSWorkspace.shared.icon(forFile: u.path)).resizable().frame(width: 44, height: 44)
                    .opacity(m.converting.contains(u) ? 0.4 : 1)
                if m.converting.contains(u) { ProgressView().controlSize(.small) }
            }
            Text(u.lastPathComponent).font(.system(size: 10)).lineLimit(1).truncationMode(.middle).frame(width: 64)
        }
        .contentShape(Rectangle())
        .onDrag { NSItemProvider(contentsOf: u) ?? NSItemProvider() }
        .onTapGesture(count: 2) { NSWorkspace.shared.open(u) }
        .contextMenu {
            Button("Open") { NSWorkspace.shared.open(u) }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([u]) }
            Button("AirDrop") { m.airDrop([u]) }
            let targets = Convert.targets(u)
            if !targets.isEmpty {
                Menu("Convert to") { ForEach(targets, id: \.self) { e in Button(e.uppercased()) { m.convert(u, to: e) } } }
            }
            Divider()
            Button("Remove from Shelf") { m.shelf.removeAll { $0 == u } }
            Button("Move to Bin") {
                NSWorkspace.shared.recycle([u]) { _, err in
                    if err == nil { DispatchQueue.main.async { m.shelf.removeAll { $0 == u } } }
                }
            }
        }
    }

    var bigFont: Font { .system(size: 28, weight: .semibold, design: .rounded).monospacedDigit() }
    func clock(_ s: Double) -> String {
        let t = Int(s.rounded(.up))
        return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t % 3600 / 60, t % 60) : String(format: "%d:%02d", t / 60, t % 60)
    }
    func stopwatch(_ s: Double) -> String {
        let t = Int(s)
        return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t % 3600 / 60, t % 60)
                         : String(format: "%d:%02d.%d", t / 60, t % 60, Int(s * 10) % 10)
    }
    func roundBtn(_ icon: String, tint: Color = .white, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 13, weight: .bold)).foregroundStyle(tint)
                .frame(width: 34, height: 34).background(tint.opacity(0.18), in: Circle()).contentShape(Circle())
        }.buttonStyle(.plain)
    }
    func pill(_ text: String, _ icon: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(text, systemImage: icon).font(.caption.weight(.semibold))
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(.white.opacity(0.14), in: Capsule())
        }.buttonStyle(.plain)
    }

    var progress: some View {
        HStack(spacing: 8) {
            Text(fmt(shownElapsed)).font(.caption2.monospacedDigit()).opacity(0.6).frame(width: 38, alignment: .leading)
            GeometryReader { g in
                let f = scrub ?? frac
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.25))
                    Capsule().fill(.white).frame(width: g.size.width * f).animation(scrub == nil ? .linear(duration: 1) : nil, value: f)
                }
                .frame(height: scrub == nil ? 5 : 9).frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { scrub = min(1, max(0, $0.location.x / g.size.width)) }
                    .onEnded { _ in
                        if let s = scrub { m.seek(s * m.duration) }
                        scrub = nil
                    })
                .animation(.spring(duration: 0.2), value: scrub == nil)
            }.frame(height: 16)
            Text("-" + fmt(max(0, m.duration - shownElapsed))).font(.caption2.monospacedDigit()).opacity(0.6).frame(width: 38, alignment: .trailing)
        }
    }

    @ViewBuilder func title(_ t: String, _ size: CGFloat, _ w: Font.Weight, _ dim: Double) -> some View {
        if scrollTitles { Marquee(text: t, size: size, weight: w, dim: dim) }
        else { Text(t).font(.system(size: size, weight: w)).opacity(dim).lineLimit(1).truncationMode(.tail) }
    }
    var shownElapsed: Double { scrub.map { $0 * m.duration } ?? m.elapsed }
    var frac: CGFloat { m.duration > 0 ? CGFloat(min(1, max(0, m.elapsed / m.duration))) : 0 }
    func fmt(_ s: Double) -> String { String(format: "%d:%02d", Int(s) / 60, Int(s) % 60) }
    var batteryIcon: String { m.battery > 75 ? "battery.100percent" : m.battery > 50 ? "battery.75percent" : m.battery > 25 ? "battery.50percent" : "battery.25percent" }
    var deviceIcon: String {
        switch m.deviceType { case "Smartphone": return "iphone"; case "Computer": return "laptopcomputer"; case "Speaker": return "hifispeaker"; case "TV": return "tv"; default: return "speaker.wave.2" }
    }
    // Album cover; clicking it opens the app that's playing.
    func cover(_ size: CGFloat) -> some View {
        let sh = RoundedRectangle(cornerRadius: size * 0.22, style: .continuous)
        return Group {
            if let a = m.art { Image(nsImage: a).resizable().scaledToFill() }
            else { Image(systemName: "music.note").font(.system(size: size * 0.45)).frame(maxWidth: .infinity, maxHeight: .infinity).background(.white.opacity(0.15)) }
        }
        .frame(width: size, height: size).clipShape(sh)
        .contentShape(sh).onTapGesture { m.openCurrent() }
    }
    func btn(_ icon: String, _ cmd: String, big: Bool = false) -> some View {
        Button { m.control(cmd) } label: { Image(systemName: icon).font(.system(size: big ? 26 : 20)).frame(width: 36, height: 32).contentShape(Rectangle()) }
            .buttonStyle(.plain)
    }
    func small(_ icon: String, on: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: icon).font(.system(size: 20)).foregroundStyle(on ? bar : .white.opacity(0.55)).frame(width: 36, height: 32).contentShape(Rectangle()) }
            .buttonStyle(.plain)
    }
}

// MARK: - Settings

enum Cat: String, CaseIterable, Identifiable {
    case appearance = "Appearance", size = "Size", behaviour = "Behaviour", music = "Music", activities = "Activities", tools = "Tools", layout = "Layout", students = "Students", spotify = "Spotify", about = "About", extras = "Extras"
    var id: String { rawValue }
    var icon: String {
        let icons: [Cat: String] = [.appearance: "paintbrush", .size: "arrow.up.left.and.arrow.down.right", .behaviour: "cursorarrow.motionlines",
                                    .music: "music.note", .activities: "bolt.circle", .tools: "wrench.and.screwdriver", .layout: "rectangle.3.group", .students: "graduationcap", .spotify: "dot.radiowaves.left.and.right", .about: "info.circle", .extras: "star"]
        return icons[self] ?? "gear"
    }
    var keys: [String] {
        let k: [Cat: [String]] = [
            .appearance: ["style", "hex", "opacity", "radius", "smallRadius", "glassVariant", "glassHex", "glassTint", "shadow", "flare"],
            .size: ["idleExtra", "idleExtraH", "sideW", "expW", "expH"],
            .behaviour: ["openOnHover", "hoverDelay", "closeDelay", "clickOpens", "haptics"],
            .music: ["showArt", "showBars", "barHex", "scrollTitles", "showDevice", "showLyrics"],
            .tools: ["nudgeOn", "nudgeMins", "weatherOn", "tempUnit", "timerMins", "snapOn", "stashOn", "shotsToShelf", "clipToShelf"],
            .layout: ["tabLeft", "tabRight"],
            .extras: ["paperSol", "easyMode"],
            .students: ["schedOn", "schedRemind", "panicOn", "panicHide", "panicMute", "panicPause", "backMode", "backHideTarget"],
            .activities: ["hudVolume", "hudBrightness", "hudCharging", "hudBattery", "hudUnlock", "showStats", "hideSystemHUD", "keyStep", "callOn", "lockPlayer", "lockLyrics", "lockClock", "hudBluetooth", "notifOn", "hideBanners", "volumeStyle", "volumeSide"],
        ]
        return k[self] ?? []
    }
}

struct SettingsView: View {
    let spotify: SpotifyAPI
    @State var cat: Cat? = .appearance
    @AppStorage("larpUnlocked") var larp = false

    var body: some View {
        NavigationSplitView {
            List(selection: $cat) {
                ForEach(Cat.allCases) { c in NavigationLink(value: c) { Label(c.rawValue, systemImage: c.icon) } }
            }
            .navigationSplitViewColumnWidth(170)
        } detail: {
            Form {
                switch cat ?? .appearance {
                case .appearance: AppearancePane()
                case .size: SizePane()
                case .behaviour: BehaviourPane()
                case .music: MusicPane()
                case .activities: ActivitiesPane()
                case .tools: ToolsPane()
                case .layout: LayoutPane()
                case .extras: ExtrasPane()
                case .students:
                    StudentsPane()
                    SchedulePane()
                case .spotify: SpotifyPane(spotify: spotify)
                case .about: AboutPane()
                }
                if let c = cat, !c.keys.isEmpty {
                    Section { Button("Reset \(c.rawValue) to default") { D.reset(c.keys) } }
                }
            }.formStyle(.grouped)
        }
        .frame(minWidth: 700, minHeight: 520)
    }
}

func colorBinding(_ hex: Binding<String>) -> Binding<Color> { Binding(get: { Color(hex: hex.wrappedValue) }, set: { hex.wrappedValue = $0.hex }) }

struct AppearancePane: View {
    @AppStorage("style") var style = "solid"
    @AppStorage("hex") var hex = "#000000"
    @AppStorage("opacity") var opacity = 1.0
    @AppStorage("radius") var radius = 36.0
    @AppStorage("smallRadius") var smallRadius = 10.0
    @AppStorage("glassVariant") var glassVariant = "clear"
    @AppStorage("glassHex") var glassHex = "#000000"
    @AppStorage("glassTint") var glassTint = 0.0
    @AppStorage("shadow") var shadow = true
    @AppStorage("flare") var flare = 10.0
    var body: some View {
        Section("Style") {
            Picker("Style", selection: $style) {
                Text("Solid").tag("solid"); Text("Liquid Glass").tag("glass"); Text("Black fade + Glass").tag("mixed"); Text("Album colour").tag("album")
            }.pickerStyle(.segmented)
            if !glassAvailable { Text("Real Liquid Glass needs macOS 26 and Xcode 26. You'll get a blur instead.").font(.caption).foregroundStyle(.secondary) }
        }
        if style == "album" {
            Section { Text("The island takes the main colour of the current album cover, kept dark so text stays readable. Black when nothing is playing.").font(.caption).foregroundStyle(.secondary) }
        } else if style == "solid" {
            Section("Solid") {
                ColorPicker("Color", selection: colorBinding($hex), supportsOpacity: false)
                LabeledContent("Opacity") { Slider(value: $opacity, in: 0.2...1) }
            }
        } else {
            Section("Glass") {
                Picker("Variant", selection: $glassVariant) { Text("Regular").tag("regular"); Text("Clear (like the Dock)").tag("clear") }
                ColorPicker("Tint", selection: colorBinding($glassHex), supportsOpacity: false)
                LabeledContent("Tint strength") { Slider(value: $glassTint, in: 0...1) }
            }
        }
        Section("Shape") {
            LabeledContent("Corner radius (open)") { Slider(value: $radius, in: 12...48) }
            LabeledContent("Corner radius (closed)") { Slider(value: $smallRadius, in: 4...20) }
            LabeledContent("Curve into the top of the screen") { Slider(value: $flare, in: 0...18) }
            Toggle("Shadow when open", isOn: $shadow)
        }
    }
    var glassAvailable: Bool {
        #if compiler(>=6.2)
        if #available(macOS 26, *) { return true }
        #endif
        return false
    }
}

struct SizePane: View {
    @AppStorage("idleExtra") var idleExtra = 20.0
    @AppStorage("idleExtraH") var idleExtraH = 2.0
    @AppStorage("sideW") var sideW = 52.0
    @AppStorage("expW") var expW = 440.0
    @AppStorage("expH") var expH = 200.0
    var body: some View {
        Section("Closed (covers the notch)") {
            LabeledContent("Extra width past the notch") { Slider(value: $idleExtra, in: 0...60) { Text("\(Int(idleExtra)) pt") } }
            LabeledContent("Extra height below the notch") { Slider(value: $idleExtraH, in: 0...12) { Text("\(Int(idleExtraH)) pt") } }
            LabeledContent("Side width when playing") { Slider(value: $sideW, in: 36...90) { Text("\(Int(sideW)) pt") } }
        }
        Section("Open") {
            LabeledContent("Width") { Slider(value: $expW, in: 340...600) { Text("\(Int(expW)) pt") } }
            LabeledContent("Height") { Slider(value: $expH, in: 160...320) { Text("\(Int(expH)) pt") } }
        }
    }
}

struct BehaviourPane: View {
    @AppStorage("openOnHover") var openOnHover = true
    @AppStorage("hoverDelay") var hoverDelay = 0.0
    @AppStorage("closeDelay") var closeDelay = 0.15
    @AppStorage("clickOpens") var clickOpens = false
    @AppStorage("haptics") var haptics = true
    @State var login = SMAppService.mainApp.status == .enabled
    var body: some View {
        Section("Opening") {
            Picker("Open the island", selection: $openOnHover) { Text("On hover").tag(true); Text("On click").tag(false) }
            if openOnHover { LabeledContent("Hover delay") { Slider(value: $hoverDelay, in: 0...1) { Text(String(format: "%.2fs", hoverDelay)) } } }
            LabeledContent("Close delay") { Slider(value: $closeDelay, in: 0...1) { Text(String(format: "%.2fs", closeDelay)) } }
            Toggle("Clicking anywhere on the open island opens the music app", isOn: $clickOpens)
            Text("Clicking the album cover always opens it.").font(.caption).foregroundStyle(.secondary)
            Toggle("Trackpad haptic when it opens", isOn: $haptics)
        }
        Section("System") {
            Toggle("Launch at login", isOn: $login).onChange(of: login) { _, on in
                _ = try? (on ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister())
                login = SMAppService.mainApp.status == .enabled
            }
            if Bundle.main.bundleIdentifier == nil { Text("Launch at login only works in UglyNotch.app (run make-app.sh).").font(.caption).foregroundStyle(.secondary) }
        }
    }
}

struct MusicPane: View {
    @AppStorage("showArt") var showArt = true
    @AppStorage("showBars") var showBars = true
    @AppStorage("barHex") var barHex = "#30D158"
    @AppStorage("scrollTitles") var scrollTitles = true
    @AppStorage("showDevice") var showDevice = true
    @AppStorage("showLyrics") var showLyrics = true
    @AppStorage("playlists") var playlistsJSON = "[]"
    @State var newName = ""
    @State var newLink = ""
    @State var error = ""
    var list: [Fav] { (try? JSONDecoder().decode([Fav].self, from: Data(playlistsJSON.utf8))) ?? [] }
    func save(_ l: [Fav]) { playlistsJSON = (try? JSONEncoder().encode(l)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]" }

    var body: some View {
        Section("Now playing") {
            Toggle("Show album cover", isOn: $showArt)
            Toggle("Show waveform", isOn: $showBars)
            ColorPicker("Accent color (waveform, device, buttons)", selection: colorBinding($barHex), supportsOpacity: false)
            Toggle("Scroll long titles", isOn: $scrollTitles)
            Toggle("Show playing device", isOn: $showDevice)
            Toggle("Show synced lyrics (from LRCLIB)", isOn: $showLyrics)
        }
        Section("One-click playlists and songs") {
            ForEach(list, id: \.self) { f in
                HStack {
                    Text(f.name)
                    Spacer()
                    Text(f.uri).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    Button { save(list.filter { $0 != f }) } label: { Image(systemName: "trash") }.buttonStyle(.borderless)
                }
            }
            TextField("Name", text: $newName)
            HStack {
                TextField("Spotify link (Share → Copy link)", text: $newLink)
                Button("Paste") { newLink = NSPasteboard.general.string(forType: .string) ?? "" }
            }
            Button("Add") {
                guard let u = Fav.uri(from: newLink) else { error = "That doesn't look like a Spotify link."; return }
                save(list + [Fav(name: newName.isEmpty ? "Playlist" : newName, uri: u)])
                newName = ""; newLink = ""; error = ""
            }.disabled(newLink.isEmpty)
            if !error.isEmpty { Text(error).font(.caption).foregroundStyle(.red) }
        }
    }
}

struct ActivitiesPane: View {
    @AppStorage("hudVolume") var hudVolume = true
    @AppStorage("hudBrightness") var hudBrightness = true
    @AppStorage("hudCharging") var hudCharging = true
    @AppStorage("hudBattery") var hudBattery = true
    @AppStorage("hudUnlock") var hudUnlock = true
    @AppStorage("showStats") var showStats = true
    @AppStorage("hideSystemHUD") var hideSystemHUD = true
    @AppStorage("keyStep") var keyStep = 1.0
    @AppStorage("volumeStyle") var volumeStyle = "island"
    @AppStorage("volumeSide") var volumeSide = "right"
    @AppStorage("callOn") var callOn = true
    @AppStorage("lockPlayer") var lockPlayer = true
    @AppStorage("lockLyrics") var lockLyrics = true
    @AppStorage("lockClock") var lockClock = false
    @AppStorage("hudBluetooth") var hudBluetooth = true
    @AppStorage("notifOn") var notifOn = true
    @AppStorage("hideBanners") var hideBanners = true
    var body: some View {
        Section("Permission") {
            HStack {
                Image(systemName: AXIsProcessTrusted() ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(AXIsProcessTrusted() ? Color.green : Color.orange)
                Text(AXIsProcessTrusted() ? "Accessibility is on" : "Accessibility is off for this version")
                Spacer()
                Button("Open Accessibility Settings") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
                }
            }
            Text("Needed for the volume keys and window snapping. After each rebuild macOS forgets it: remove UglyNotch from the list with −, then turn on the new one.")
                .font(.caption).foregroundStyle(.secondary)
        }
        Section("Calls and lock screen") {
            Toggle("Calls: incoming FaceTime/iPhone calls and any app using the mic", isOn: $callOn)
            Toggle("Notifications from other apps in the island (click one to open it)", isOn: $notifOn)
            Toggle("Only in the island: close the macOS banner", isOn: $hideBanners).disabled(!notifOn)
            Toggle("AirPods and Bluetooth connected", isOn: $hudBluetooth)
            Toggle("Music player in the middle of the lock screen (experimental)", isOn: $lockPlayer)
            Toggle("Lyrics on the lock screen", isOn: $lockLyrics)
            Toggle("Glass clock, weather and battery on the lock screen", isOn: $lockClock)
            if lockClock { Text("This sits over macOS's own lock screen clock.").font(.caption).foregroundStyle(.secondary) }
        }
        Section("Volume & brightness keys") {
            Picker("Show volume and brightness", selection: $volumeStyle) {
                Text("In the island").tag("island")
                Text("On the edge of the screen").tag("side")
            }
            if volumeStyle == "side" {
                Picker("Which edge", selection: $volumeSide) { Text("Left").tag("left"); Text("Right").tag("right") }.pickerStyle(.segmented)
            }
            Toggle("Replace the macOS volume and brightness pop-up", isOn: $hideSystemHUD)
            LabeledContent("Change per key press") { Slider(value: $keyStep, in: 1...10, step: 1) { Text("\(Int(keyStep))%") } }
        }
        Section("Show in the island") {
            Toggle("Volume (drag the bar for an exact level)", isOn: $hudVolume)
            Toggle("Brightness (built-in display)", isOn: $hudBrightness)
            Toggle("Plugged in (with time to 80%) and unplugged", isOn: $hudCharging)
            Toggle("Battery warnings at 20%, 10% and 5%", isOn: $hudBattery)
            Toggle("Unlocked", isOn: $hudUnlock)
            Toggle("Battery and RAM at the top of the open island", isOn: $showStats)
        }
    }
}

struct SpotifyPane: View {
    let spotify: SpotifyAPI
    @AppStorage("spotifyClientID") var clientID = ""
    @AppStorage("spRefresh") var refresh = ""
    var body: some View {
        Section("Spotify: shows playback from your iPhone and other devices") {
            HStack {
                TextField("Client ID", text: $clientID)
                Button("Paste") { clientID = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
            }
            Text("Create an app at developer.spotify.com/dashboard and add this redirect URI:").font(.caption)
            Text(SpotifyAPI.redirect).font(.caption.monospaced()).textSelection(.enabled)
            if refresh.isEmpty { Button("Connect Spotify") { spotify.connect() }.disabled(clientID.isEmpty) }
            else {
                Text("Connected").foregroundStyle(.green)
                Text("If the heart button doesn't work, press Disconnect and connect again to allow liking songs.").font(.caption).foregroundStyle(.secondary)
                Button("Disconnect") { spotify.disconnect() }
            }
        }
    }
}

struct ToolsPane: View {
    func setFolder(_ path: String?) { Sys.screenshotFolder(path); shotFolder = path ?? "" }
    @AppStorage("weatherOn") var weatherOn = true
    @AppStorage("weatherCity") var city = ""
    @AppStorage("tempUnit") var unit = "celsius"
    @AppStorage("nudgeOn") var nudgeOn = true
    @AppStorage("nudgeMins") var nudgeMins = 60.0
    @AppStorage("snapOn") var snapOn = true
    @AppStorage("stashOn") var stashOn = true
    @AppStorage("shotsToShelf") var shotsToShelf = true
    @AppStorage("clipToShelf") var clipToShelf = true
    @AppStorage("shotFolder") var shotFolder = ""
    var body: some View {
        Section("Screenshots") {
            Text(shotFolder.isEmpty ? "Saved to the Desktop (macOS default)" : "Saved to " + (shotFolder as NSString).abbreviatingWithTildeInPath)
            HStack {
                Button("Use Downloads › Screenshots") {
                    setFolder(FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0].appendingPathComponent("Screenshots").path)
                }
                Button("Choose Folder…") {
                    let p = NSOpenPanel()
                    p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true
                    NSApp.activate(ignoringOtherApps: true)
                    if p.runModal() == .OK, let u = p.url { setFolder(u.path) }
                }
                if !shotFolder.isEmpty { Button("Back to Desktop") { setFolder(nil) } }
            }
            Text("Changes where ⌘⇧3, ⌘⇧4 and ⌘⇧5 save. Camera photos stay in Photo Booth or Photos; macOS doesn't let other apps move them.")
                .font(.caption).foregroundStyle(.secondary)
        }
        Section("Windows (needs Accessibility permission)") {
            Toggle("Snap windows to screen edges and corners", isOn: $snapOn)
            Toggle("Drag a window onto the notch to tuck it away", isOn: $stashOn)
            Text("Left or right edge: half screen. Corners: quarter. Top edge: full screen. Tucked windows wait on the Shelf; click one to bring it back.")
                .font(.caption).foregroundStyle(.secondary)
        }
        Section("Weather when you open your Mac") {
            Toggle("Show weather after unlocking", isOn: $weatherOn)
            TextField("City", text: $city, prompt: Text("City name"))
            Picker("Units", selection: $unit) { Text("°C").tag("celsius"); Text("°F").tag("fahrenheit") }.pickerStyle(.segmented)
        }
        Section("Screen time") {
            Toggle("Remind me to rest my eyes", isOn: $nudgeOn)
            LabeledContent("Every") { Slider(value: $nudgeMins, in: 15...180, step: 15) { Text("\(Int(nudgeMins)) min") } }
        }
        Section("Shelf") {
            Toggle("New screenshots go to the Shelf", isOn: $shotsToShelf)
            Toggle("Copied files, images and text go to the Shelf", isOn: $clipToShelf)
            Text("Passwords copied from password managers are never kept.").font(.caption).foregroundStyle(.secondary)
            Text("Drag files onto the notch to keep them for later. Double-click to open, drag out to use, right-click to AirDrop or convert (images, audio, video, documents).")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct SchedulePane: View {
    @AppStorage("schedOn") var on = true
    @AppStorage("schedRemind") var remind = 5.0
    @AppStorage("schedAnchor") var anchor = 0.0
    @AppStorage("schedule") var json = "[]"
    @State var msg = ""
    @State var editWeek = "A"
    @State var editDay = 1
    static let dayNames = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
    var all: [Lesson] { (try? JSONDecoder().decode([Lesson].self, from: Data(json.utf8))) ?? [] }
    var count: Int { all.count }
    var dayIndices: [Int] {
        let a = all
        return a.indices.filter { a[$0].week == editWeek && a[$0].day == editDay }.sorted { a[$0].start < a[$1].start }
    }
    func save(_ l: [Lesson]) { json = (try? JSONEncoder().encode(l)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]" }
    func timeBinding(_ i: Int, _ k: WritableKeyPath<Lesson, Int>) -> Binding<Date> {
        Binding(get: { Calendar.current.startOfDay(for: Date()).addingTimeInterval(Double(all.indices.contains(i) ? all[i][keyPath: k] : 0) * 60) },
                set: { d in
                    var l = all
                    guard l.indices.contains(i) else { return }
                    let c = Calendar.current.dateComponents([.hour, .minute], from: d)
                    l[i][keyPath: k] = (c.hour ?? 0) * 60 + (c.minute ?? 0)
                    save(l)
                })
    }
    func textBinding(_ i: Int, _ k: WritableKeyPath<Lesson, String>) -> Binding<String> {
        Binding(get: { all.indices.contains(i) ? all[i][keyPath: k] : "" },
                set: { v in var l = all; guard l.indices.contains(i) else { return }; l[i][keyPath: k] = v; save(l) })
    }

    var body: some View {
        Section("Timetable: two weeks that repeat") {
            HStack {
                Text(count == 0 ? "No timetable yet" : "\(count) classes")
                Spacer()
                Button("Save Template") { saveTemplate() }
                Button("Import CSV…") { importCSV() }
            }
            if !msg.isEmpty { Text(msg).font(.caption).foregroundStyle(.secondary) }
            Text("Columns: week (A or B), day (Mon–Sun), start and end (24-hour, like 09:00), subject, room, teacher.").font(.caption).foregroundStyle(.secondary)
            DatePicker("Any day in a Week A", selection: Binding(get: { anchor > 0 ? Date(timeIntervalSince1970: anchor) : Date() },
                                                                set: { anchor = $0.timeIntervalSince1970 }), displayedComponents: .date)
            if count > 0 { Button("Clear Timetable", role: .destructive) { json = "[]" } }
        }
        Section("Write it out") {
            Picker("Week", selection: $editWeek) { Text("Week A").tag("A"); Text("Week B").tag("B") }.pickerStyle(.segmented)
            Picker("Day", selection: $editDay) {
                ForEach(1...7, id: \.self) { d in Text(Self.dayNames[d - 1]).tag(d) }
            }.pickerStyle(.segmented)
            ForEach(dayIndices, id: \.self) { i in
                HStack(spacing: 8) {
                    DatePicker("", selection: timeBinding(i, \.start), displayedComponents: .hourAndMinute).labelsHidden()
                    Text("–").foregroundStyle(.secondary)
                    DatePicker("", selection: timeBinding(i, \.end), displayedComponents: .hourAndMinute).labelsHidden()
                    TextField("Subject", text: textBinding(i, \.subject))
                    TextField("Room", text: textBinding(i, \.room)).frame(width: 70)
                    TextField("Teacher", text: Binding(get: { all.indices.contains(i) ? all[i].teacher ?? "" : "" },
                                                       set: { v in var l = all; guard l.indices.contains(i) else { return }; l[i].teacher = v.isEmpty ? nil : v; save(l) }))
                        .frame(width: 90)
                    Button { var l = all; l.remove(at: i); save(l) } label: { Image(systemName: "minus.circle") }.buttonStyle(.borderless)
                }
            }
            HStack {
                Button("Add Class") {
                    let last = dayIndices.last.map { all[$0].end } ?? 9 * 60
                    save(all + [Lesson(week: editWeek, day: editDay, start: last, end: last + 50, subject: "", room: "")])
                }
                Spacer()
                Button("Copy Week \(editWeek) to Week \(editWeek == "A" ? "B" : "A")") {
                    let other = editWeek == "A" ? "B" : "A"
                    save(all.filter { $0.week != other } + all.filter { $0.week == editWeek }.map { (x: Lesson) -> Lesson in var c = x; c.week = other; return c })
                }
            }
        }
        Section("Reminders") {
            Toggle("Remind me before each class", isOn: $on)
            LabeledContent("How early") { Slider(value: $remind, in: 0...30, step: 1) { Text("\(Int(remind)) min") } }
        }
    }
    func importCSV() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.commaSeparatedText, .plainText]
        NSApp.activate(ignoringOtherApps: true)
        guard p.runModal() == .OK, let u = p.url, let text = try? String(contentsOf: u, encoding: .utf8) else { return }
        let l = Lesson.parseCSV(text)
        guard !l.isEmpty else { msg = "Couldn't find any classes in that file. Check it matches the template."; return }
        json = (try? JSONEncoder().encode(l)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
        if anchor == 0 { anchor = Date().timeIntervalSince1970 }
        msg = "Imported \(l.count) classes."
    }
    func saveTemplate() {
        let u = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0].appendingPathComponent("UglyNotch timetable.csv")
        try? Lesson.template.write(to: u, atomically: true, encoding: .utf8)
        NSWorkspace.shared.activateFileViewerSelecting([u])
        msg = "Saved to Downloads. Fill it in with Numbers or Excel, export as CSV, then import it."
    }
}

struct StudentsPane: View {
    @AppStorage("panicOn") var panicOn = true
    @AppStorage("panicApp") var panicApp = ""
    @AppStorage("panicProfile") var panicProfile = ""
    @AppStorage("panicURL") var panicURL = ""
    @AppStorage("panicHide") var panicHide = true
    @AppStorage("panicMute") var panicMute = true
    @AppStorage("panicPause") var panicPause = true
    @AppStorage("backMode") var backMode = "last"
    @AppStorage("backApp") var backApp = ""
    @AppStorage("backHideTarget") var backHideTarget = true

    @AppStorage("compassURL") var compassURL = ""
    @AppStorage("compassSite") var compassSite = ""
    @AppStorage("compassCount") var compassCount = 0

    var target: URL? { panicApp.isEmpty ? NSWorkspace.shared.urlForApplication(withBundleIdentifier: Chrome.id) : URL(fileURLWithPath: panicApp) }
    var isChrome: Bool { target.flatMap { Bundle(url: $0)?.bundleIdentifier } == Chrome.id }

    var body: some View {
        Section("Compass calendar") {
            Text("In Compass open Tools › Sync My Schedule (the first button below takes you there), copy your private calendar link and paste it here. Your classes and school events then show in Schedule, mixed with your timetable, with a pop-up before each one.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                TextField("Calendar link (webcal:// or https://)", text: $compassURL)
                Button("Paste") { compassURL = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
            }
            HStack {
                Button("Open Compass Sync Page") {
                    if let u = URL(string: "https://\(compassSite)/Communicate/ManageCalendars.aspx") { NSWorkspace.shared.open(u) }
                }
                Button("Add to Apple Calendar") {
                    let link = compassURL.replacingOccurrences(of: "https://", with: "webcal://").replacingOccurrences(of: "http://", with: "webcal://")
                    if let u = URL(string: link) { NSWorkspace.shared.open(u) }
                }.disabled(compassURL.isEmpty)
            }
            if !compassURL.isEmpty {
                Text(compassCount > 0 ? "\(compassCount) events loaded. Refreshes every 30 minutes." : compassCount < 0 ? "Couldn't load that link. Check it's the calendar link from Sync My Schedule." : "Loading…")
                    .font(.caption).foregroundStyle(compassCount < 0 ? Color.orange : Color.secondary)
            }
            TextField("Compass address", text: $compassSite).font(.caption)
        }
        Section("Panic key: switch away instantly") {
            Toggle("Use panic keys", isOn: $panicOn)
            LabeledContent("Panic key") { KeyRecorder("panic") }
            LabeledContent("Switch to") { appButton(target) { panicApp = $0; panicProfile = "" } }
            if isChrome {
                Picker("Chrome account", selection: $panicProfile) {
                    Text("Whichever was used last").tag("")
                    ForEach(Chrome.profiles(), id: \.self) { p in Text(p.name.isEmpty ? p.dir : p.name).tag(p.dir) }
                }
            }
            TextField("If it isn't open, start on", text: $panicURL, prompt: Text("classroom.google.com"))
            Toggle("Hide the app I was using", isOn: $panicHide)
            Toggle("Mute sound", isOn: $panicMute)
            Toggle("Pause music", isOn: $panicPause)
        }
        Section("Back key: return to what you were doing") {
            LabeledContent("Back key") { KeyRecorder("back") }
            Picker("Switch back to", selection: $backMode) {
                Text("The app I was using").tag("last")
                Text("A specific app").tag("app")
            }
            if backMode == "app" {
                LabeledContent("App") { appButton(backApp.isEmpty ? nil : URL(fileURLWithPath: backApp)) { backApp = $0 } }
            }
            Toggle("Hide the panic app when going back", isOn: $backHideTarget)
            Text("Sound and music come back on too. Windows games running through CrossOver or Whisky: choose that app.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    func appButton(_ url: URL?, _ set: @escaping (String) -> Void) -> some View {
        Button {
            let p = NSOpenPanel()
            p.allowedContentTypes = [.application]
            p.directoryURL = URL(fileURLWithPath: "/Applications")
            NSApp.activate(ignoringOtherApps: true)
            if p.runModal() == .OK, let u = p.url { set(u.path) }
        } label: {
            HStack(spacing: 6) {
                if let url { Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 16, height: 16) }
                Text(url.map { FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") } ?? "Choose App…")
            }
        }
    }
}

// Drag the page chips between the three rows.
struct LayoutPane: View {
    @AppStorage("tabLeft") var left = "music,timer,shelf"
    @AppStorage("tabRight") var right = "weather,ask,schedule"
    @State var note = ""

    var body: some View {
        Section("Drag pages where you want them") {
            zone("Left of the notch", "left", list(left))
            zone("Right of the notch", "right", list(right))
            zone("Overview (click an empty part of the open island)", "overview", overview)
            Text(note.isEmpty ? "Up to 3 on each side. Drop a page onto another to put it in front of that one." : note)
                .font(.caption).foregroundStyle(note.isEmpty ? Color.secondary : Color.orange)
        }
    }
    var overview: [String] {
        Tab.allCases.filter { $0 != .home }.map(\.rawValue).filter { !list(left).contains($0) && !list(right).contains($0) }
    }
    func list(_ s: String) -> [String] { s.split(separator: ",").map(String.init).filter { Tab(rawValue: $0) != nil } }

    func zone(_ title: String, _ id: String, _ items: [String]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 6) {
                ForEach(items, id: \.self) { r in
                    chip(r)
                        .draggable(r)
                        .dropDestination(for: String.self) { got, _ in place(got.first, in: id, before: r) }
                }
                if items.isEmpty { Text("Drop pages here").font(.caption).foregroundStyle(.tertiary) }
                Spacer(minLength: 0)
            }
            .padding(8)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .dropDestination(for: String.self) { got, _ in place(got.first, in: id, before: nil) }
        }
    }
    func chip(_ r: String) -> some View {
        let t = Tab(rawValue: r) ?? .home
        return Label(t.title, systemImage: t.icon).font(.callout)
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(Color.accentColor.opacity(0.18), in: Capsule())
    }
    func place(_ item: String?, in zone: String, before: String?) -> Bool {
        guard let item, Tab(rawValue: item) != nil, item != before else { return false }
        var l = list(left).filter { $0 != item }, r = list(right).filter { $0 != item }
        func insert(_ arr: inout [String]) -> Bool {
            guard arr.count < 3 else { note = "That side already has 3 pages. Move one out first."; return false }
            if let b = before, let i = arr.firstIndex(of: b) { arr.insert(item, at: i) } else { arr.append(item) }
            return true
        }
        if zone == "left" { guard insert(&l) else { return false } }
        if zone == "right" { guard insert(&r) else { return false } }
        note = ""
        left = l.joined(separator: ","); right = r.joined(separator: ",")
        return true
    }
}

struct ExtrasPane: View {
    @AppStorage("nbaEntry") var nbaEntry = 0
    @AppStorage("fplEntry") var fplEntry = 0
    @AppStorage("larpUnlocked") var larp = false
    var body: some View {
        Section("NBA Fantasy (nbafantasy.nba.com)") {
            LabeledContent("Your team ID") { TextField("", value: $nbaEntry, format: .number.grouping(.never)).frame(width: 120) }
            Button("Open NBA Fantasy") { NSWorkspace.shared.open(URL(string: "https://nbafantasy.nba.com/my-team")!) }
            Text("Open your Points page there; your team ID is the number after /entry/ in the address.").font(.caption).foregroundStyle(.secondary)
        }
        Section("Fantasy Premier League") {
            LabeledContent("Your team ID") { TextField("", value: $fplEntry, format: .number.grouping(.never)).frame(width: 120) }
            Button("Open FPL") { NSWorkspace.shared.open(URL(string: "https://fantasy.premierleague.com/my-team")!) }
            Text("Same idea: Points page, number after /entry/. Live scores, the table, games and player stats show in the Sports page.").font(.caption).foregroundStyle(.secondary)
        }
        if larp { LarpPane() }
    }
}

struct LarpPane: View {
    @AppStorage("paperSol") var paperSol = 10.0
    @AppStorage("easyMode") var easy = true
    @AppStorage("larpUnlocked") var larp = false
    var body: some View {
        Section("Meme coin terminal") {
            Text("Made-up Solana meme coins that trade like real ones: pumps, dumps, rugs, a new launch every 30 seconds, other traders, candles, zoom and indicators.")
                .font(.caption).foregroundStyle(.secondary)
            LabeledContent("Starting wallet") {
                HStack { TextField("", value: $paperSol, format: .number).frame(width: 80); Text("SOL") }
            }
            Toggle("Easy mode: after you buy, 3 in 4 moves go up", isOn: $easy)
            Button("Open Terminal") { Larp.shared.openTrading() }
        }
        Section { Button("Hide Larp") { larp = false } }
    }
}

struct AboutPane: View {
    @AppStorage("weatherCity") var city = ""
    @AppStorage("spRefresh") var spotify = ""
    @AppStorage("schedule") var schedule = "[]"
    @AppStorage("larpUnlocked") var larp = false
    @State var taps = 0

    var body: some View {
        Section("Getting started") {
            row(AXIsProcessTrusted(), "Allow Accessibility", "Volume keys, window snapping, calls and notifications (Activities)")
            row(!city.isEmpty, "Add your city", "Weather when you open your Mac (Tools)")
            row(!spotify.isEmpty, "Connect Spotify", "Optional: see what's playing on your iPhone (Spotify)")
            row(schedule != "[]", "Add your timetable", "Optional: class reminders and panic keys (Students)")
            row(Messages.canRead, "Allow Full Disk Access", "Optional: read your conversations in Contacts")
        }
        Section("What everything does") {
            explain("The island", "Hover the notch to open it. Pages sit either side of the notch; click an empty spot for the rest (choose which in Layout).")
            explain("Music", "Spotify or Apple Music with cover, synced lyrics, a draggable progress bar, like, shuffle and one-click playlists. Click the cover to open the app.")
            explain("Clock", "Timer, stopwatch and alarms on one page. Alarms ring in the island with Snooze and Stop.")
            explain("Shelf", "Drop files on the notch to keep them. New screenshots and anything you copy land here. Right-click to convert, AirDrop or bin. Windows dragged onto the notch wait here too.")
            explain("Weather", "Today and the week ahead; the icon and high/low show when you unlock.")
            explain("Schedule", "Your two-week timetable with a reminder before each class.")
            explain("Ask", "Type commands: “timer 10 min”, “alarm 7am”, “open Safari”, “message Mum hi”, “call Dad”, “volume 30”, sums, or anything to search. The mic opens Siri.")
            explain("Map", "Search any place, get driving, walking or public transport times, zoom and scroll around. Open in Maps hands the trip to Apple Maps, which can send it to your iPhone.")
            explain("Sports", "Official NBA Fantasy and Fantasy Premier League: your team's live points, your league table, games happening now and every player's stats. Add your team IDs in Extras.")
            explain("Contacts", "Search people, open a conversation to scroll your messages and reply, call or FaceTime, or use the keypad. Calls start without a second click.")
            explain("Notifications", "Banners from other apps appear in the island and are kept on this page. Incoming FaceTime and iPhone calls get Accept and Decline.")
            explain("Activities", "Replaces the volume and brightness pop-ups (in the island or as a bar on the screen edge), shows charging, low battery, AirPods, unlocking, calls and screen-time breaks.")
            explain("Windows", "Drag a window to a screen edge or corner to snap it, or near the notch to pick a layout or tuck it away.")
            explain("Students", "A panic key jumps to Classroom (or any app) and mutes sound; the back key returns you.")
            explain("Lock screen", "The music player and lyrics in the middle of the lock screen. Click the cover for the full-screen view with the blurred cover and scrolling lyrics; click again to shrink it.")
        }
        Section("Credits") {
            Text("Made by Sully and Claude").font(.headline)
                .onTapGesture { taps += 1; if taps >= 5 { larp = true } }
            if taps > 0 { Text(Array(repeating: "Sully", count: min(taps, 5)).joined(separator: " ")).font(.caption).foregroundStyle(.secondary) }
            if larp { Text("Larp unlocked. It's in Extras.").font(.caption).foregroundStyle(.orange) }
        }
    }
    func row(_ done: Bool, _ title: String, _ sub: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: done ? "checkmark.circle.fill" : "circle").foregroundStyle(done ? Color.green : Color.secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                Text(sub).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
    func explain(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.system(size: 12, weight: .semibold))
            Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - App

final class IslandPanel: NSPanel { override var canBecomeKey: Bool { true } }   // so first click lands on buttons

final class App: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let m = Model()
    var panel: NSPanel!, item: NSStatusItem!, settings: NSWindow?
    var tap: CFMachPort?
    var holdStart = Date(), holdCode = -1
    var volTarget: Float?, brightTarget: Float?   // keys set a target; the 30 Hz loop glides towards it
    var lastVol: Float?, lastBright: Float?
    var snap: WindowSnap?
    var lock: LockScreen?

    func showVolume(_ v: Float) {
        let mute = Sys.muted()
        let icon = mute || v == 0 ? "speaker.slash.fill" : v < 0.33 ? "speaker.wave.1.fill" : v < 0.66 ? "speaker.wave.2.fill" : "speaker.wave.3.fill"
        m.show(HUD(icon: icon, right: mute ? "Muted" : "\(Int((v * 100).rounded()))%", level: mute ? 0 : Double(v), kind: "volume"))
    }
    func showBrightness(_ b: Float) {
        m.show(HUD(icon: "sun.max.fill", right: "\(Int((b * 100).rounded()))%", level: Double(b), kind: "brightness"))
    }

    // Swallow the volume/brightness keys (so macOS draws no pop-up) and apply them ourselves.
    // Needs Accessibility permission; created as soon as it's granted.
    func syncKeyTap() {
        let want = UserDefaults.standard.bool(forKey: "hideSystemHUD")
        if want, tap == nil, AXIsProcessTrusted() {
            tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                    eventsOfInterest: CGEventMask(1 << 14),   // NX_SYSDEFINED: media keys
                                    callback: { _, type, event, info in
                let app = Unmanaged<App>.fromOpaque(info!).takeUnretainedValue()
                if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                    if let t = app.tap { CGEvent.tapEnable(tap: t, enable: true) }
                    return Unmanaged.passUnretained(event)
                }
                return app.handleKey(event) ? nil : Unmanaged.passUnretained(event)
            }, userInfo: Unmanaged.passUnretained(self).toOpaque())
            if let t = tap {
                CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, t, 0), .commonModes)
            }
        }
        if let t = tap, CGEvent.tapIsEnabled(tap: t) != want { CGEvent.tapEnable(tap: t, enable: want) }
    }

    func handleKey(_ e: CGEvent) -> Bool {
        guard let ns = NSEvent(cgEvent: e), ns.type == .systemDefined, ns.subtype.rawValue == 8 else { return false }
        let code = (ns.data1 & 0xFFFF0000) >> 16
        let down = (ns.data1 & 0xFF00) >> 8 == 0xA
        let repeating = ns.data1 & 0x1 == 1
        if down && (!repeating || code != holdCode) { holdStart = Date(); holdCode = code }
        // Holding a key speeds up after about a second, then again after two.
        let held = Date().timeIntervalSince(holdStart)
        let ramp: Float = held < 0.5 ? 1 : Float(1 + min(held - 0.5, 2.5) * 2)   // smoothly up to 6× while held
        let step = Float(UserDefaults.standard.double(forKey: "keyStep")) / 100 * ramp
        switch code {
        case 0, 1:   // NX_KEYTYPE_SOUND_UP / SOUND_DOWN
            if down {
                let v = min(1, max(0, (volTarget ?? Sys.volume() ?? 0) + (code == 0 ? step : -step)))
                if Sys.muted() { Sys.setMuted(false) }
                volTarget = v; showVolume(v)
            }
            return true
        case 7:      // NX_KEYTYPE_MUTE
            if down { Sys.setMuted(!Sys.muted()); showVolume(Sys.volume() ?? 0) }
            return true
        case 2, 3:   // NX_KEYTYPE_BRIGHTNESS_UP / DOWN
            guard let b = Sys.brightness() else { return false }
            if down {
                let nb = min(1, max(0, (brightTarget ?? b) + (code == 2 ? step : -step)))
                brightTarget = nb; showBrightness(nb)
            }
            return true
        default: return false
        }
    }

    var screen: NSScreen { NSScreen.screens.first { $0.safeAreaInsets.top > 0 } ?? NSScreen.main! }

    func applicationDidFinishLaunching(_ n: Notification) {
        NSApp.setActivationPolicy(.accessory)
        let s = screen
        if s.safeAreaInsets.top > 0, let l = s.auxiliaryTopLeftArea, let r = s.auxiliaryTopRightArea {
            m.notchH = s.safeAreaInsets.top; m.notchW = s.frame.width - l.width - r.width
        }
        panel = IslandPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .statusBar; panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.contentView = FirstMouseHostingView(rootView: IslandView(m: m))
        panel.ignoresMouseEvents = true
        layout(); panel.orderFrontRegardless()
        sidePanel = IslandPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        sidePanel.level = .statusBar; sidePanel.isOpaque = false; sidePanel.backgroundColor = .clear; sidePanel.hasShadow = false
        sidePanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        sidePanel.contentView = FirstMouseHostingView(rootView: SideHUDView(m: m))
        sidePanel.ignoresMouseEvents = true
        layoutSide(); sidePanel.orderFrontRegardless()
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in self?.layout() }

        // Poll the mouse: reliable for a non-activating panel. Panel is click-through except over the island.
        var leftAt: Date?, enteredAt: Date?, frame = 0
        Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [self] _ in
            let d = UserDefaults.standard
            frame += 1
            let sz = m.size, f = panel.frame
            let pad: CGFloat = m.expanded ? 10 : 4
            let rect = CGRect(x: f.midX - sz.width / 2, y: f.maxY - sz.height, width: sz.width, height: sz.height).insetBy(dx: -pad, dy: -pad)
            let over = rect.contains(NSEvent.mouseLocation)
            panel.ignoresMouseEvents = !over

            // Glide volume and brightness towards what the keys asked for.
            if let t = volTarget, let v = Sys.volume() {
                let nv = abs(t - v) < 0.004 ? t : v + (t - v) * 0.45
                Sys.setVolume(nv); lastVol = nv
                if nv == t { volTarget = nil }
            }
            if let t = brightTarget, let b = Sys.brightness() {
                let nb = abs(t - b) < 0.004 ? t : b + (t - b) * 0.45
                Sys.setBrightness(nb); lastBright = nb
                if nb == t { brightTarget = nil }
            }
            if frame % 15 == 0 { m.checkClipboard() }
            if frame % 6 == 0, m.autoCallUntil > Date() { m.checkIncoming() }
            if frame % 3 == 0 {
                if let v = Sys.volume() {
                    if let l = lastVol, abs(v - l) > 0.001, d.bool(forKey: "hudVolume") {
                        showVolume(v)
                    }
                    lastVol = v
                }
                if let b = Sys.brightness() {
                    if let l = lastBright, abs(b - l) > 0.001, d.bool(forKey: "hudBrightness") {
                        showBrightness(b)
                    }
                    lastBright = b
                }
            }
            // The edge volume bar: clickable while it's out, stays while hovered.
            if m.sideHUD != nil {
                if frame % 30 == 0 { layoutSide() }
                let overSide = sidePanel.frame.contains(NSEvent.mouseLocation)
                sidePanel.ignoresMouseEvents = !overSide
                if overSide { m.sideUntil = max(m.sideUntil, Date().addingTimeInterval(0.6)) }
                else if Date() > m.sideUntil { m.sideHUD = nil }
            } else if !sidePanel.ignoresMouseEvents { sidePanel.ignoresMouseEvents = true }
            // An activity is showing: keep it while hovered, otherwise let it time out.
            if m.snapMode { return }
            if m.hud != nil {
                if over {
                    m.hudUntil = max(m.hudUntil, Date().addingTimeInterval(0.6))
                    // Hovering the weather shows the full details.
                    if m.hud?.kind == "weather", m.hud?.below.isEmpty == true, let w = m.wx {
                        m.hud?.below = "\(w.temp)° now  ·  \(w.text)  ·  \(w.name)"
                    }
                }
                else if Date() > m.hudUntil { m.hud = nil }
                return
            }
            if over {
                leftAt = nil
                if enteredAt == nil { enteredAt = Date() }
                if !m.expanded, d.bool(forKey: "openOnHover"), Date().timeIntervalSince(enteredAt!) >= d.double(forKey: "hoverDelay") { m.expanded = true }
            } else {
                enteredAt = nil
                // grace period so brushing the edge doesn't make it flicker
                if m.expanded && !m.typing { if leftAt == nil { leftAt = Date() } else if Date().timeIntervalSince(leftAt!) >= d.double(forKey: "closeDelay") { m.expanded = false; leftAt = nil } }
            }
        }
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [self] _ in m.tick(); syncKeyTap() }
        let ud = UserDefaults.standard
        if ud.bool(forKey: "hideSystemHUD") || ud.bool(forKey: "snapOn") || ud.bool(forKey: "stashOn") {
            AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
        }
        snap = WindowSnap(app: self)
        lock = LockScreen(app: self)
        m.startFeeds()
        // Without this macOS "App Naps" the app when nothing of it looks visible (like on the lock screen) and its timers stall.
        napBlock = ProcessInfo.processInfo.beginActivity(options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical],
                                                         reason: "Live island and lock screen player")
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] n in
            let id = (n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier ?? ""
            if id.localizedCaseInsensitiveContains("siri"), UserDefaults.standard.bool(forKey: "siriHUD") {
                self?.m.show(HUD(icon: "waveform", color: .purple, right: "Siri", below: "Listening…", kind: "siri"), for: 4)
            }
        }
        registerHotKeys()
        HotKeys.set(id: 3, key: 2, mods: controlKey | optionKey | cmdKey) { [weak self] in self?.m.dumpAX() }   // ⌃⌥⌘D
        NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in self?.registerHotKeys() }
        if !UserDefaults.standard.bool(forKey: "onboarded") {
            UserDefaults.standard.set(true, forKey: "onboarded")
            showSettings(.about)
        }
        // IOBluetooth needs the Info.plist text (the .app has it); without it macOS would stop the app.
        if Bundle.main.object(forInfoDictionaryKey: "NSBluetoothAlwaysUsageDescription") != nil {
            IOBluetoothDevice.register(forConnectNotifications: self, selector: #selector(btConnected(_:device:)))
        }
        m.refreshDevices()
        m.loadContacts()
        if Bundle.main.object(forInfoDictionaryKey: "NSLocationWhenInUseUsageDescription") != nil { m.location.requestWhenInUseAuthorization() }
        // Opening the Mac: weather if set up, otherwise the unlock icon.
        let greet: (Notification) -> Void = { [self] _ in
            let d = UserDefaults.standard
            if d.bool(forKey: "weatherOn"), let w = m.weatherHUD { m.show(w, for: 4) }
            else if d.bool(forKey: "hudUnlock") { m.show(HUD(icon: "lock.open.fill", color: .green, kind: "unlock"), for: 1.6) }
        }
        DistributedNotificationCenter.default().addObserver(forName: .init("com.apple.screenIsUnlocked"), object: nil, queue: .main, using: greet)
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { n in
            // No password on wake means no unlock event, so greet here instead.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                let locked = (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false
                if !locked { greet(n) }
            }
        }
        m.tick()

        // Accessory apps have no menu bar, so Cmd+C/V/X/A need an Edit menu to work in text fields.
        let main = NSMenu(), editItem = NSMenuItem(), edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit; main.addItem(editItem); NSApp.mainMenu = main

        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = NSImage(systemSymbolName: "capsule.fill", accessibilityDescription: "UglyNotch")
        let menu = NSMenu()
        menu.delegate = self
        menu.addItem(withTitle: "Settings…", action: #selector(openSettings), keyEquivalent: ",").target = self
        permItem = menu.addItem(withTitle: "", action: #selector(openAX), keyEquivalent: "")
        permItem?.target = self
        menu.addItem(withTitle: "Save Call Layout (⌃⌥⌘D)", action: #selector(dumpCalls), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit", action: #selector(NSApplication.terminate), keyEquivalent: "q")
        item.menu = menu
    }

    // Fixed panel big enough for the expanded island; resizing mid-animation caused the glitches.
    func layout() {
        let f = screen.frame, w: CGFloat = 700, h = m.notchH + 420
        panel.setFrame(NSRect(x: f.midX - w / 2, y: f.maxY - h, width: w, height: h), display: true)
    }
    @objc func btConnected(_ note: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        guard UserDefaults.standard.bool(forKey: "hudBluetooth") else { return }
        let name = device.name ?? "Bluetooth device"
        let icon = name.localizedCaseInsensitiveContains("airpods") ? "airpods" : "headphones"
        m.show(HUD(icon: icon, color: .white, right: "Connected", below: name, kind: "bt"), for: 3.5)
        device.register(forDisconnectNotification: self, selector: #selector(btDisconnected(_:device:)))
        // Battery shows up in system_profiler a moment after connecting.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [self] in
            m.refreshDevices { [self] in
                if let d = m.devices.first(where: { $0.name == name }), !d.battery.isEmpty, m.hud?.kind == "bt" {
                    m.hud?.below = "\(name)  ·  \(d.battery)"
                    m.hudUntil = Date().addingTimeInterval(3)
                }
            }
        }
    }
    @objc func btDisconnected(_ note: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        guard UserDefaults.standard.bool(forKey: "hudBluetooth") else { return }
        m.show(HUD(icon: "headphones", color: .gray, right: "Disconnected", kind: "bt"), for: 2)
    }

    // MARK: Panic key (switch away) and back key
    var returnURL: URL?, mutedByPanic = false, pausedByPanic = false, hotKeySig = ""

    func registerHotKeys() {
        let d = UserDefaults.standard
        let on = d.bool(forKey: "panicOn")
        let sig = "\(on)-\(d.integer(forKey: "panicKey"))-\(d.integer(forKey: "panicMods"))-\(d.integer(forKey: "backKey"))-\(d.integer(forKey: "backMods"))"
        guard sig != hotKeySig else { return }
        hotKeySig = sig
        HotKeys.set(id: 1, key: on ? d.integer(forKey: "panicKey") : -1, mods: d.integer(forKey: "panicMods")) { [weak self] in self?.panic() }
        HotKeys.set(id: 2, key: on ? d.integer(forKey: "backKey") : -1, mods: d.integer(forKey: "backMods")) { [weak self] in self?.goBack() }
    }

    var panicTarget: URL? {
        let path = UserDefaults.standard.string(forKey: "panicApp") ?? ""
        return path.isEmpty ? NSWorkspace.shared.urlForApplication(withBundleIdentifier: Chrome.id) ?? URL(fileURLWithPath: "/Applications/Safari.app") : URL(fileURLWithPath: path)
    }

    func panic() {
        let d = UserDefaults.standard, ws = NSWorkspace.shared
        guard let target = panicTarget else { return }
        if let front = ws.frontmostApplication, front.bundleURL != target, front.processIdentifier != getpid() {
            returnURL = front.bundleURL
            if d.bool(forKey: "panicHide") { front.hide() }
        }
        if d.bool(forKey: "panicMute"), !Sys.muted() { Sys.setMuted(true); mutedByPanic = true }
        if d.bool(forKey: "panicPause"), m.playing { m.control("playpause"); pausedByPanic = true }
        m.expanded = false; m.hud = nil
        let raw = (d.string(forKey: "panicURL") ?? "").trimmingCharacters(in: .whitespaces)
        let page = raw.isEmpty ? nil : URL(string: raw.contains("://") ? raw : "https://" + raw)
        let profile = d.string(forKey: "panicProfile") ?? ""
        if let running = ws.runningApplications.first(where: { $0.bundleURL == target }) {
            running.unhide(); running.activate()   // already open: just bring its windows forward
        } else if !profile.isEmpty, Bundle(url: target)?.bundleIdentifier == Chrome.id {
            let p = Process()   // Chrome picks the account from a launch argument
            p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            p.arguments = ["-a", target.path, "--args", "--profile-directory=\(profile)"] + (page.map { [$0.absoluteString] } ?? [])
            try? p.run()
        } else if let page {
            ws.open([page], withApplicationAt: target, configuration: NSWorkspace.OpenConfiguration())
        } else {
            ws.openApplication(at: target, configuration: NSWorkspace.OpenConfiguration())
        }
    }

    func goBack() {
        let d = UserDefaults.standard, ws = NSWorkspace.shared
        if mutedByPanic { Sys.setMuted(false); mutedByPanic = false }
        if pausedByPanic { m.control("playpause"); pausedByPanic = false }
        if d.bool(forKey: "backHideTarget"), let t = panicTarget { ws.runningApplications.first { $0.bundleURL == t }?.hide() }
        let custom = d.string(forKey: "backApp") ?? ""
        guard let url = d.string(forKey: "backMode") == "app" && !custom.isEmpty ? URL(fileURLWithPath: custom) : returnURL else { return }
        if let running = ws.runningApplications.first(where: { $0.bundleURL == url }) {
            running.unhide(); running.activate()
        } else {
            ws.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        }
    }

    var napBlock: NSObjectProtocol?
    var sidePanel: NSPanel!
    func layoutSide() {
        let f = screen.frame, w: CGFloat = 56, h: CGFloat = 260
        let left = UserDefaults.standard.string(forKey: "volumeSide") == "left"
        sidePanel.setFrame(NSRect(x: left ? f.minX : f.maxX - w, y: f.midY - h / 2, width: w, height: h), display: true)
    }
    var permItem: NSMenuItem?
    func menuWillOpen(_ menu: NSMenu) {
        permItem?.title = AXIsProcessTrusted() ? "Accessibility: On" : "Accessibility: Off. Click to fix"
    }
    @objc func dumpCalls() { m.dumpAX() }
    @objc func openAX() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }
    @objc func openSettings() { showSettings(nil) }
    func showSettings(_ cat: Cat?) {
        if settings == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 520), styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
            w.contentView = NSHostingView(rootView: SettingsView(spotify: m.spotify, cat: cat ?? .appearance))
            w.title = "UglyNotch Settings"; w.isReleasedWhenClosed = false; w.center()
            settings = w
        }
        NSApp.activate(ignoringOtherApps: true); settings?.makeKeyAndOrderFront(nil)
    }
}

UserDefaults.standard.register(defaults: D.all)
assert(ICS.parse(ICS.sample).map(\.title) == ["Maths 10, Period 1", "Sports Carnival"] && ICS.parse(ICS.sample)[1].allDay)
assert(Calc.eval("2+3*4") == 14 && Calc.eval("(1+2)/4") == 0.75 && Calc.eval("2+") == nil)
assert(Model.parseTime("6pm") == 1080 && Model.parseTime("7:30") == 450 && Model.parseTime("12am") == 0)
assert(Lesson.parseCSV(Lesson.template).map(\.subject) == ["Maths", "English", "Science"])
assert(Fav.uri(from: "https://open.spotify.com/intl-de/playlist/abc123?si=x") == "spotify:playlist:abc123")
assert(Model.parseLRC("[01:02.50] hello\n[00:03.00]").map(\.t) == [62.5, 3])
// A small month calendar: click a day to see it, arrows change month, dots mark days with something on.
struct MiniCalendar: View {
    @Binding var selected: Date
    @Binding var month: Date
    var accent: Color
    var hasItems: (Date) -> Bool
    let cal = Calendar.current

    var days: [Date?] {
        guard let interval = cal.dateInterval(of: .month, for: month) else { return [] }
        let first = interval.start
        let lead = (cal.component(.weekday, from: first) + 5) % 7   // Monday first
        let count = cal.range(of: .day, in: .month, for: first)?.count ?? 30
        return Array(repeating: nil, count: lead) + (0..<count).map { cal.date(byAdding: .day, value: $0, to: first) }
    }

    var body: some View {
        VStack(spacing: 4) {
            HStack {
                Button { month = cal.date(byAdding: .month, value: -1, to: month) ?? month } label: { Image(systemName: "chevron.left").font(.system(size: 10, weight: .bold)) }
                    .buttonStyle(.plain).frame(width: 20, height: 20)
                Spacer()
                Text(month.formatted(.dateTime.month(.wide).year())).font(.system(size: 12, weight: .semibold))
                Spacer()
                Button { month = cal.date(byAdding: .month, value: 1, to: month) ?? month } label: { Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold)) }
                    .buttonStyle(.plain).frame(width: 20, height: 20)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 7), spacing: 2) {
                ForEach(Array(["M", "T", "W", "T", "F", "S", "S"].enumerated()), id: \.offset) { _, d in
                    Text(d).font(.system(size: 9, weight: .semibold)).opacity(0.45)
                }
                ForEach(Array(days.enumerated()), id: \.offset) { _, day in
                    if let day {
                        let isSel = cal.isDate(day, inSameDayAs: selected), isToday = cal.isDateInToday(day)
                        Button { selected = day } label: {
                            VStack(spacing: 1) {
                                Text("\(cal.component(.day, from: day))").font(.system(size: 11, weight: isSel || isToday ? .bold : .regular).monospacedDigit())
                                Circle().fill(hasItems(day) ? (isSel ? Color.white : accent) : Color.clear).frame(width: 3, height: 3)
                            }
                            .frame(width: 24, height: 24)
                            .background(isSel ? accent.opacity(0.85) : Color.clear, in: Circle())
                            .overlay(Circle().stroke(isToday && !isSel ? accent : Color.clear, lineWidth: 1))
                            .contentShape(Circle())
                        }.buttonStyle(.plain)
                    } else {
                        Color.clear.frame(width: 24, height: 24)
                    }
                }
            }
        }
        .padding(8)
        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

// MARK: - Map: search, directions, zoom and pan; "Open in Maps" hands the route to Apple Maps (which can send it to your iPhone).

struct MapPage: View {
    @ObservedObject var m: Model
    var focus: FocusState<Bool>.Binding
    @State var position: MapCameraPosition = .userLocation(fallback: .automatic)
    @State var query = ""
    @State var results: [MKMapItem] = []
    @State var dest: MKMapItem?
    @State var route: MKRoute?
    @State var eta: TimeInterval?
    @State var mode = 0            // 0 drive, 1 walk, 2 transit
    @State var region: MKCoordinateRegion?
    @State var note = ""

    var body: some View {
        ZStack(alignment: .top) {
            Map(position: $position) {
                UserAnnotation()
                if let d = dest { Marker(d.name ?? "Destination", coordinate: d.placemark.coordinate).tint(.red) }
                if let r = route { MapPolyline(r.polyline).stroke(.blue, lineWidth: 5) }
            }
            .mapStyle(.standard(elevation: .realistic))
            .mapControls {
                MapCompass()
                MapScaleView()
                MapZoomStepper()
                MapPitchToggle()
            }
            .onMapCameraChange { ctx in region = ctx.region }
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").font(.system(size: 12)).opacity(0.6)
                    TextField("Search for a place or address", text: $query).textFieldStyle(.plain).focused(focus).onSubmit { search() }
                    if !query.isEmpty {
                        Button { query = ""; results = []; note = "" } label: { Image(systemName: "xmark.circle.fill").opacity(0.5) }.buttonStyle(.plain)
                    }
                    Button { position = .userLocation(fallback: .automatic) } label: { Image(systemName: "location.fill").font(.system(size: 12)) }
                        .buttonStyle(.plain).help("Show where I am")
                }
                .padding(.horizontal, 12).frame(height: 32).background(Color.black.opacity(0.7), in: Capsule())
                ForEach(Array(results.enumerated()), id: \.offset) { _, item in
                    Button { go(item) } label: {
                        VStack(alignment: .leading, spacing: 0) {
                            Text(item.name ?? "Place").font(.system(size: 12, weight: .semibold))
                            Text(item.placemark.title ?? "").font(.system(size: 10)).opacity(0.6).lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 12).padding(.vertical, 5)
                        .background(Color.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }.buttonStyle(.plain)
                }
                if !note.isEmpty {
                    Text(note).font(.system(size: 11)).padding(.horizontal, 10).padding(.vertical, 4).background(Color.black.opacity(0.7), in: Capsule())
                }
            }
            .padding(8)

            if let d = dest {
                VStack {
                    Spacer()
                    routeBar(d)
                }.padding(8)
            }
        }
    }

    func routeBar(_ d: MKMapItem) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 0) {
                Text(d.name ?? "Destination").font(.system(size: 12, weight: .semibold)).lineLimit(1)
                Text(summary).font(.system(size: 11)).opacity(0.75).lineLimit(1)
            }
            Spacer()
            Picker("", selection: $mode) {
                Image(systemName: "car.fill").tag(0)
                Image(systemName: "figure.walk").tag(1)
                Image(systemName: "tram.fill").tag(2)
            }
            .pickerStyle(.segmented).labelsHidden().frame(width: 110)
            .onChange(of: mode) { _, _ in go(d) }
            Button("Open in Maps") { openInMaps(d) }.controlSize(.small)
            Button { dest = nil; route = nil; eta = nil } label: { Image(systemName: "xmark").font(.system(size: 11, weight: .bold)) }.buttonStyle(.plain)
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
        .background(Color.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    var summary: String {
        guard let t = route?.expectedTravelTime ?? eta else { return "Working out the route…" }
        let mins = Int(t / 60)
        var s = mins >= 60 ? "\(mins / 60) h \(mins % 60) min" : "\(max(1, mins)) min"
        if let r = route { s += "  ·  " + Measurement(value: r.distance, unit: UnitLength.meters).formatted(.measurement(width: .abbreviated, usage: .road)) }
        return s + "  ·  arrive " + Date().addingTimeInterval(t).formatted(date: .omitted, time: .shortened)
    }

    func search() {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return }
        let req = MKLocalSearch.Request()
        req.naturalLanguageQuery = q
        if let region { req.region = region }
        MKLocalSearch(request: req).start { resp, _ in
            results = Array((resp?.mapItems ?? []).prefix(4))
            note = results.isEmpty ? "No results for “\(q)”." : ""
        }
    }

    func go(_ item: MKMapItem) {
        results = []; dest = item; route = nil; eta = nil; note = ""
        focus.wrappedValue = false
        let req = MKDirections.Request()
        req.source = MKMapItem.forCurrentLocation()
        req.destination = item
        req.transportType = mode == 0 ? .automobile : mode == 1 ? .walking : .transit
        let dirs = MKDirections(request: req)
        if mode == 2 {
            // MapKit gives public transport times but no line to draw; Apple Maps shows the full trip.
            position = .item(item)
            dirs.calculateETA { r, _ in
                eta = r?.expectedTravelTime
                if r == nil { note = "No public transport times here. Try Open in Maps." }
            }
        } else {
            dirs.calculate { r, _ in
                route = r?.routes.first
                if let rt = route {
                    let box = rt.polyline.boundingMapRect
                    position = .rect(box.insetBy(dx: -box.width * 0.2, dy: -box.height * 0.25))
                } else {
                    position = .item(item)
                    note = "Couldn't get directions. Is Location Services on for UglyNotch?"
                }
            }
        }
    }

    func openInMaps(_ d: MKMapItem) {
        let modes = [MKLaunchOptionsDirectionsModeDriving, MKLaunchOptionsDirectionsModeWalking, MKLaunchOptionsDirectionsModeTransit]
        d.openInMaps(launchOptions: [MKLaunchOptionsDirectionsModeKey: modes[mode]])
    }
}

// MARK: - Sports: official NBA Fantasy and Fantasy Premier League. Both sites run the same public JSON API,
// so one client serves both. Your team ID is the number after /entry/ in the address of your Points page.

final class Fantasy: ObservableObject {
    struct Player: Identifiable { let id: Int; let name: String; let team: Int; let cost: Double; let total: Int; let form: String; let stats: [(String, String)] }
    struct Fixture: Identifiable { let id: Int; let home: Int; let away: Int; let hs: Int?; let aws: Int?; let started: Bool; let finished: Bool; let kickoff: Date? }
    struct Pick: Identifiable { let id: Int; let slot: Int; let mult: Int; let captain: Bool }
    struct Row: Identifiable { let id: Int; let rank: Int; let team: String; let manager: String; let total: Int; let week: Int }
    struct League: Identifiable { let id: Int; let name: String }

    static let nba = Fantasy(base: "https://nbafantasy.nba.com/api", key: "nbaEntry",
                             statKeys: [("PTS", "points_scored"), ("REB", "rebounds"), ("AST", "assists"), ("STL", "steals"), ("BLK", "blocks")])
    static let fpl = Fantasy(base: "https://fantasy.premierleague.com/api", key: "fplEntry",
                             statKeys: [("G", "goals_scored"), ("A", "assists"), ("CS", "clean_sheets"), ("MIN", "minutes")])

    let base: String, key: String, statKeys: [(String, String)]
    @Published var players: [Int: Player] = [:]
    @Published var teams: [Int: String] = [:]
    @Published var event = 0
    @Published var eventName = ""
    @Published var fixtures: [Fixture] = []
    @Published var live: [Int: Int] = [:]
    @Published var picks: [Pick] = []
    @Published var entryName = ""
    @Published var overall = 0
    @Published var rank = 0
    @Published var weekPoints = 0
    @Published var leagues: [League] = []
    @Published var table: [Row] = []
    @Published var leagueName = ""
    @Published var error = ""
    var bootAt = Date.distantPast

    init(base: String, key: String, statKeys: [(String, String)]) {
        self.base = base; self.key = key; self.statKeys = statKeys
    }

    func get(_ path: String) async -> Any? {
        guard let u = URL(string: base + path) else { return nil }
        var r = URLRequest(url: u)
        r.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        guard let (d, resp) = try? await URLSession.shared.data(for: r), (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return try? JSONSerialization.jsonObject(with: d)
    }
    func n(_ v: Any?) -> Int { (v as? NSNumber)?.intValue ?? Int(v as? String ?? "") ?? 0 }
    func str(_ v: Any?) -> String { (v as? String) ?? (v as? NSNumber)?.stringValue ?? "" }

    @MainActor func refresh() async {
        // Players, teams and the current round change slowly: reload them every 15 minutes.
        if players.isEmpty || Date().timeIntervalSince(bootAt) > 900 {
            guard let j = await get("/bootstrap-static/") as? [String: Any] else { error = "Couldn't reach the fantasy site."; return }
            bootAt = Date()
            var t: [Int: String] = [:]
            for x in j["teams"] as? [[String: Any]] ?? [] { t[n(x["id"])] = str(x["short_name"]).isEmpty ? str(x["name"]) : str(x["short_name"]) }
            teams = t
            var p: [Int: Player] = [:]
            for x in j["elements"] as? [[String: Any]] ?? [] {
                let id = n(x["id"])
                p[id] = Player(id: id, name: str(x["web_name"]), team: n(x["team"]), cost: Double(n(x["now_cost"])) / 10,
                               total: n(x["total_points"]), form: str(x["form"]), stats: statKeys.map { ($0.0, str(x[$0.1])) })
            }
            players = p
            let events = j["events"] as? [[String: Any]] ?? []
            let cur = events.first { ($0["is_current"] as? Bool) == true } ?? events.first { ($0["is_next"] as? Bool) == true }
            event = n(cur?["id"])
            eventName = str(cur?["name"])
        }
        guard event > 0 else { return }
        error = ""
        if let fx = await get("/fixtures/?event=\(event)") as? [[String: Any]] {
            let iso = ISO8601DateFormatter()
            fixtures = fx.map { x in
                Fixture(id: n(x["id"]), home: n(x["team_h"]), away: n(x["team_a"]),
                        hs: (x["team_h_score"] as? NSNumber)?.intValue, aws: (x["team_a_score"] as? NSNumber)?.intValue,
                        started: x["started"] as? Bool ?? false,
                        finished: (x["finished"] as? Bool ?? false) || (x["finished_provisional"] as? Bool ?? false),
                        kickoff: iso.date(from: str(x["kickoff_time"])))
            }
        }
        if let lj = await get("/event/\(event)/live/") as? [String: Any] {
            var l: [Int: Int] = [:]
            for x in lj["elements"] as? [[String: Any]] ?? [] { l[n(x["id"])] = n((x["stats"] as? [String: Any])?["total_points"]) }
            live = l
        }
        let id = UserDefaults.standard.integer(forKey: key)
        guard id > 0 else { return }
        if let e = await get("/entry/\(id)/") as? [String: Any] {
            entryName = str(e["name"])
            overall = n(e["summary_overall_points"])
            rank = n(e["summary_overall_rank"])
            let cl = ((e["leagues"] as? [String: Any])?["classic"] as? [[String: Any]]) ?? []
            // Your own leagues first ("x" = invitational), then the big public ones.
            leagues = cl.sorted { str($0["league_type"]) == "x" && str($1["league_type"]) != "x" }.map { League(id: n($0["id"]), name: str($0["name"])) }
        } else {
            error = "Couldn't find team \(id). Check the ID in Settings → Extras."
        }
        if let pk = await get("/entry/\(id)/event/\(event)/picks/") as? [String: Any] {
            picks = (pk["picks"] as? [[String: Any]] ?? []).map { x in
                Pick(id: n(x["element"]), slot: n(x["position"]), mult: n(x["multiplier"]), captain: x["is_captain"] as? Bool ?? false)
            }
            weekPoints = picks.reduce(0) { $0 + (live[$1.id] ?? 0) * $1.mult }
        }
        let chosen = UserDefaults.standard.integer(forKey: key + "League")
        if let lg = chosen > 0 ? chosen : leagues.first?.id, let lj = await get("/leagues-classic/\(lg)/standings/") as? [String: Any] {
            leagueName = str((lj["league"] as? [String: Any])?["name"])
            table = (((lj["standings"] as? [String: Any])?["results"] as? [[String: Any]]) ?? []).map { x in
                Row(id: n(x["entry"]), rank: n(x["rank"]), team: str(x["entry_name"]), manager: str(x["player_name"]), total: n(x["total"]), week: n(x["event_total"]))
            }
        }
    }
}

struct SportsPage: View {
    @AppStorage("sport") var sport = 0       // 0 NBA, 1 Premier League
    @AppStorage("sportTab") var tab = 0      // 0 team, 1 league, 2 games, 3 players
    @ObservedObject var nba = Fantasy.nba
    @ObservedObject var fpl = Fantasy.fpl
    @State var query = ""
    var focus: FocusState<Bool>.Binding
    var accent: Color
    var f: Fantasy { sport == 0 ? nba : fpl }
    var myID: Int { UserDefaults.standard.integer(forKey: f.key) }

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Picker("", selection: $sport) { Text("NBA").tag(0); Text("Premier League").tag(1) }
                    .pickerStyle(.segmented).labelsHidden().frame(width: 210)
                Spacer()
                Picker("", selection: $tab) { Text("My team").tag(0); Text("League").tag(1); Text("Games").tag(2); Text("Players").tag(3) }
                    .pickerStyle(.segmented).labelsHidden().frame(width: 290)
            }.controlSize(.small)
            if !f.error.isEmpty { Text(f.error).font(.caption).foregroundStyle(.orange) }
            switch tab {
            case 0: team
            case 1: league
            case 2: games
            default: playerList
            }
        }
        .task(id: sport) {
            while !Task.isCancelled {
                await f.refresh()
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }

    func hint(_ t: String) -> some View { Text(t).font(.callout).opacity(0.5).multilineTextAlignment(.center).frame(maxWidth: .infinity, maxHeight: .infinity) }
    func box() -> some ShapeStyle { Color.white.opacity(0.06) }
    func stat(_ k: String, _ v: String) -> some View {
        VStack(alignment: .trailing, spacing: 0) {
            Text(v).font(.system(size: 14, weight: .bold).monospacedDigit())
            Text(k).font(.system(size: 9)).opacity(0.5)
        }
    }

    @ViewBuilder var team: some View {
        if myID == 0 {
            hint("Add your \(sport == 0 ? "NBA Fantasy" : "FPL") team ID in Settings → Extras.")
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 14) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(f.entryName.isEmpty ? "Loading…" : f.entryName).font(.system(size: 14, weight: .bold)).lineLimit(1)
                    Text(f.eventName).font(.system(size: 10)).opacity(0.55)
                }
                Spacer()
                stat("Live", "\(f.weekPoints)")
                stat("Total", "\(f.overall)")
                stat("Rank", f.rank > 0 ? f.rank.formatted() : "–")
            }
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 3) {
                    ForEach(f.picks) { pk in
                        let p = f.players[pk.id]
                        HStack(spacing: 8) {
                            Text(p?.name ?? "—").font(.system(size: 12, weight: .semibold)).lineLimit(1)
                            if pk.captain {
                                Text("C").font(.system(size: 9, weight: .heavy)).frame(width: 16, height: 16).background(accent.opacity(0.5), in: Circle())
                            }
                            Text(f.teams[p?.team ?? 0] ?? "").font(.system(size: 10)).opacity(0.5)
                            Spacer()
                            Text("\((f.live[pk.id] ?? 0) * max(pk.mult, 1))").font(.system(size: 12, weight: .bold).monospacedDigit())
                        }
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(box(), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .opacity(pk.mult == 0 ? 0.45 : 1)   // bench
                    }
                }
            }
        }
    }

    @ViewBuilder var league: some View {
        if myID == 0 {
            hint("Add your team ID in Settings → Extras to see your leagues.")
        } else {
            HStack {
                Text(f.leagueName).font(.system(size: 13, weight: .bold)).lineLimit(1)
                Spacer()
                if f.leagues.count > 1 {
                    Menu("Change league") {
                        ForEach(f.leagues) { l in
                            Button(l.name) {
                                UserDefaults.standard.set(l.id, forKey: f.key + "League")
                                Task { await f.refresh() }
                            }
                        }
                    }.menuStyle(.borderlessButton).fixedSize().font(.caption)
                }
            }
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 3) {
                    ForEach(f.table) { r in
                        HStack(spacing: 8) {
                            Text("\(r.rank)").font(.system(size: 12, weight: .bold).monospacedDigit()).frame(width: 30, alignment: .leading)
                            VStack(alignment: .leading, spacing: 0) {
                                Text(r.team).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                                Text(r.manager).font(.system(size: 10)).opacity(0.5).lineLimit(1)
                            }
                            Spacer()
                            Text("\(r.week)").font(.system(size: 11).monospacedDigit()).opacity(0.6).frame(width: 40, alignment: .trailing)
                            Text("\(r.total)").font(.system(size: 12, weight: .bold).monospacedDigit()).frame(width: 56, alignment: .trailing)
                        }
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(r.id == myID ? accent.opacity(0.3) : Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                }
            }
        }
    }

    var games: some View {
        // Live first, then upcoming, then finished.
        let order = f.fixtures.sorted { a, b in
            func rank(_ x: Fantasy.Fixture) -> Int { x.started && !x.finished ? 0 : !x.started ? 1 : 2 }
            return rank(a) != rank(b) ? rank(a) < rank(b) : (a.kickoff ?? .distantFuture) < (b.kickoff ?? .distantFuture)
        }
        return ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 3) {
                if order.isEmpty { hint("No games this round.") }
                ForEach(order) { g in
                    HStack(spacing: 10) {
                        Text(f.teams[g.home] ?? "?").font(.system(size: 13, weight: .bold)).frame(width: 60, alignment: .trailing)
                        Text(g.started ? "\(g.hs ?? 0)  –  \(g.aws ?? 0)" : "vs").font(.system(size: 14, weight: .bold).monospacedDigit()).frame(width: 80)
                        Text(f.teams[g.away] ?? "?").font(.system(size: 13, weight: .bold)).frame(width: 60, alignment: .leading)
                        Spacer()
                        if g.started && !g.finished {
                            HStack(spacing: 4) { Circle().fill(.red).frame(width: 6, height: 6); Text("Live").font(.system(size: 11, weight: .semibold)) }
                        } else if g.finished {
                            Text("Final").font(.system(size: 11)).opacity(0.5)
                        } else if let k = g.kickoff {
                            Text(k.formatted(.dateTime.weekday(.abbreviated).hour().minute())).font(.system(size: 11)).opacity(0.6)
                        }
                    }
                    .padding(.horizontal, 8).padding(.vertical, 5)
                    .background(box(), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
            }
        }
    }

    var playerList: some View {
        let all = f.players.values
        let shown = query.isEmpty ? Array(all.sorted { $0.total > $1.total }.prefix(40))
                                  : Array(all.filter { $0.name.localizedCaseInsensitiveContains(query) }.sorted { $0.total > $1.total }.prefix(40))
        return VStack(spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").font(.system(size: 12)).opacity(0.5)
                TextField("Search players", text: $query).textFieldStyle(.plain).focused(focus)
            }
            .padding(.horizontal, 12).frame(height: 28).background(.white.opacity(0.1), in: Capsule())
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 3) {
                    ForEach(shown) { p in
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 0) {
                                HStack(spacing: 4) {
                                    Text(p.name).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                                    Text(f.teams[p.team] ?? "").font(.system(size: 10)).opacity(0.5)
                                }
                                Text(p.stats.filter { !$0.1.isEmpty }.map { "\($0.0) \($0.1)" }.joined(separator: "  ·  "))
                                    .font(.system(size: 10).monospacedDigit()).opacity(0.6).lineLimit(1)
                            }
                            Spacer()
                            stat("Form", p.form)
                            stat("$", String(format: "%.1f", p.cost))
                            stat("Pts", "\(p.total)")
                        }
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(box(), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                }
            }
        }
    }
}

// MARK: - Calendar feeds (Compass "Sync My Schedule" and any other iCal link)

struct CalEvent: Hashable { var title: String; var start: Date; var end: Date; var location: String; var allDay: Bool; var notes = "" }

// One row in the Schedule page: a timetable class or a calendar event.
struct AgendaItem: Hashable { var title: String; var room: String; var start: Date; var end: Date; var isClass: Bool; var teacher = "" }

enum ICS {
    static func parse(_ text: String) -> [CalEvent] {
        // Unfold continuation lines: a line starting with a space continues the one before.
        var lines: [String] = []
        for raw in text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n") {
            if raw.hasPrefix(" ") || raw.hasPrefix("\t"), !lines.isEmpty { lines[lines.count - 1] += raw.dropFirst() }
            else { lines.append(String(raw)) }
        }
        var out: [CalEvent] = []
        var cur: [String: (params: String, value: String)]?
        for l in lines {
            if l == "BEGIN:VEVENT" { cur = [:]; continue }
            if l == "END:VEVENT", let c = cur {
                if let s = c["DTSTART"].flatMap({ date($0.value, $0.params) }) {
                    let e = c["DTEND"].flatMap { date($0.value, $0.params) }?.date ?? s.date.addingTimeInterval(s.allDay ? 86_400 : 3600)
                    out.append(CalEvent(title: unescape(c["SUMMARY"]?.value ?? "Event"), start: s.date, end: e,
                                        location: unescape(c["LOCATION"]?.value ?? ""), allDay: s.allDay,
                                        notes: unescape(c["DESCRIPTION"]?.value ?? "")))
                }
                cur = nil
                continue
            }
            guard cur != nil, let colon = l.firstIndex(of: ":") else { continue }
            let head = l[..<colon]
            let parts = head.split(separator: ";", maxSplits: 1)
            cur?[String(parts.first ?? "").uppercased()] = (parts.count > 1 ? String(parts[1]) : "", String(l[l.index(after: colon)...]))
        }
        return out
    }
    static func date(_ v: String, _ params: String) -> (date: Date, allDay: Bool)? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        if params.contains("VALUE=DATE") || v.count == 8 {
            f.dateFormat = "yyyyMMdd"; f.timeZone = .current
            return f.date(from: v).map { ($0, true) }
        }
        if v.hasSuffix("Z") {
            f.dateFormat = "yyyyMMdd'T'HHmmss'Z'"; f.timeZone = TimeZone(identifier: "UTC")
        } else {
            f.dateFormat = "yyyyMMdd'T'HHmmss"
            let tz = params.components(separatedBy: ";").first { $0.hasPrefix("TZID=") }.map { String($0.dropFirst(5)).replacingOccurrences(of: "\"", with: "") }
            f.timeZone = tz.flatMap { TimeZone(identifier: $0) } ?? .current
        }
        return f.date(from: v).map { ($0, false) }
    }
    static func unescape(_ s: String) -> String {
        s.replacingOccurrences(of: "\\n", with: " ").replacingOccurrences(of: "\\N", with: " ")
            .replacingOccurrences(of: "\\,", with: ",").replacingOccurrences(of: "\\;", with: ";").replacingOccurrences(of: "\\\\", with: "\\")
    }
    static let sample = "BEGIN:VCALENDAR\r\nBEGIN:VEVENT\r\nDTSTART:20261214T223000Z\r\nDTEND:20261214T232000Z\r\nSUMMARY:Maths 10\\, Period 1\r\nLOCATION:B12\r\nEND:VEVENT\r\nBEGIN:VEVENT\r\nDTSTART;VALUE=DATE:20261215\r\nSUMMARY:Sports\r\n  Carnival\r\nEND:VEVENT\r\nEND:VCALENDAR"
}

// MARK: - Messages history (reads ~/Library/Messages/chat.db; needs Full Disk Access)

enum Messages {
    struct Msg: Identifiable { let id: Int64; let mine: Bool; let date: Date; let text: String }
    static var dbPath: String { NSHomeDirectory() + "/Library/Messages/chat.db" }
    static var canRead: Bool { FileManager.default.isReadableFile(atPath: dbPath) }

    static func history(_ handles: [String], limit: Int = 80) -> [Msg] {
        var db: OpaquePointer?
        guard sqlite3_open_v2(dbPath, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_close(db) }
        // Phone numbers are stored in different formats (0412…, +61412…), so match on the last 8 digits.
        let keys = handles.map { $0.contains("@") ? $0.lowercased() : "%" + String($0.filter(\.isNumber).suffix(8)) }.filter { $0.count > 4 }
        guard !keys.isEmpty else { return [] }
        let cond = keys.map { _ in "lower(h.id) LIKE ?" }.joined(separator: " OR ")
        let sql = "SELECT m.ROWID, m.is_from_me, m.date, m.text, m.attributedBody FROM message m JOIN handle h ON m.handle_id = h.ROWID WHERE \(cond) ORDER BY m.date DESC LIMIT \(limit)"
        var st: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(st) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (i, k) in keys.enumerated() { sqlite3_bind_text(st, Int32(i + 1), k, -1, transient) }
        var out: [Msg] = []
        while sqlite3_step(st) == SQLITE_ROW {
            let raw = sqlite3_column_int64(st, 2)
            let secs = raw > 1_000_000_000_000 ? Double(raw) / 1e9 : Double(raw)   // nanoseconds since 2001 on newer macOS
            var text = sqlite3_column_text(st, 3).map { String(cString: $0) } ?? ""
            if text.isEmpty, let blob = sqlite3_column_blob(st, 4) {
                text = decode(Data(bytes: blob, count: Int(sqlite3_column_bytes(st, 4)))) ?? ""
            }
            text = text.replacingOccurrences(of: "\u{FFFC}", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty { continue }
            out.append(Msg(id: sqlite3_column_int64(st, 0), mine: sqlite3_column_int(st, 1) == 1, date: Date(timeIntervalSinceReferenceDate: secs), text: text))
        }
        return out.reversed()
    }

    // Newer messages keep their text in an archived attributed string: it follows "NSString" and a length byte.
    static func decode(_ d: Data) -> String? {
        let b = [UInt8](d)
        guard let r = d.range(of: Data("NSString".utf8)) else { return nil }
        var i = r.upperBound + 5
        guard i < b.count else { return nil }
        var len = Int(b[i]); i += 1
        if len == 0x81 {
            guard i + 1 < b.count else { return nil }
            len = Int(b[i]) | Int(b[i + 1]) << 8; i += 2
        }
        guard len > 0, i + len <= b.count else { return nil }
        return String(bytes: b[i..<i + len], encoding: .utf8)
    }
}

// MARK: - Global shortcuts (Carbon hot keys: work in every app, no extra permission)

enum HotKeys {
    static var actions: [UInt32: () -> Void] = [:]
    static var refs: [UInt32: EventHotKeyRef] = [:]
    static var installed = false

    static func set(id: UInt32, key: Int, mods: Int, _ action: @escaping () -> Void) {
        if !installed {
            installed = true
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
                var hk = EventHotKeyID()
                GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                                  MemoryLayout<EventHotKeyID>.size, nil, &hk)
                DispatchQueue.main.async { HotKeys.actions[hk.id]?() }
                return noErr
            }, 1, &spec, nil, nil)
        }
        if let old = refs.removeValue(forKey: id) { UnregisterEventHotKey(old) }
        actions[id] = action
        guard key >= 0 else { return }
        var ref: EventHotKeyRef?
        if RegisterEventHotKey(UInt32(key), UInt32(mods), EventHotKeyID(signature: 0x554E_5448, id: id), GetApplicationEventTarget(), 0, &ref) == noErr,
           let ref { refs[id] = ref }
    }

    static func carbon(_ f: NSEvent.ModifierFlags) -> Int {
        (f.contains(.command) ? cmdKey : 0) | (f.contains(.shift) ? shiftKey : 0) | (f.contains(.option) ? optionKey : 0) | (f.contains(.control) ? controlKey : 0)
    }
    static func symbols(_ f: NSEvent.ModifierFlags) -> String {
        (f.contains(.control) ? "⌃" : "") + (f.contains(.option) ? "⌥" : "") + (f.contains(.shift) ? "⇧" : "") + (f.contains(.command) ? "⌘" : "")
    }
}

struct ChromeProfile: Hashable { var dir: String; var name: String }
enum Chrome {
    static let id = "com.google.Chrome"
    // Accounts come from Chrome's own "Local State" file: profile folder → name and email.
    static func profiles() -> [ChromeProfile] {
        let u = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Google/Chrome/Local State")
        guard let d = try? Data(contentsOf: u), let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let cache = (j["profile"] as? [String: Any])?["info_cache"] as? [String: [String: Any]] else { return [] }
        return cache.map { dir, info in
            ChromeProfile(dir: dir, name: [info["name"] as? String, info["user_name"] as? String].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
        }.sorted { $0.dir < $1.dir }
    }
}

// Click, then press the shortcut you want. Esc cancels.
struct KeyRecorder: View {
    let prefix: String
    @AppStorage var name: String
    @State var recording = false
    @State var monitor: Any?
    init(_ prefix: String) {
        self.prefix = prefix
        _name = AppStorage(wrappedValue: "", prefix + "Name")
    }
    var body: some View {
        Button(recording ? "Press a shortcut…" : (name.isEmpty ? "Record Shortcut" : name)) { recording ? stop() : start() }
            .monospaced()
    }
    func start() {
        recording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            let mods = e.modifierFlags.intersection([.command, .option, .control, .shift])
            let ch = e.charactersIgnoringModifiers?.unicodeScalars.first?.value ?? 0
            let fKey = (0xF704...0xF70F).contains(ch)
            if e.keyCode == 53 && mods.isEmpty { stop(); return nil }
            guard !mods.isEmpty || fKey else { NSSound.beep(); return nil }   // needs a modifier, except F-keys
            let label = fKey ? "F\(ch - 0xF704 + 1)" : e.keyCode == 49 ? "Space" : (e.charactersIgnoringModifiers ?? "?").uppercased()
            UserDefaults.standard.set(Int(e.keyCode), forKey: prefix + "Key")
            UserDefaults.standard.set(HotKeys.carbon(mods), forKey: prefix + "Mods")
            name = HotKeys.symbols(mods) + label
            stop()
            return nil
        }
    }
    func stop() {
        recording = false
        if let m = monitor { NSEvent.removeMonitor(m) }
        monitor = nil
    }
}

// MARK: - Lock screen player

// Puts a window on the lock screen using private SkyLight calls (the same trick lock-screen widget apps use).
// shortcut: private API, may stop working in a macOS update; it simply does nothing if the calls are missing.
// Takes the first click straight away (no "click to focus" first), which the lock screen needs.
final class FirstMouseHostingView<V: View>: NSHostingView<V> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
final class LockWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

// Lock screen player, using the method from SkyLightWindow (github.com/Lakr233/SkyLightWindow, MIT):
// one private "space" at the level macOS uses for notifications on the lock screen. The window joins it once
// and is then only faded in and out, which is what keeps it reliable.
// shortcut: private API, may stop working in a macOS update.
final class LockScreen {
    typealias MainConn = @convention(c) () -> Int32
    typealias SpaceCreate = @convention(c) (Int32, Int32, Int32) -> Int32
    typealias SetLevel = @convention(c) (Int32, Int32, Int32) -> Int32
    typealias ShowSpaces = @convention(c) (Int32, CFArray) -> Int32
    typealias AddWindows = @convention(c) (Int32, Int32, CFArray, Int32) -> Int32

    unowned let app: App
    let window: LockWindow
    var cid: Int32 = 0, space: Int32 = 0, beat = 0
    var addWindows: AddWindows?
    var host: FirstMouseHostingView<LockPlayer>
    var ticker: Timer?, shown = false, big = false

    init(app: App) {
        self.app = app
        window = LockWindow(contentRect: .zero, styleMask: [.borderless, .fullSizeContentView], backing: .buffered, defer: false)
        window.isOpaque = false; window.backgroundColor = .clear; window.hasShadow = false; window.isMovable = false
        window.canBecomeVisibleWithoutLogin = true
        window.level = NSWindow.Level(rawValue: Int(Int32.max - 2))
        window.collectionBehavior = [.fullScreenAuxiliary, .stationary, .canJoinAllSpaces, .ignoresCycle]
        host = FirstMouseHostingView(rootView: LockPlayer(m: app.m, centerY: 400, now: Date()))
        window.contentView = host

        let h = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/Versions/A/SkyLight", RTLD_NOW)
        func sym<T>(_ n: String, _ t: T.Type) -> T? { dlsym(h, n).map { unsafeBitCast($0, to: t) } }
        if let mc = sym("SLSMainConnectionID", MainConn.self), let sc = sym("SLSSpaceCreate", SpaceCreate.self),
           let sl = sym("SLSSpaceSetAbsoluteLevel", SetLevel.self), let ss = sym("SLSShowSpaces", ShowSpaces.self),
           let aw = sym("SLSSpaceAddWindowsAndRemoveFromSpaces", AddWindows.self) {
            cid = mc()
            space = sc(cid, 1, 0)
            _ = sl(cid, space, 400)   // kSLSSpaceAbsoluteLevelNotificationCenterAtScreenLock
            _ = ss(cid, [space] as CFArray)
            addWindows = aw
        }
        // Start invisible and click-through, but already living in the lock-screen space.
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.setFrame(frame(), display: false)
        window.orderFrontRegardless()
        join()

        let dnc = DistributedNotificationCenter.default()
        dnc.addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { self?.sync() }
        }
        dnc.addObserver(forName: .init("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in self?.hide() }
        // Those events are sometimes missed (sleep, lid, fast Touch ID), so also check every second.
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.sync() }
        RunLoop.main.add(t, forMode: .common)
    }

    func join() { _ = addWindows?(cid, space, [window.windowNumber] as CFArray, 7) }

    // Small player: top of the screen down to just below the centred card, so the password field stays clickable.
    // Big player: the whole screen.
    func frame() -> NSRect {
        let f = app.screen.frame
        if big { return f }
        let h = f.height * 0.5 + 210
        return NSRect(x: f.minX, y: f.maxY - h, width: f.width, height: h)
    }

    static var locked: Bool {
        (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false
    }

    func sync() {
        let d = UserDefaults.standard
        let want = Self.locked && ((d.bool(forKey: "lockPlayer") && app.m.hasTrack) || d.bool(forKey: "lockClock"))
        if want && !shown { show() } else if !want && shown { hide() }
        beat += 1
        if shown && beat % 3 == 0 { window.orderFrontRegardless(); join() }   // sleep or display changes can drop it
    }

    func show() {
        shown = true
        big = app.m.lockBig
        window.setFrame(frame(), display: true)
        render()
        window.alphaValue = 1
        window.ignoresMouseEvents = false
        window.orderFrontRegardless()
        join()
        // Redraw by hand 5 times a second: on the lock screen SwiftUI thinks the window is hidden and stops refreshing it.
        ticker?.invalidate()
        let t = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in self?.render() }
        RunLoop.main.add(t, forMode: .common)
        ticker = t
    }

    func render() {
        guard shown else { return }
        if big != app.m.lockBig { big = app.m.lockBig; window.setFrame(frame(), display: true) }
        host.rootView = LockPlayer(m: app.m, centerY: app.screen.frame.height * 0.5, now: Date())
        window.display()
    }

    func hide() {
        ticker?.invalidate(); ticker = nil
        shown = false
        app.m.lockBig = false
        big = false
        window.alphaValue = 0
        window.ignoresMouseEvents = true
    }
}

struct LockPlayer: View {
    @ObservedObject var m: Model
    var centerY: CGFloat
    @AppStorage("lockLyrics") var lockLyrics = true
    @AppStorage("lockClock") var lockClock = false
    @AppStorage("lockPlayer") var lockPlayer = true
    var now: Date   // passed in by LockScreen's own timer, which keeps ticking while locked

    @ViewBuilder var body: some View {
        if m.lockBig && m.hasTrack { bigView } else { normal }
    }

    // Click the cover: the whole lock screen becomes the song. Blurred cover behind, big cover on the left, lyrics on the right.
    var bigView: some View {
        let e = m.elapsed(at: now), i = m.lyricIndex(at: now)
        return ZStack {
            Group {
                if let a = m.art { Image(nsImage: a).resizable().scaledToFill() } else { Color.black }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .blur(radius: 70)
            .overlay(Color.black.opacity(0.35))
            .clipped()
            .contentShape(Rectangle())
            .onTapGesture { m.lockBig = false }

            HStack(alignment: .center, spacing: 70) {
                VStack(alignment: .leading, spacing: 18) {
                    Group {
                        if let a = m.art { Image(nsImage: a).resizable().scaledToFill() } else { Color.white.opacity(0.1) }
                    }
                    .frame(width: 340, height: 340)
                    .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                    .shadow(color: .black.opacity(0.45), radius: 30, y: 16)
                    .onTapGesture { m.lockBig = false }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(m.title).font(.system(size: 26, weight: .bold)).lineLimit(2)
                        Text(m.artist).font(.system(size: 19, weight: .medium)).opacity(0.65).lineLimit(1)
                    }
                    VStack(spacing: 6) {
                        GeometryReader { g in
                            ZStack(alignment: .leading) {
                                Capsule().fill(.white.opacity(0.25))
                                Capsule().fill(.white).frame(width: g.size.width * (m.duration > 0 ? min(1, e / m.duration) : 0))
                            }
                        }.frame(height: 5)
                        HStack {
                            Text(fmt(e))
                            Spacer()
                            Text("-" + fmt(max(0, m.duration - e)))
                        }.font(.system(size: 12).monospacedDigit()).opacity(0.6)
                    }
                    HStack(spacing: 56) {
                        lockBtn("backward.fill", "previous track", 26)
                        lockBtn(m.playing ? "pause.fill" : "play.fill", "playpause", 38)
                        lockBtn("forward.fill", "next track", 26)
                    }.frame(maxWidth: .infinity)
                }
                .frame(width: 340)

                VStack(alignment: .leading, spacing: 18) {
                    if m.lyrics.isEmpty {
                        Text("No lyrics for this song").font(.system(size: 26, weight: .bold)).opacity(0.4)
                    } else {
                        let cur = i ?? -1
                        let lo = max(0, cur - 2), hi = min(m.lyrics.count - 1, max(cur, 0) + 6)
                        ForEach(lo...hi, id: \.self) { j in
                            Text(m.lyrics[j].line.isEmpty ? "♪" : m.lyrics[j].line)
                                .font(.system(size: j == cur ? 34 : 28, weight: .bold))
                                .opacity(j == cur ? 1 : j < cur ? 0.25 : 0.45)
                                .lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .frame(width: 540, alignment: .leading)
                .animation(.easeOut(duration: 0.35), value: i)
            }
        }
        .foregroundStyle(.white)
    }

    var normal: some View {
        ZStack(alignment: .top) {
            if lockClock { clock.padding(.top, centerY * 0.2) }
            if lockPlayer && m.hasTrack { card.frame(width: 420).padding(.top, centerY - 105) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .foregroundStyle(.white)
    }

    var clock: some View {
        Group {
            let t = (date: now, 0)
            VStack(spacing: 2) {
                Text(t.date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()))
                    .font(.system(size: 28, weight: .semibold, design: .serif))
                Text(t.date.formatted(.dateTime.hour(.defaultDigits(amPM: .omitted)).minute()))
                    .font(.system(size: 150, weight: .bold, design: .serif))
                    .foregroundStyle(LinearGradient(colors: [.white.opacity(0.95), .white.opacity(0.5), .white.opacity(0.85)], startPoint: .top, endPoint: .bottom))
                    .shadow(color: .white.opacity(0.4), radius: 0.5, y: -1)
                    .shadow(color: .black.opacity(0.3), radius: 14, y: 8)
                HStack(spacing: 22) {
                    if let w = m.wx { Label("\(w.temp)°", systemImage: w.icon) }
                    if m.battery >= 0 { Label("\(m.battery)%", systemImage: m.charging ? "bolt.fill" : "battery.75percent") }
                    if let a = m.devices.first(where: { $0.name.localizedCaseInsensitiveContains("airpods") }),
                       let pct = a.battery.split(separator: " ").first(where: { $0.hasSuffix("%") }) {
                        Label(String(pct), systemImage: "airpods")
                    }
                }.font(.system(size: 17, weight: .semibold)).opacity(0.9)
            }
        }
    }

    var card: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                Group {
                    if let a = m.art { Image(nsImage: a).resizable().scaledToFill() } else { Color.white.opacity(0.1) }
                }.frame(width: 54, height: 54).clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .contentShape(Rectangle()).onTapGesture { m.lockBig = true }
                VStack(alignment: .leading, spacing: 1) {
                    Text(m.title).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                    Text(m.artist).font(.system(size: 13)).opacity(0.65).lineLimit(1)
                }
                Spacer()
                Bars(animate: m.playing, color: .white.opacity(0.75))
            }
            Group {
                let e = m.elapsed(at: now)
                VStack(spacing: 10) {
                    HStack(spacing: 8) {
                        Text(fmt(e)).font(.caption2.monospacedDigit()).opacity(0.6)
                        GeometryReader { g in
                            ZStack(alignment: .leading) {
                                Capsule().fill(.white.opacity(0.25))
                                Capsule().fill(.white).frame(width: g.size.width * (m.duration > 0 ? min(1, e / m.duration) : 0))
                            }
                        }.frame(height: 4)
                        Text("-" + fmt(max(0, m.duration - e))).font(.caption2.monospacedDigit()).opacity(0.6)
                    }
                    if lockLyrics, let i = m.lyricIndex(at: now) {
                        VStack(spacing: 3) {
                            Text(m.lyrics[i].line.isEmpty ? "♪" : m.lyrics[i].line).font(.system(size: 18, weight: .bold))
                            if i + 1 < m.lyrics.count { Text(m.lyrics[i + 1].line).font(.system(size: 14, weight: .semibold)).opacity(0.4) }
                        }
                        .multilineTextAlignment(.center).lineLimit(2).frame(maxWidth: .infinity)
                        .id(i).transition(.push(from: .bottom)).animation(.easeOut(duration: 0.3), value: i)
                    }
                }
            }
            HStack(spacing: 44) {
                lockBtn("backward.fill", "previous track", 18)
                lockBtn(m.playing ? "pause.fill" : "play.fill", "playpause", 26)
                lockBtn("forward.fill", "next track", 18)
            }
        }
        .padding(18)
        .modifier(Glassy(shape: AnyShape(RoundedRectangle(cornerRadius: 26, style: .continuous)), clear: true))
        .shadow(color: .black.opacity(0.25), radius: 24, y: 12)
    }

    func fmt(_ s: Double) -> String { String(format: "%d:%02d", Int(s) / 60, Int(s) % 60) }
    func lockBtn(_ icon: String, _ cmd: String, _ size: CGFloat) -> some View {
        Button { m.control(cmd) } label: { Image(systemName: icon).font(.system(size: size)).frame(width: 40, height: 34).contentShape(Rectangle()) }.buttonStyle(.plain)
    }
}

// MARK: - Larp (unlocked from About)

struct SiriOrb: View {
    var active: Bool
    var body: some View {
        TimelineView(.animation(paused: !active)) { t in
            let a = t.date.timeIntervalSinceReferenceDate
            Circle()
                .fill(AngularGradient(colors: [.pink, .purple, .blue, .cyan, .pink], center: .center, angle: .degrees(a * 120)))
                .frame(width: 24, height: 24).blur(radius: 1.2)
                .overlay(Circle().fill(.white.opacity(0.35)).frame(width: 9, height: 9).blur(radius: 3))
                .scaleEffect(active ? 1 + 0.08 * sin(a * 4) : 1)
        }
    }
}

// MARK: - Paper trading (Larp, unlocked from About): made-up Solana meme coins priced in SOL.

struct Candle { var o: Double, h: Double, l: Double, c: Double, v: Double }

final class Market: ObservableObject {
    struct Fill: Identifiable { let id = UUID(); let wallet: String; let buy: Bool; let sol: Double; let date: Date }
    struct Coin: Identifiable {
        let id: String, name: String, born: Date
        var vol: Double
        var price: Double            // SOL per token
        var candles: [Candle]        // one per second
        var holders: Int
        var boostUntil = Date.distantPast
        var rugged = false
        var fills: [Fill] = []
        var open: Double { candles.first?.o ?? price }
        var change: Double { (price - open) / open * 100 }
        var mcap: Double { price * 1e9 }   // SOL, 1B supply like most pump-style coins
    }
    struct Position { var qty: Double; var cost: Double }   // cost in SOL
    struct Trade: Identifiable { let id = UUID(); let sym: String; let buy: Bool; let qty: Double; let sol: Double; let date = Date() }

    @Published var coins: [Coin] = []
    @Published var sol: Double
    @Published var solUSD = 148.0
    @Published var positions: [String: Position] = [:]
    @Published var trades: [Trade] = []
    @Published var selected = ""
    @Published var realized = 0.0
    let start: Double
    var timer: Timer?
    var tick = 0
    static let fee = 0.01, slip = 0.005

    init(sol: Double) {
        start = sol
        self.sol = sol
        for _ in 0..<24 { add(Self.newCoin(age: Double.random(in: 120...86_400))) }
        selected = coins.first?.id ?? ""
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in self?.step() }
    }

    static let words = ["Frog", "Pepe", "Doge", "Moon", "Rocket", "Chad", "Giga", "Based", "Wojak", "Bonk", "Cat", "Hamster", "Goblin", "Turbo",
                        "Sigma", "Notch", "Sully", "Degen", "Ape", "Shiba", "Goose", "Banana", "Pixel", "Laser", "Baby", "Mega", "Dino", "Penguin",
                        "Toad", "Wizard", "Gremlin", "Hippo", "Otter", "Cope", "Bull", "Lambo", "Fart", "Soy", "Meme", "Pump"]
    static func gauss() -> Double {
        let u = Double.random(in: 1e-9...1), v = Double.random(in: 0...1)
        return sqrt(-2 * log(u)) * cos(2 * .pi * v)
    }
    static func wallet() -> String {
        let a = Array("123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz")
        return String((0..<4).map { _ in a.randomElement()! }) + "…" + String((0..<4).map { _ in a.randomElement()! })
    }
    static func newCoin(age: Double = 0) -> Coin {
        let a = words.randomElement()!
        var b = words.randomElement()!
        while b == a { b = words.randomElement()! }
        let name = Bool.random() ? "\(a) \(b)" : a + b
        let tick = String((a.prefix(Int.random(in: 2...4)) + b.prefix(Int.random(in: 1...3))).uppercased().prefix(6))
        let mcapUSD = exp(Double.random(in: log(4_000)...log(40_000_000)))
        var p = mcapUSD / 148 / 1e9
        let vol = Double.random(in: 0.004...0.025)
        var cs: [Candle] = []
        for _ in 0..<900 {
            let o = p
            p *= exp(gauss() * vol * 2)
            cs.append(Candle(o: o, h: max(o, p) * (1 + abs(gauss()) * vol), l: min(o, p) * (1 - abs(gauss()) * vol), c: p,
                             v: Double.random(in: 0...4) * max(1, mcapUSD / 2e6)))
        }
        return Coin(id: tick, name: name, born: Date().addingTimeInterval(-age), vol: vol, price: p, candles: cs,
                    holders: Int(mcapUSD / 300) + Int.random(in: 20...400))
    }
    func add(_ c: Coin) {
        var c = c
        if coins.contains(where: { $0.id == c.id }) { c = Coin(id: c.id + String(Int.random(in: 2...9)), name: c.name, born: c.born, vol: c.vol, price: c.price, candles: c.candles, holders: c.holders) }
        coins.insert(c, at: 0)
    }

    func step() {
        tick += 1
        let closeCandle = tick % 4 == 0
        solUSD *= exp(Self.gauss() * 0.0004)
        let easy = UserDefaults.standard.bool(forKey: "easyMode")
        for i in coins.indices {
            var c = coins[i]
            if c.rugged { continue }
            var shock = Self.gauss() * c.vol * 0.5
            // Easy mode: for a few minutes after you buy, 3 in 4 moves go up.
            if easy && c.boostUntil > Date() { shock = abs(shock) * (Double.random(in: 0...1) < 0.75 ? 1.1 : -1) }
            if Double.random(in: 0...1) < 0.0008 { shock += Double.random(in: 0.15...0.8) }   // sudden pump
            let held = positions[c.id] != nil
            if Double.random(in: 0...1) < 0.0004, !(easy && held) {                          // dump, sometimes a rug
                shock -= Double.random(in: 0.4...2.0)
                if Double.random(in: 0...1) < 0.3 { c.rugged = true }
            }
            c.price *= exp(shock)
            let n = c.candles.count - 1
            if closeCandle {
                let prev = c.candles[n].c
                c.candles.append(Candle(o: prev, h: max(prev, c.price), l: min(prev, c.price), c: c.price, v: 0))
                if c.candles.count > 3600 { c.candles.removeFirst(c.candles.count - 3600) }
            } else {
                c.candles[n].h = max(c.candles[n].h, c.price)
                c.candles[n].l = min(c.candles[n].l, c.price)
                c.candles[n].c = c.price
            }
            if Double.random(in: 0...1) < 0.3 {   // other traders
                let buy = Double.random(in: 0...1) < (shock > 0 ? 0.7 : 0.3)
                let size = exp(Double.random(in: log(0.05)...log(8)))
                c.fills.insert(Fill(wallet: Self.wallet(), buy: buy, sol: size, date: Date()), at: 0)
                if c.fills.count > 40 { c.fills.removeLast() }
                c.candles[c.candles.count - 1].v += size
                c.holders = max(1, c.holders + (buy ? Int.random(in: 0...2) : -Int.random(in: 0...1)))
            }
            coins[i] = c
        }
        if tick % 120 == 0 {   // a new coin launches every 30 s
            add(Self.newCoin())
            if coins.count > 40, let old = coins.lastIndex(where: { positions[$0.id] == nil && $0.id != selected }) { coins.remove(at: old) }
        }
    }

    func coin(_ s: String) -> Coin? { coins.first { $0.id == s } }
    func buy(_ s: String, _ amt: Double) {
        guard let i = coins.firstIndex(where: { $0.id == s }), amt > 0, amt <= sol + 1e-9, !coins[i].rugged else { return }
        let qty = amt * (1 - Self.fee) / (coins[i].price * (1 + Self.slip))
        sol -= amt
        positions[s, default: Position(qty: 0, cost: 0)].qty += qty
        positions[s]?.cost += amt
        coins[i].boostUntil = Date().addingTimeInterval(180)
        coins[i].fills.insert(Fill(wallet: "You", buy: true, sol: amt, date: Date()), at: 0)
        trades.insert(Trade(sym: s, buy: true, qty: qty, sol: amt), at: 0)
    }
    func sell(_ s: String, _ frac: Double) {
        guard let i = coins.firstIndex(where: { $0.id == s }), var p = positions[s], p.qty > 0 else { return }
        let qty = p.qty * frac
        let out = qty * coins[i].price * (1 - Self.slip) * (1 - Self.fee)
        let costPart = p.cost * frac
        realized += out - costPart
        sol += out
        p.qty -= qty; p.cost -= costPart
        positions[s] = frac >= 0.999 ? nil : p
        coins[i].fills.insert(Fill(wallet: "You", buy: false, sol: out, date: Date()), at: 0)
        trades.insert(Trade(sym: s, buy: false, qty: qty, sol: out), at: 0)
    }
    func value(_ s: String) -> Double { (positions[s]?.qty ?? 0) * (coin(s)?.price ?? 0) }
    var holdings: Double { positions.keys.reduce(0) { $0 + value($1) } }
    var equity: Double { sol + holdings }
    var unrealized: Double { positions.reduce(0) { $0 + value($1.key) - $1.value.cost } }
    func reset() { sol = start; positions = [:]; trades = []; realized = 0 }
}

// Indicators
enum TA {
    static func sma(_ v: [Double], _ n: Int) -> [Double?] {
        var out: [Double?] = [], sum = 0.0
        for i in v.indices {
            sum += v[i]
            if i >= n { sum -= v[i - n] }
            out.append(i + 1 >= n ? sum / Double(n) : nil)
        }
        return out
    }
    static func ema(_ v: [Double], _ n: Int) -> [Double] {
        let k = 2 / Double(n + 1)
        var out: [Double] = []
        for x in v { out.append(out.last.map { $0 + k * (x - $0) } ?? x) }
        return out
    }
    static func bands(_ v: [Double], _ n: Int = 20, _ k: Double = 2) -> [(mid: Double, up: Double, lo: Double)?] {
        v.indices.map { i in
            guard i + 1 >= n else { return nil }
            let w = v[(i - n + 1)...i], m = w.reduce(0, +) / Double(n)
            let sd = sqrt(w.reduce(0) { $0 + ($1 - m) * ($1 - m) } / Double(n))
            return (m, m + k * sd, m - k * sd)
        }
    }
    static func rsi(_ v: [Double], _ n: Int = 14) -> [Double] {
        guard v.count > 1 else { return v.map { _ in 50 } }
        var g = 0.0, l = 0.0, out: [Double] = [50]
        for i in 1..<v.count {
            let d = v[i] - v[i - 1]
            g = (g * Double(n - 1) + max(d, 0)) / Double(n)
            l = (l * Double(n - 1) + max(-d, 0)) / Double(n)
            out.append(l == 0 ? 100 : 100 - 100 / (1 + g / l))
        }
        return out
    }
    static func macd(_ v: [Double]) -> (line: [Double], signal: [Double]) {
        let line = zip(ema(v, 12), ema(v, 26)).map { $0 - $1 }
        return (line, ema(line, 9))
    }
    static func vwap(_ cs: [Candle]) -> [Double] {
        var pv = 0.0, vv = 0.0
        return cs.map { c in
            let tp = (c.h + c.l + c.c) / 3
            pv += tp * c.v; vv += c.v
            return vv > 0 ? pv / vv : tp
        }
    }
    static func aggregate(_ cs: [Candle], _ n: Int) -> [Candle] {
        guard n > 1 else { return cs }
        var out: [Candle] = [], i = cs.count % n
        while i < cs.count {
            let s = cs[i..<min(i + n, cs.count)]
            out.append(Candle(o: s.first!.o, h: s.map(\.h).max()!, l: s.map(\.l).min()!, c: s.last!.c, v: s.reduce(0) { $0 + $1.v }))
            i += n
        }
        return out
    }
    static func heikinAshi(_ cs: [Candle]) -> [Candle] {
        var out: [Candle] = []
        for c in cs {
            let close = (c.o + c.h + c.l + c.c) / 4
            let open = out.last.map { ($0.o + $0.c) / 2 } ?? (c.o + c.c) / 2
            out.append(Candle(o: open, h: max(c.h, open, close), l: min(c.l, open, close), c: close, v: c.v))
        }
        return out
    }
}

enum Fmt {
    static func sol(_ v: Double) -> String { (v < 0 ? "-" : "") + String(format: abs(v) >= 100 ? "%.1f" : abs(v) >= 1 ? "%.3f" : "%.4f", abs(v)) + " SOL" }
    static func usd(_ v: Double) -> String {
        let a = abs(v)
        let s = a >= 1e9 ? String(format: "$%.2fB", a / 1e9) : a >= 1e6 ? String(format: "$%.2fM", a / 1e6) : a >= 1e4 ? String(format: "$%.1fK", a / 1e3) : a.formatted(.currency(code: "USD"))
        return v < 0 ? "-" + s : s
    }
    static func pct(_ v: Double) -> String { String(format: "%+.2f%%", v) }
    static func price(_ p: Double) -> String {
        if p >= 0.01 { return String(format: "%.4f", p) }
        let s = String(format: "%.12f", p)   // 0.0000231 → 0.0₄231, the way meme-coin terminals show tiny prices
        guard let dot = s.firstIndex(of: ".") else { return s }
        let frac = s[s.index(after: dot)...], zeros = frac.prefix { $0 == "0" }.count
        let subs = ["₀", "₁", "₂", "₃", "₄", "₅", "₆", "₇", "₈", "₉"]
        let digits = String(frac.dropFirst(zeros).prefix(4))
        return "0.0" + String(zeros).compactMap { Int(String($0)) }.map { subs[$0] }.joined() + digits
    }
    static func qty(_ q: Double) -> String { q >= 1e9 ? String(format: "%.2fB", q / 1e9) : q >= 1e6 ? String(format: "%.2fM", q / 1e6) : q >= 1e3 ? String(format: "%.1fK", q / 1e3) : String(format: "%.2f", q) }
    static func age(_ d: Date) -> String {
        let s = Int(Date().timeIntervalSince(d))
        return s < 60 ? "\(s)s" : s < 3600 ? "\(s / 60)m" : s < 86_400 ? "\(s / 3600)h" : "\(s / 86_400)d"
    }
}

struct Spark: View {
    var values: [Double]
    var up: Bool
    var body: some View {
        GeometryReader { g in
            let lo = values.min() ?? 0, hi = values.max() ?? 1, span = max(hi - lo, hi * 1e-9)
            Path { p in
                p.addLines(values.enumerated().map { i, v in
                    CGPoint(x: g.size.width * CGFloat(i) / CGFloat(max(values.count - 1, 1)), y: g.size.height * (1 - CGFloat((v - lo) / span)))
                })
            }.stroke(up ? Color.green : Color.red, lineWidth: 1.2)
        }
    }
}

// The chart: candles, line or Heikin Ashi, with overlays, volume, RSI and MACD panes and a crosshair.
struct ChartView: View {
    let all: [Candle]
    let visible: Int
    let style: Int            // 0 candles, 1 line, 2 Heikin Ashi
    let ind: Set<String>
    let scale: Double         // multiply prices for display (1 = SOL per token, or market cap / USD)
    let label: (Double) -> String
    @State var hover: CGPoint?
    static let up = Color(red: 0.18, green: 0.8, blue: 0.53), down = Color(red: 0.94, green: 0.3, blue: 0.36)

    var body: some View {
        GeometryReader { g in
            Canvas { ctx, size in draw(&ctx, size) }
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let p): hover = p
                    case .ended: hover = nil
                    }
                }
        }
    }

    func draw(_ ctx: inout GraphicsContext, _ size: CGSize) {
        let src = style == 2 ? TA.heikinAshi(all) : all
        let closes = src.map(\.c)
        let n = min(visible, src.count)
        guard n > 1 else { return }
        let start = src.count - n
        let cs = Array(src[start...])
        let panes = (ind.contains("RSI") ? 1 : 0) + (ind.contains("MACD") ? 1 : 0)
        let axisW: CGFloat = 70, paneH = size.height * 0.18
        let mainH = size.height - CGFloat(panes) * paneH - 18
        let w = (size.width - axisW) / CGFloat(n)
        let sma = ind.contains("SMA") ? Array(TA.sma(closes, 20)[start...]) : []
        let ema = ind.contains("EMA") ? Array(TA.ema(closes, 50)[start...]) : []
        let bb = ind.contains("BB") ? Array(TA.bands(closes)[start...]) : []
        let vw = ind.contains("VWAP") ? Array(TA.vwap(src)[start...]) : []
        var lo = cs.map(\.l).min()!, hi = cs.map(\.h).max()!
        for v in sma.compactMap({ $0 }) + ema + vw { lo = min(lo, v); hi = max(hi, v) }
        for b in bb.compactMap({ $0 }) { lo = min(lo, b.lo); hi = max(hi, b.up) }
        let pad = (hi - lo) * 0.06
        lo -= pad; hi += pad
        let span = max(hi - lo, hi * 1e-9)
        func y(_ v: Double) -> CGFloat { mainH * (1 - CGFloat((v - lo) / span)) }
        func x(_ i: Int) -> CGFloat { CGFloat(i) * w + w / 2 }
        func line(_ vals: [Double?], _ color: Color, _ width: CGFloat = 1.3) {
            var p = Path(), started = false
            for (i, v) in vals.enumerated() {
                guard let v else { started = false; continue }
                if started { p.addLine(to: CGPoint(x: x(i), y: y(v))) } else { p.move(to: CGPoint(x: x(i), y: y(v))); started = true }
            }
            ctx.stroke(p, with: .color(color), lineWidth: width)
        }

        // grid and price axis
        for k in 0...4 {
            let v = lo + span * Double(k) / 4, yy = y(v)
            ctx.stroke(Path { $0.move(to: CGPoint(x: 0, y: yy)); $0.addLine(to: CGPoint(x: size.width - axisW, y: yy)) }, with: .color(.white.opacity(0.05)))
            ctx.draw(Text(label(v * scale)).font(.system(size: 10).monospacedDigit()).foregroundColor(.white.opacity(0.45)),
                     at: CGPoint(x: size.width - axisW + 6, y: yy), anchor: .leading)
        }
        // volume
        if ind.contains("VOL") {
            let vmax = max(cs.map(\.v).max() ?? 1, 1e-9)
            for (i, c) in cs.enumerated() {
                let h = mainH * 0.18 * CGFloat(c.v / vmax)
                ctx.fill(Path(CGRect(x: x(i) - w * 0.35, y: mainH - h, width: max(1, w * 0.7), height: h)), with: .color((c.c >= c.o ? Self.up : Self.down).opacity(0.25)))
            }
        }
        if !bb.isEmpty {
            var band = Path()
            let pts = bb.enumerated().compactMap { i, b in b.map { (i, $0) } }
            if let f = pts.first {
                band.move(to: CGPoint(x: x(f.0), y: y(f.1.up)))
                for (i, b) in pts { band.addLine(to: CGPoint(x: x(i), y: y(b.up))) }
                for (i, b) in pts.reversed() { band.addLine(to: CGPoint(x: x(i), y: y(b.lo))) }
                band.closeSubpath()
                ctx.fill(band, with: .color(.blue.opacity(0.08)))
                line(bb.map { $0?.up }, .blue.opacity(0.5), 1)
                line(bb.map { $0?.lo }, .blue.opacity(0.5), 1)
            }
        }
        // price
        if style == 1 {
            let pts = cs.enumerated().map { CGPoint(x: x($0.offset), y: y($0.element.c)) }
            var area = Path()
            area.move(to: CGPoint(x: pts[0].x, y: mainH)); area.addLines(pts); area.addLine(to: CGPoint(x: pts[pts.count - 1].x, y: mainH))
            let col = cs.last!.c >= cs.first!.o ? Self.up : Self.down
            ctx.fill(area, with: .linearGradient(Gradient(colors: [col.opacity(0.28), .clear]), startPoint: .zero, endPoint: CGPoint(x: 0, y: mainH)))
            var l = Path(); l.addLines(pts)
            ctx.stroke(l, with: .color(col), lineWidth: 1.8)
        } else {
            for (i, c) in cs.enumerated() {
                let col = c.c >= c.o ? Self.up : Self.down
                ctx.stroke(Path { $0.move(to: CGPoint(x: x(i), y: y(c.h))); $0.addLine(to: CGPoint(x: x(i), y: y(c.l))) }, with: .color(col), lineWidth: 1)
                let top = y(max(c.o, c.c)), bottom = y(min(c.o, c.c))
                ctx.fill(Path(CGRect(x: x(i) - w * 0.35, y: top, width: max(1, w * 0.7), height: max(1, bottom - top))), with: .color(col))
            }
        }
        if !sma.isEmpty { line(sma, .yellow) }
        if !ema.isEmpty { line(ema, .purple) }
        if !vw.isEmpty { line(vw, .orange) }
        // last price
        let last = cs.last!.c, ly = y(last)
        ctx.stroke(Path { $0.move(to: CGPoint(x: 0, y: ly)); $0.addLine(to: CGPoint(x: size.width - axisW, y: ly)) },
                   with: .color(.white.opacity(0.35)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
        let tag = CGRect(x: size.width - axisW + 2, y: ly - 8, width: axisW - 4, height: 16)
        ctx.fill(Path(roundedRect: tag, cornerRadius: 3), with: .color(last >= cs.first!.o ? Self.up : Self.down))
        ctx.draw(Text(label(last * scale)).font(.system(size: 10, weight: .semibold).monospacedDigit()).foregroundColor(.black), at: CGPoint(x: tag.midX, y: tag.midY))

        // lower panes
        var top = mainH + 18
        if ind.contains("RSI") {
            let r = Array(TA.rsi(closes)[start...])
            func ry(_ v: Double) -> CGFloat { top + paneH * (1 - CGFloat(v / 100)) }
            for lvl in [30.0, 70.0] {
                ctx.stroke(Path { $0.move(to: CGPoint(x: 0, y: ry(lvl))); $0.addLine(to: CGPoint(x: size.width - axisW, y: ry(lvl))) },
                           with: .color(.white.opacity(0.12)), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
            }
            var p = Path(); p.addLines(r.enumerated().map { CGPoint(x: x($0.offset), y: ry($0.element)) })
            ctx.stroke(p, with: .color(.purple), lineWidth: 1.2)
            ctx.draw(Text("RSI 14  \(Int(r.last ?? 50))").font(.system(size: 9)).foregroundColor(.white.opacity(0.5)), at: CGPoint(x: 4, y: top + 2), anchor: .topLeading)
            top += paneH
        }
        if ind.contains("MACD") {
            let md = TA.macd(closes), ml = Array(md.line[start...]), sg = Array(md.signal[start...])
            let mx = max((ml + sg).map { abs($0) }.max() ?? 1, 1e-12)
            func my(_ v: Double) -> CGFloat { top + paneH / 2 - paneH / 2 * CGFloat(v / mx) * 0.9 }
            for i in ml.indices {
                let h = ml[i] - sg[i]
                ctx.fill(Path(CGRect(x: x(i) - w * 0.3, y: min(my(h), my(0)), width: max(1, w * 0.6), height: abs(my(h) - my(0)))),
                         with: .color((h >= 0 ? Self.up : Self.down).opacity(0.5)))
            }
            var a = Path(); a.addLines(ml.indices.map { CGPoint(x: x($0), y: my(ml[$0])) })
            var b = Path(); b.addLines(sg.indices.map { CGPoint(x: x($0), y: my(sg[$0])) })
            ctx.stroke(a, with: .color(.cyan), lineWidth: 1.1)
            ctx.stroke(b, with: .color(.orange), lineWidth: 1.1)
            ctx.draw(Text("MACD 12 26 9").font(.system(size: 9)).foregroundColor(.white.opacity(0.5)), at: CGPoint(x: 4, y: top + 2), anchor: .topLeading)
        }
        // crosshair
        if let h = hover, h.x < size.width - axisW {
            let i = min(n - 1, max(0, Int(h.x / w)))
            ctx.stroke(Path { $0.move(to: CGPoint(x: x(i), y: 0)); $0.addLine(to: CGPoint(x: x(i), y: size.height)) }, with: .color(.white.opacity(0.25)))
            if h.y < mainH {
                ctx.stroke(Path { $0.move(to: CGPoint(x: 0, y: h.y)); $0.addLine(to: CGPoint(x: size.width - axisW, y: h.y)) }, with: .color(.white.opacity(0.25)))
                let v = lo + span * Double(1 - h.y / mainH)
                ctx.draw(Text(label(v * scale)).font(.system(size: 10).monospacedDigit()).foregroundColor(.white), at: CGPoint(x: size.width - axisW + 6, y: h.y), anchor: .leading)
            }
            let c = cs[i]
            ctx.draw(Text("O \(label(c.o * scale))  H \(label(c.h * scale))  L \(label(c.l * scale))  C \(label(c.c * scale))  V \(String(format: "%.1f", c.v)) SOL")
                        .font(.system(size: 10).monospacedDigit()).foregroundColor(.white.opacity(0.7)), at: CGPoint(x: 4, y: 4), anchor: .topLeading)
        }
    }
}

struct TradingView: View {
    @StateObject var market: Market
    @AppStorage("easyMode") var easy = true
    @State var list = 0
    @State var style = 0
    @State var tf = 1
    @State var visible = 90.0
    @State var pinchBase: Double?
    @State var ind: Set<String> = ["SMA", "VOL", "RSI"]
    @State var amount = 0.5
    @State var unit = 0          // 0 price, 1 market cap
    init(market: Market) { _market = StateObject(wrappedValue: market) }

    static let bg = Color(red: 0.05, green: 0.055, blue: 0.07), panel = Color(red: 0.08, green: 0.085, blue: 0.105)

    var body: some View {
        HStack(spacing: 0) {
            coinList.frame(width: 250).background(Self.panel)
            if let c = market.coin(market.selected) {
                center(c)
                side(c).frame(width: 280).background(Self.panel)
            }
        }
        .foregroundStyle(.white)
        .background(Self.bg)
        .frame(minWidth: 1180, minHeight: 760)
    }

    var coinList: some View {
        VStack(spacing: 0) {
            Picker("", selection: $list) { Text("Trending").tag(0); Text("New").tag(1); Text("Positions").tag(2) }
                .pickerStyle(.segmented).labelsHidden().padding(.horizontal, 10).padding(.top, 38).padding(.bottom, 8)
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(listed) { c in
                        Button { market.selected = c.id } label: {
                            HStack(spacing: 8) {
                                Circle().fill(Color(hue: Double(abs(c.id.hashValue) % 360) / 360, saturation: 0.6, brightness: 0.8))
                                    .frame(width: 26, height: 26).overlay(Text(String(c.id.prefix(1))).font(.system(size: 11, weight: .bold)))
                                VStack(alignment: .leading, spacing: 1) {
                                    HStack(spacing: 4) {
                                        Text(c.id).font(.system(size: 12, weight: .semibold))
                                        Text(Fmt.age(c.born)).font(.system(size: 9)).opacity(0.4)
                                    }
                                    Text("MC " + Fmt.usd(c.mcap * market.solUSD)).font(.system(size: 10).monospacedDigit()).opacity(0.55)
                                }
                                Spacer()
                                Spark(values: c.candles.suffix(60).map(\.c), up: c.change >= 0).frame(width: 40, height: 16)
                                Text(c.rugged ? "RUG" : Fmt.pct(c.change)).font(.system(size: 10, weight: .semibold).monospacedDigit())
                                    .foregroundStyle(c.rugged ? Color.gray : c.change >= 0 ? ChartView.up : ChartView.down).frame(width: 58, alignment: .trailing)
                            }
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .background(market.selected == c.id ? Color.white.opacity(0.07) : Color.clear)
                            .contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }
            }
        }
    }
    var listed: [Market.Coin] {
        switch list {
        case 1: return market.coins.sorted { $0.born > $1.born }
        case 2: return market.coins.filter { market.positions[$0.id] != nil }
        default: return market.coins.filter { !$0.rugged }.sorted { $0.candles.suffix(300).reduce(0) { $0 + $1.v } > $1.candles.suffix(300).reduce(0) { $0 + $1.v } }
        }
    }

    func center(_ c: Market.Coin) -> some View {
        let scale = unit == 1 ? 1e9 * market.solUSD : 1.0
        let candles = TA.aggregate(c.candles, [1, 5, 15, 60, 300][tf])
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(c.id).font(.title2.bold())
                Text(c.name).opacity(0.5)
                if c.rugged { Text("RUGGED").font(.caption.bold()).foregroundStyle(.red) }
                Spacer()
                stat("Price", Fmt.price(c.price) + " SOL")
                stat("Market cap", Fmt.usd(c.mcap * market.solUSD))
                stat("Liquidity", Fmt.usd(c.mcap * market.solUSD * 0.08))
                stat("Holders", "\(c.holders)")
                stat("Age", Fmt.age(c.born))
            }
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(Fmt.usd(c.mcap * market.solUSD)).font(.system(size: 30, weight: .semibold, design: .rounded).monospacedDigit())
                Text(Fmt.pct(c.change)).font(.headline.monospacedDigit()).foregroundStyle(c.change >= 0 ? ChartView.up : ChartView.down)
            }
            HStack(spacing: 10) {
                Picker("", selection: $style) { Text("Candles").tag(0); Text("Line").tag(1); Text("Heikin Ashi").tag(2) }.pickerStyle(.segmented).frame(width: 240)
                Picker("", selection: $tf) { ForEach(Array(["1s", "5s", "15s", "1m", "5m"].enumerated()), id: \.offset) { item in Text(item.element).tag(item.offset) } }.pickerStyle(.segmented).frame(width: 200)
                Picker("", selection: $unit) { Text("Price").tag(0); Text("MC").tag(1) }.pickerStyle(.segmented).frame(width: 100)
                Menu("Indicators") {
                    ForEach(["SMA", "EMA", "BB", "VWAP", "VOL", "RSI", "MACD"], id: \.self) { k in
                        Toggle(["SMA": "Moving average (20)", "EMA": "EMA (50)", "BB": "Bollinger bands", "VWAP": "VWAP", "VOL": "Volume",
                                "RSI": "RSI (14)", "MACD": "MACD"][k] ?? k,
                               isOn: Binding(get: { ind.contains(k) }, set: { on in if on { ind.insert(k) } else { ind.remove(k) } }))
                    }
                }.frame(width: 110)
                Spacer()
                Button { visible = min(900, visible * 1.4) } label: { Image(systemName: "minus.magnifyingglass") }.help("Zoom out")
                Button { visible = max(15, visible / 1.4) } label: { Image(systemName: "plus.magnifyingglass") }.help("Zoom in")
            }.labelsHidden()
            ChartView(all: candles, visible: Int(visible), style: style, ind: ind, scale: scale,
                      label: { v in unit == 1 ? Fmt.usd(v) : Fmt.price(v) })
                .gesture(MagnifyGesture()
                    .onChanged { g in
                        if pinchBase == nil { pinchBase = visible }
                        visible = min(900, max(15, (pinchBase ?? visible) / g.magnification))
                    }
                    .onEnded { _ in pinchBase = nil })
            tradesFeed(c).frame(height: 150)
        }
        .padding(.horizontal, 18).padding(.top, 34).padding(.bottom, 12)
    }

    func tradesFeed(_ c: Market.Coin) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Trades").font(.caption.weight(.semibold)).opacity(0.6)
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(c.fills.prefix(25)) { f in
                        HStack {
                            Text(f.date.formatted(date: .omitted, time: .standard)).opacity(0.4).frame(width: 80, alignment: .leading)
                            Text(f.buy ? "Buy" : "Sell").foregroundStyle(f.buy ? ChartView.up : ChartView.down).frame(width: 40, alignment: .leading)
                            Text(Fmt.sol(f.sol)).frame(width: 90, alignment: .trailing)
                            Text(Fmt.usd(f.sol * market.solUSD)).opacity(0.6).frame(width: 80, alignment: .trailing)
                            Spacer()
                            Text(f.wallet).foregroundStyle(f.wallet == "You" ? Color.yellow : Color.white.opacity(0.5))
                        }.font(.system(size: 11).monospacedDigit())
                    }
                }
            }
        }
    }

    func side(_ c: Market.Coin) -> some View {
        let pos = market.positions[c.id]
        let worth = market.value(c.id)
        let pnl = worth - (pos?.cost ?? 0)
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Wallet").font(.headline)
                Spacer()
                Text("PAPER").font(.system(size: 8, weight: .bold)).opacity(0.35)
            }.padding(.top, 34)
            Text(Fmt.sol(market.sol)).font(.title2.monospacedDigit())
            Text(Fmt.usd(market.sol * market.solUSD) + "  ·  SOL " + Fmt.usd(market.solUSD)).font(.caption.monospacedDigit()).opacity(0.5)
            Divider().opacity(0.3)
            HStack {
                TextField("SOL", value: $amount, format: .number.precision(.fractionLength(0...3))).textFieldStyle(.roundedBorder)
                Text("SOL").opacity(0.5)
            }
            HStack(spacing: 4) {
                ForEach([0.1, 0.5, 1, 2, 5], id: \.self) { v in
                    Button(v < 1 ? String(format: "%.1f", v) : "\(Int(v))") { amount = v }.controlSize(.small)
                }
            }
            Button { market.buy(c.id, min(amount, market.sol)) } label: {
                Text("Buy \(c.id)").bold().frame(maxWidth: .infinity).padding(.vertical, 6)
            }.buttonStyle(.borderedProminent).tint(ChartView.up).disabled(c.rugged)
            HStack(spacing: 6) {
                ForEach([25, 50, 100], id: \.self) { pct in
                    Button { market.sell(c.id, Double(pct) / 100) } label: { Text("Sell \(pct)%").frame(maxWidth: .infinity) }.buttonStyle(.bordered).tint(ChartView.down)
                }
            }.disabled(pos == nil)
            Text("1% fee  ·  0.5% slippage").font(.caption2).opacity(0.4)
            Divider().opacity(0.3)
            if let pos {
                row("Holding", Fmt.qty(pos.qty) + " " + c.id)
                row("Worth", Fmt.sol(worth) + "  " + Fmt.usd(worth * market.solUSD))
                row("Bought for", Fmt.sol(pos.cost))
                HStack {
                    Text("Profit").opacity(0.6)
                    Spacer()
                    Text((pnl >= 0 ? "+" : "") + Fmt.sol(pnl) + "  " + Fmt.pct(pos.cost > 0 ? pnl / pos.cost * 100 : 0))
                        .foregroundStyle(pnl >= 0 ? ChartView.up : ChartView.down)
                }.font(.callout.monospacedDigit())
            } else {
                Text("No position in \(c.id)").font(.caption).opacity(0.4)
            }
            Divider().opacity(0.3)
            row("Open positions", Fmt.sol(market.holdings))
            row("Unrealised", (market.unrealized >= 0 ? "+" : "") + Fmt.sol(market.unrealized))
            row("Realised", (market.realized >= 0 ? "+" : "") + Fmt.sol(market.realized))
            row("Total", Fmt.sol(market.equity) + "  " + Fmt.usd(market.equity * market.solUSD))
            Spacer()
            Toggle("Easy mode (75% green after you buy)", isOn: $easy).font(.caption)
            Button("Reset wallet") { market.reset() }.controlSize(.small)
        }
        .padding(.horizontal, 16).padding(.bottom, 14)
    }
    func row(_ k: String, _ v: String) -> some View {
        HStack { Text(k).opacity(0.6); Spacer(); Text(v) }.font(.callout.monospacedDigit())
    }
    func stat(_ k: String, _ v: String) -> some View {
        VStack(alignment: .trailing, spacing: 1) {
            Text(k).font(.system(size: 9)).opacity(0.45)
            Text(v).font(.system(size: 12, weight: .semibold).monospacedDigit())
        }
    }
}

final class Larp {
    static let shared = Larp()
    var tradeWindow: NSWindow?

    func openTrading() {
        if tradeWindow == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 800),
                             styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: false)
            w.titlebarAppearsTransparent = true; w.title = ""; w.isReleasedWhenClosed = false
            w.appearance = NSAppearance(named: .darkAqua)
            w.contentView = NSHostingView(rootView: TradingView(market: Market(sol: max(0.1, UserDefaults.standard.double(forKey: "paperSol")))))
            w.center()
            tradeWindow = w
        }
        NSApp.activate(ignoringOtherApps: true)
        tradeWindow?.makeKeyAndOrderFront(nil)
    }
}

// MARK: - Window snapping and tucking windows into the notch

// Watches window drags (via Accessibility). Release at a screen edge to snap, or on the notch to tuck the window away.
final class WindowSnap {
    enum Target: Equatable { case notch, frame(NSRect) }
    unowned let app: App
    var win: AXUIElement?, startPos: CGPoint?, dragging = false, target: Target?
    let preview: NSPanel

    init(app: App) {
        self.app = app
        preview = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        preview.level = .floating; preview.isOpaque = false; preview.backgroundColor = .clear; preview.hasShadow = false
        preview.ignoresMouseEvents = true; preview.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        preview.contentView = NSHostingView(rootView: shape.fill(Color.white.opacity(0.14)).overlay(shape.strokeBorder(Color.white.opacity(0.55), lineWidth: 2)).padding(6))
        NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) { [weak self] e in self?.handle(e) }
    }

    var m: Model { app.m }
    var primaryH: CGFloat { NSScreen.screens.first?.frame.height ?? 0 }

    func handle(_ e: NSEvent) {
        let d = UserDefaults.standard
        guard d.bool(forKey: "snapOn") || d.bool(forKey: "stashOn"), AXIsProcessTrusted() else { return }
        let p = NSEvent.mouseLocation
        switch e.type {
        case .leftMouseDown:
            dragging = false; target = nil
            win = windowAt(p); startPos = win.flatMap(position)
        case .leftMouseDragged:
            guard let w = win, let s = startPos else { return }
            if !dragging {
                guard let now = position(w), hypot(now.x - s.x, now.y - s.y) > 3 else { return }
                dragging = true
            }
            let t = targetAt(p)
            if t != target { target = t; showPreview(t) }
        case .leftMouseUp:
            defer { win = nil; dragging = false; target = nil; showPreview(nil); m.snapMode = false; m.snapHover = nil }
            guard dragging, let w = win, let t = target else { return }
            switch t {
            case .notch: tuck(w)
            case .frame(let r): setFrame(w, r)
            }
        default: break
        }
    }

    func targetAt(_ p: NSPoint) -> Target? {
        guard let sc = NSScreen.screens.first(where: { NSMouseInRect(p, $0.frame, false) }) else { return nil }
        let d = UserDefaults.standard, f = sc.frame, v = sc.visibleFrame, edge: CGFloat = 6, corner: CGFloat = 90
        // Near the notch: the island opens with snap layouts to drop onto.
        let inIsland = sc == app.screen && abs(p.x - f.midX) < Model.snapW / 2 + 20 && p.y > f.maxY - m.notchH - 110
        if m.snapMode != inIsland { m.snapMode = inIsland }
        if inIsland {
            let i = tileAt(p, f)
            if m.snapHover != i { m.snapHover = i }
            guard let i else { return nil }
            if i == Model.layouts.count { return d.bool(forKey: "stashOn") ? .notch : nil }
            let l = Model.layouts[i]
            return .frame(NSRect(x: v.minX + v.width * l.x, y: v.minY, width: v.width * l.w, height: v.height))
        }
        guard d.bool(forKey: "snapOn") else { return nil }
        let left = p.x <= f.minX + edge, right = p.x >= f.maxX - edge
        if left || right {
            let x = left ? v.minX : v.midX, w = v.width / 2
            if p.y >= f.maxY - corner { return .frame(NSRect(x: x, y: v.midY, width: w, height: v.height / 2)) }
            if p.y <= f.minY + corner { return .frame(NSRect(x: x, y: v.minY, width: w, height: v.height / 2)) }
            return .frame(NSRect(x: x, y: v.minY, width: w, height: v.height))
        }
        if p.y >= f.maxY - edge { return .frame(v) }   // top edge away from the notch: fill the screen
        return nil
    }

    // Which layout tile (0…6) is under the cursor; the notch itself counts as "tuck".
    func tileAt(_ p: NSPoint, _ f: NSRect) -> Int? {
        if p.y > f.maxY - m.notchH { return Model.layouts.count }
        let x = p.x - (f.midX - Model.snapW / 2 + 20), y = (f.maxY - m.notchH - 30) - p.y
        guard y >= -8, y <= 46, x >= 0, x < 7 * 58 else { return nil }
        let i = Int(x / 58)
        return x - CGFloat(i) * 58 <= 54 ? i : nil
    }

    func showPreview(_ t: Target?) {
        if case .frame(let r)? = t {
            preview.setFrame(r, display: true)
            if !preview.isVisible { preview.alphaValue = 0; preview.orderFrontRegardless() }
            preview.animator().alphaValue = 1
        } else { preview.orderOut(nil) }
        if t != .notch, m.hud?.kind == "stash" { m.hud = nil }
    }

    func windowAt(_ p: NSPoint) -> AXUIElement? {
        var el: AXUIElement?
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(p.x), Float(primaryH - p.y), &el) == .success, let el else { return nil }
        var pid: pid_t = 0
        AXUIElementGetPid(el, &pid)
        guard pid != getpid() else { return nil }
        var w: CFTypeRef?
        if AXUIElementCopyAttributeValue(el, kAXWindowAttribute as CFString, &w) == .success, let w { return (w as! AXUIElement) }
        var role: CFTypeRef?
        AXUIElementCopyAttributeValue(el, kAXRoleAttribute as CFString, &role)
        return (role as? String) == kAXWindowRole ? el : nil
    }

    func position(_ w: AXUIElement) -> CGPoint? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(w, kAXPositionAttribute as CFString, &v) == .success, let v else { return nil }
        var p = CGPoint.zero
        return AXValueGetValue(v as! AXValue, .cgPoint, &p) ? p : nil
    }

    // Accessibility uses top-left origin; AppKit uses bottom-left.
    func setFrame(_ w: AXUIElement, _ r: NSRect) {
        var origin = CGPoint(x: r.minX, y: primaryH - r.maxY), size = r.size
        guard let o = AXValueCreate(.cgPoint, &origin), let sz = AXValueCreate(.cgSize, &size) else { return }
        AXUIElementSetAttributeValue(w, kAXSizeAttribute as CFString, sz)
        AXUIElementSetAttributeValue(w, kAXPositionAttribute as CFString, o)
        AXUIElementSetAttributeValue(w, kAXSizeAttribute as CFString, sz)   // again, in case the move limited the size
    }

    func tuck(_ w: AXUIElement) {
        var pid: pid_t = 0
        AXUIElementGetPid(w, &pid)
        var t: CFTypeRef?
        AXUIElementCopyAttributeValue(w, kAXTitleAttribute as CFString, &t)
        let title = (t as? String).flatMap { $0.isEmpty ? nil : $0 } ?? NSRunningApplication(processIdentifier: pid)?.localizedName ?? "Window"
        AXUIElementSetAttributeValue(w, kAXMinimizedAttribute as CFString, kCFBooleanTrue)
        m.stash.append(Stashed(el: w, pid: pid, title: title))
        m.show(HUD(icon: "rectangle.on.rectangle", right: "\(m.stash.count)", kind: "stashed"), for: 1.5)
    }
}

let app = NSApplication.shared
let delegate = App()
app.delegate = delegate
app.run()
