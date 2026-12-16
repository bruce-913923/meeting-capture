import Foundation
import ScreenCaptureKit
import CoreAudio
import CoreGraphics

/// 可以截的會議視窗（Teams 主視窗或分享內容的彈出視窗）
struct CaptureTarget: Identifiable, Hashable {
    /// 視窗編號；截整個螢幕時是螢幕編號
    let id: CGWindowID
    let app: String
    let title: String
    let size: CGSize
    /// 截整個螢幕（自己分享螢幕時用：會議視窗這時顯示的是與會者，不是分享出去的內容）
    var wholeScreen = false
    /// 會議軟體正在分享這個螢幕
    var shared = false
    /// 截整個螢幕時選單上顯示的字（title 留給會議資料夾命名用）
    var screenName = ""
    var label: String {
        "\(wholeScreen ? screenName : (title.isEmpty ? "(無標題)" : title))  \(Int(size.width))×\(Int(size.height))"
    }
    /// 錄音中自動跟著分享切換：選的是會議軟體的視窗，或開始時就認出正在分享的螢幕。
    /// 手動從「整個螢幕」「瀏覽器」「其他視窗」選的，照使用者選的截，不自動換。
    var followsSharing: Bool { wholeScreen ? shared : WindowFinder.isMeetingApp(app) }
}

/// 這一次截圖要截哪裡
enum FrameSource: Equatable {
    case window(CGWindowID)
    case screen(CGDirectDisplayID)
}

enum WindowFinder {
    /// 會議 app 的名稱關鍵字（整個 app 的視窗都算）
    static let appKeywords = ["Teams", "zoom.us", "Zoom", "Webex", "Slack"]
    /// 瀏覽器裡的會議（例如 Google Meet）：瀏覽器視窗標題要含這些字
    static let browserApps = ["Google Chrome", "Microsoft Edge", "Safari", "Arc", "Firefox", "Brave Browser"]
    static let browserTitleKeywords = ["Meet", "meet.google", "Teams", "Zoom", "Webex", "webinar", "Webinar", "直播", "研討會"]

    static func candidates() async throws -> [CaptureTarget] {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        return content.windows
            .filter { w in
                guard let name = w.owningApplication?.applicationName,
                      w.windowLayer == 0, w.frame.width > 400, w.frame.height > 300 else { return false }
                if appKeywords.contains(where: { name.localizedCaseInsensitiveContains($0) }) { return true }
                let title = w.title ?? ""
                return browserApps.contains(name) && browserTitleKeywords.contains { title.localizedCaseInsensitiveContains($0) }
            }
            .map { CaptureTarget(id: $0.windowID, app: $0.owningApplication?.applicationName ?? "",
                                 title: $0.title ?? "", size: $0.frame.size) }
            .sorted { $0.size.width * $0.size.height > $1.size.width * $1.size.height }
    }

    /// 找不到會議視窗時，讓使用者從所有視窗裡挑
    static func allWindows() async throws -> [CaptureTarget] {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        return content.windows
            .filter { $0.windowLayer == 0 && $0.frame.width > 400 && $0.frame.height > 300 && $0.owningApplication != nil }
            .map { CaptureTarget(id: $0.windowID, app: $0.owningApplication?.applicationName ?? "",
                                 title: "\($0.owningApplication?.applicationName ?? "")：\($0.title ?? "")", size: $0.frame.size) }
    }

    /// 瀏覽器視窗（網頁研討會、直播等標題猜不到的會議）：直接列在選單第一層，不用鑽進「其他視窗」
    static func browserWindows() async throws -> [CaptureTarget] {
        try await allWindows().filter { browserApps.contains($0.app) }
    }

    static func scWindow(id: CGWindowID) async throws -> SCWindow? {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
        return content.windows.first { $0.windowID == id }
    }

    // MARK: 自己分享螢幕時：截整個螢幕

    /// 判斷用的視窗資料（跟系統 API 分開，測試可以直接餵）
    struct WindowInfo {
        let app: String
        let title: String
        let layer: Int
        let frame: CGRect
        let onScreen: Bool
        var id: CGWindowID = 0
    }

    struct ScreenInfo {
        let id: CGDirectDisplayID
        let frame: CGRect
        let builtin: Bool
    }

    static func isMeetingApp(_ name: String) -> Bool {
        appKeywords.contains { name.localizedCaseInsensitiveContains($0) }
    }

    /// 會議軟體蓋在這個螢幕上、跟螢幕一樣大的浮層（Teams 分享螢幕時的紅框）；沒有就是沒在分享這個螢幕
    private static func sharingOverlay(on s: ScreenInfo, windows: [WindowInfo]) -> WindowInfo? {
        windows.first { w in
            w.onScreen && w.layer > 0 && isMeetingApp(w.app)
                && abs(w.frame.minX - s.frame.minX) <= 2 && abs(w.frame.minY - s.frame.minY) <= 2
                && abs(w.frame.width - s.frame.width) <= 2 && abs(w.frame.height - s.frame.height) <= 2
        }
    }

    /// 錄音中每次截圖前判斷這次要截哪裡：
    /// 自己正在分享螢幕就截那個螢幕（會議視窗這時被收起來，叫回來也只有與會者頭像）；
    /// 沒在分享就截會議視窗（同事分享的內容在裡面，簡報區也切得準）。
    static func source(for target: CaptureTarget, screens: [ScreenInfo], windows: [WindowInfo]) -> FrameSource {
        let chosen: FrameSource = target.wholeScreen ? .screen(target.id) : .window(target.id)
        guard target.followsSharing else { return chosen }
        if let s = screens.first(where: { sharingOverlay(on: $0, windows: windows) != nil }) { return .screen(s.id) }
        guard target.wholeScreen else { return chosen }
        // 開始擷取時已經在分享、現在停止了：回到畫面上最大的會議視窗；找不到就繼續截原本的螢幕
        let meeting = windows.filter {
            $0.onScreen && $0.layer == 0 && isMeetingApp($0.app) && $0.frame.width > 400 && $0.frame.height > 300
        }.max { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
        return meeting.map { .window($0.id) } ?? chosen
    }

    /// 每個螢幕一個「截整個螢幕」的目標；會議軟體正在分享的那個排最前面並標出來。
    /// 分享螢幕時會議軟體會在那個螢幕蓋一層跟螢幕一樣大的浮層（Teams 的紅框），用它認出是哪個螢幕。
    static func screenTargets(screens: [ScreenInfo], windows: [WindowInfo]) -> [CaptureTarget] {
        let meeting = meetingTitle(windows: windows)
        let targets = screens.map { s -> CaptureTarget in
            let overlay = sharingOverlay(on: s, windows: windows)
            let shared = overlay != nil
            // 浮層常是輔助程式的（Microsoft Teams ModuleHost），app 名稱取同一套會議軟體裡最短的那個
            let app = overlay.map { o in
                windows.map(\.app).filter { isMeetingApp($0) && o.app.hasPrefix($0) }.min { $0.count < $1.count } ?? o.app
            }
            let name = shared ? "你正在分享的螢幕（截整個螢幕）" + (meeting.map { "：\($0)" } ?? "")
                              : (s.builtin ? "內建螢幕" : "外接螢幕")
            return CaptureTarget(id: s.id, app: app ?? "整個螢幕", title: meeting ?? "分享螢幕", size: s.frame.size,
                                 wholeScreen: true, shared: shared, screenName: name)
        }
        return targets.filter(\.shared) + targets.filter { !$0.shared }
    }

    /// 會議名稱：會議主視窗在畫面上就用它的標題；被收起來時（分享螢幕中），
    /// 找標題剛好是畫面上小預覽標題結尾的那個（「會議精簡檢視 | Mobius 交接」的結尾是「Mobius 交接」）。
    static func meetingTitle(windows: [WindowInfo]) -> String? {
        let big = windows.filter {
            isMeetingApp($0.app) && $0.layer == 0 && $0.frame.width > 400 && $0.frame.height > 300 && !$0.title.isEmpty
        }
        if let w = big.filter(\.onScreen).max(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }) {
            return w.title
        }
        let small = windows.filter { $0.onScreen && isMeetingApp($0.app) }.map(\.title)
        return big.first { b in small.contains { $0.count > b.title.count && $0.hasSuffix(b.title) } }?.title
    }

    static func screens() -> [CaptureTarget] {
        let now = live()
        return screenTargets(screens: now.screens, windows: now.windows)
    }

    static func currentSource(for target: CaptureTarget) -> FrameSource {
        guard target.followsSharing else { return target.wholeScreen ? .screen(target.id) : .window(target.id) }
        let now = live()
        return source(for: target, screens: now.screens, windows: now.windows)
    }

    /// 現在的螢幕與所有視窗（包含不在畫面上的）
    private static func live() -> (screens: [ScreenInfo], windows: [WindowInfo]) {
        var count: UInt32 = 0
        CGGetActiveDisplayList(0, nil, &count)
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        CGGetActiveDisplayList(count, &ids, &count)
        let screens = ids.prefix(Int(count)).map { ScreenInfo(id: $0, frame: CGDisplayBounds($0), builtin: CGDisplayIsBuiltin($0) != 0) }
        let raw = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? []
        let windows = raw.map { w -> WindowInfo in
            let b = (w[kCGWindowBounds as String] as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0) } ?? .zero
            return WindowInfo(app: w[kCGWindowOwnerName as String] as? String ?? "",
                              title: w[kCGWindowName as String] as? String ?? "",
                              layer: w[kCGWindowLayer as String] as? Int ?? 0, frame: b,
                              onScreen: w[kCGWindowIsOnscreen as String] as? Bool ?? false,
                              id: CGWindowID(w[kCGWindowNumber as String] as? Int ?? 0))
        }
        return (Array(screens), windows)
    }
}

enum SystemAudio {
    /// 喇叭靜音時 Teams 不播聲音，ScreenCaptureKit 錄到的是無聲（2026-12-10 實測）
    /// 錄音中每 2 秒查一次，先用 CoreAudio 直接讀（不用每次開 osascript）；裝置沒有靜音屬性時才退回 osascript
    static func isOutputMuted() -> Bool {
        if let m = coreAudioMuted() { return m }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-e", "output muted of (get volume settings)"]
        let pipe = Pipe(); p.standardOutput = pipe
        try? p.run(); p.waitUntilExit()
        let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        return out.trimmingCharacters(in: .whitespacesAndNewlines) == "true"
    }

    private static func coreAudioMuted() -> Bool? {
        var device = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &device) == noErr else { return nil }
        var muted = UInt32(0)
        size = UInt32(MemoryLayout<UInt32>.size)
        addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute,
                                          mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectHasProperty(device, &addr),
              AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &muted) == noErr else { return nil }
        return muted != 0
    }

    /// 解除靜音並把音量調到很小（使用者在提示視窗按了按鈕才會呼叫）
    static func unmuteQuietly() {
        Shell.run("/usr/bin/osascript", ["-e", "set volume output volume 3", "-e", "set volume without output muted"])
    }
}
