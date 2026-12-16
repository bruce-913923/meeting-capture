import SwiftUI
import AppKit
import UniformTypeIdentifiers

@MainActor
final class AppState: ObservableObject {
    enum Phase: Equatable { case idle, recording, importing(String), error(String) }

    @Published var phase: Phase = .idle
    @Published var settings = Settings.load() { didSet { settings.save() } }
    @Published var windows: [CaptureTarget] = []
    @Published var otherWindows: [CaptureTarget] = []
    @Published var browserWindows: [CaptureTarget] = []
    /// 沒被會議軟體分享的螢幕（正在分享的那個已經排在 windows 最前面）
    @Published var screens: [CaptureTarget] = []
    private var windowTicker: Timer?
    @Published var startedAt: Date?
    @Published var slideCount = 0
    /// 錄音中選單第二行：現在截的是哪裡（自動跟著分享切換時才有）
    @Published var frameSourceLine: String?
    /// 最近 10 秒有錄到聲音（不是「錄到過一次」就一直亮著）
    @Published var hearingAudio = false
    /// 這場是否曾經錄到聲音，用來區分「還沒收到」和「中途沒聲音」
    @Published var everHeardAudio = false
    /// 已經連續多久沒錄到聲音（秒）；有聲音時為 0
    @Published var silentSeconds = 0
    @Published var lastDir: URL?
    @Published var warning: String?
    /// 線上會議錄音中，自己這邊的麥克風是否一起錄（開始時選「我會發言」就開，錄音中可切換）
    @Published var micOn = false
    @Published var micBusy = false
    @Published var isPhysical = false
    /// 螢幕錄音權限：沒有時找不到任何視窗，要明講，不能顯示成「沒看到會議視窗」
    @Published var hasScreenPermission = CGPreflightScreenCaptureAccess()
    private var askedPermission = false

    private var session: CaptureSession?
    private var ticker: Timer?
    /// 轉文字在背景排隊，不佔 phase：轉上一場時照樣可以開始擷取下一場。
    /// 一次只跑一個，避免搶 GPU；會議中的草稿最優先，其次是錄好的段落，最後才是整場收尾
    enum TJob: Equatable {
        case draft(dir: URL, file: URL)
        case segment(dir: URL, file: URL)
        /// 分人逐字稿：同一路要照時間順序處理（後面的檔用前面的人當聲音樣本），所以排在逐段轉文字之後、依加入順序跑
        case speakers(dir: URL, file: URL)
        case full(dir: URL, fresh: Bool)
        var dir: URL { switch self { case .draft(let d, _), .segment(let d, _), .speakers(let d, _), .full(let d, _): return d } }
        var rank: Int { switch self { case .draft: return 0; case .segment: return 1; case .speakers: return 2; case .full: return 3 } }
        var isFull: Bool { if case .full = self { return true }; return false }
    }
    @Published var jobs: [TJob] = []
    @Published var runningJob: TJob?
    /// 已拆成逐段的整場工作：第二次輪到時就直接收尾，避免某段一直轉失敗時無限重排
    private var expanded: Set<URL> = []
    /// 錄音中轉好的場次：等這場結束再跳整理視窗，不在會議中打斷
    private var waitingFinish: [URL] = []
    private var finishWindows: [URL: NSWindow] = [:]
    private var settingsWindow: NSWindow?
    /// 會議助手（錄音中才開）
    private(set) var assistant: Assistant?
    private var assistantPanel: NSPanel?

    init() {
        lastDir = Self.latestMeetingDir(root: settings.outputRoot)
        Task { await refreshWindows() }
        // 視窗清單每 5 秒更新一次：app 開著之後才開的會議（例如瀏覽器研討會）也要選得到
        windowTicker = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.phase != .recording, self.hasScreenPermission else { return }
                await self.refreshWindows()
            }
        }
    }

    /// 狀態列的聲音提示：依最近 10 秒的實際音量
    private var soundLabel: String {
        if hearingAudio { return "有收到聲音" }
        if !everHeardAudio { return "⚠️ 還沒收到聲音" }
        return silentSeconds >= 60 ? "⚠️ \(silentSeconds / 60) 分鐘沒收到聲音" : "目前安靜"
    }

    var statusLine: String {
        switch phase {
        case .idle:
            if !hasScreenPermission { return "⚠️ 沒有螢幕錄音權限，截不到會議畫面" }
            return windows.isEmpty && browserWindows.isEmpty ? "待命：沒看到會議視窗（可從「開始擷取 › 其他視窗」挑）" : "待命"
        case .recording:
            let secs = Int(Date().timeIntervalSince(startedAt ?? Date()))
            if isPhysical {
                return String(format: "錄音中（實體會議）%02d:%02d　%@", secs / 60, secs % 60, soundLabel)
            }
            return String(format: "擷取中 %02d:%02d　簡報 %d 張　%@", secs / 60, secs % 60, slideCount, soundLabel)
        case .importing(let s): return "匯入錄影中：\(s)"
        case .error(let s): return "錯誤：\(s)"
        }
    }

    /// 選單上的背景轉文字狀態
    var queueLine: String? {
        // 只列要收尾的場次；錄音中的邊錄邊轉不顯示
        let dirs = ([runningJob].compactMap { $0 } + jobs).filter { $0.dir != session?.dir }.map(\.dir)
        var seen: [URL] = []
        for d in dirs where !seen.contains(d) { seen.append(d) }
        guard let d = seen.first else { return nil }
        let more = seen.count > 1 ? "（後面還有 \(seen.count - 1) 場）" : ""
        return "背景轉文字：\(Self.displayName(d).prefix(28))\(more)"
    }

    nonisolated static func displayName(_ dir: URL) -> String {
        let t = MeetingFiles.title(dir); return t.isEmpty ? dir.lastPathComponent : t
    }

    func refreshWindows() async {
        hasScreenPermission = CGPreflightScreenCaptureAccess()
        do {
            // 自己正在分享螢幕時，會議視窗顯示的是與會者、不是分享的內容，所以「截整個螢幕」排最前面（預設選它）
            let allScreens = WindowFinder.screens()
            windows = try await allScreens.filter(\.shared) + WindowFinder.candidates()
            screens = allScreens.filter { !$0.shared }
            otherWindows = try await WindowFinder.allWindows()
            browserWindows = try await WindowFinder.browserWindows().filter { b in !windows.contains { !$0.wholeScreen && $0.id == b.id } }
            hasScreenPermission = true
        } catch {
            windows = []; otherWindows = []; browserWindows = []; screens = []
            if !CGPreflightScreenCaptureAccess() { hasScreenPermission = false }
            else { warning = "找視窗失敗：\(error.localizedDescription)" }
        }
        // 第一次發現沒權限時，讓系統把本 app 加進「螢幕與系統錄音」清單
        if !hasScreenPermission && !askedPermission { askedPermission = true; CGRequestScreenCaptureAccess() }
    }

    func openScreenPermissionSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
    }

    func relaunch() {
        let path = Bundle.main.bundlePath
        Shell.run("/bin/sh", ["-c", "(sleep 1; open \"\(path)\") >/dev/null 2>&1 &"])
        NSApp.terminate(nil)
    }

    // MARK: 開始與結束

    /// physical=true：實體會議，只錄麥克風、不截圖。
    /// mic=true：線上會議「我會發言」，一開始就把自己這邊的麥克風一起錄（2026-12-14：開始後才去開，幾乎沒人記得）
    func start(target: CaptureTarget? = nil, physical: Bool = false, mic: Bool = false) async {
        await refreshWindows()
        let t = physical ? nil : (target ?? windows.first)
        if !physical && t == nil {
            phase = .error("找不到會議視窗，請先加入會議，或從「開始擷取 › 其他視窗」挑一個"); return
        }
        if !physical && SystemAudio.isOutputMuted() {
            NSApp.activate(ignoringOtherApps: true)
            let a = NSAlert()
            a.messageText = "Mac 喇叭目前是靜音，這樣錄不到會議聲音"
            a.informativeText = "app 錄的是電腦播放出來的聲音，喇叭靜音時會錄到一片無聲。\n\n只要解除靜音就好，音量開到最小也錄得到，旁邊的人聽不到；麥克風不用開。"
            a.addButton(withTitle: "解除靜音並調到最小音量，開始錄")
            a.addButton(withTitle: "取消")
            guard a.runModal() == .alertFirstButtonReturn else { return }
            SystemAudio.unmuteQuietly()
        }
        do {
            let s = try CaptureSession(target: t, settings: settings)
            s.onError = { [weak self] msg in Task { @MainActor in self?.warning = msg } }
            let dir = s.dir
            s.onSegmentClosed = { [weak self] url in
                Task { @MainActor in
                    guard let self else { return }
                    self.enqueue(.segment(dir: dir, file: url))
                    if Speakers.enabled(self.settings) { self.enqueue(.speakers(dir: dir, file: url)) }
                }
            }
            s.onDraftClosed = { [weak self] url in Task { @MainActor in self?.enqueue(.draft(dir: dir, file: url)) } }
            try await s.start()
            session = s; startedAt = Date(); slideCount = 0; frameSourceLine = nil; hearingAudio = false; everHeardAudio = false; silentSeconds = 0; warning = nil; micOn = false
            phase = .recording
            isPhysical = physical
            if mic && !physical {
                // 麥克風打不開（沒權限）也照樣錄會議聲音，但要明講
                do { try await s.setMic(true); micOn = s.micOn }
                catch { warning = "麥克風打不開，現在只錄到會議聲音：\(error.localizedDescription)" }
            }
            let started = Date()
            var warnedSilent = false, warnedMute = false
            let muteWarning = "喇叭被切成靜音了，現在錄不到聲音"
            ticker = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
                Task { @MainActor in
                    guard let self, let s = self.session else { return }
                    self.slideCount = s.slideCount
                    self.frameSourceLine = RecordingStatus.frameSourceLine(follows: s.followsSharing, source: s.frameSource)
                    // 「有收到聲音」看最近 10 秒的實際音量，不是錄到過一次就一直亮著
                    let last = s.audioLastSoundAt
                    let now = Date()
                    self.hearingAudio = last.map { now.timeIntervalSince($0) < 10 } ?? false
                    if last != nil { self.everHeardAudio = true }
                    self.silentSeconds = self.hearingAudio ? 0 : RecordingStatus.silentSeconds(
                        now: now, started: started, audioLast: last, micSpeechLast: s.micLastSpeechAt)
                    // 喇叭靜音時 Teams 不播聲音，錄音是一片無聲（2026-12-10 實測：靜音一分鐘就少錄一分鐘）。
                    // 每 2 秒檢查一次（拔耳機切回內建喇叭時常會變成靜音）；取消靜音後警告自動消失，不再一直掛著。
                    if !physical {
                        let muted = SystemAudio.isOutputMuted()
                        if muted, !warnedMute {
                            warnedMute = true
                            self.warning = muteWarning
                            self.notify("喇叭被切成靜音了", "這段會議聲音錄不到，請解除靜音（音量開最小即可）")
                        } else if !muted, warnedMute {
                            warnedMute = false
                            if self.warning == muteWarning { self.warning = nil }
                        }
                    }
                    // 連續 1 分鐘沒錄到聲音（不是靜音造成的，例如會議沒聲音、權限問題）提醒一次；聲音回來後重新計算
                    let notice = RecordingStatus.silenceNotice(everHeard: self.everHeardAudio, physical: physical, micOn: self.micOn)
                    if self.silentSeconds >= 60, !warnedSilent, !warnedMute {
                        warnedSilent = true
                        self.warning = notice.title
                        self.notify(notice.title, notice.body)
                    } else if self.silentSeconds < 60, warnedSilent {
                        warnedSilent = false
                        if let w = self.warning, RecordingStatus.silenceTitles.contains(w) { self.warning = nil }
                    }
                    self.objectWillChange.send()
                }
            }
        } catch {
            phase = .error("無法開始擷取：\(error.localizedDescription)（第一次使用請到 系統設定 › 隱私權與安全性 › 螢幕與系統錄音 允許本 app）")
        }
    }

    /// 正在錄的那場會議資料夾
    var recordingDir: URL? { session?.dir }

    var providerName: String { settings.provider == .claude ? "Claude Code" : "Codex" }

    /// 開終端機跟 Claude Code／Codex 討論這場會議（會議中或會議後都可以）
    func discuss(dir: URL, resume: Bool) {
        do { try Discussion.open(dir: dir, settings: settings, live: dir == session?.dir, resume: resume) }
        catch { warning = "開不了討論：\(error.localizedDescription)" }
    }

    /// 打開會議助手浮動面板：一直浮在其他視窗上面（包括全螢幕的會議），可拖動、縮放
    func openAssistant() {
        guard let dir = session?.dir else { return }
        if let p = assistantPanel, assistant?.dir == dir { p.orderFrontRegardless(); p.makeKey(); return }
        closeAssistant()
        let a = Assistant(dir: dir, settings: { [weak self] in self?.settings ?? Settings() },
                          live: { [weak self] in self?.session?.dir == dir })
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 340, height: 560),
                        styleMask: [.titled, .closable, .resizable, .utilityWindow], backing: .buffered, defer: false)
        p.title = "會議助手：\(Self.displayName(dir).prefix(20))"
        p.isFloatingPanel = true
        p.level = .floating
        p.hidesOnDeactivate = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.isReleasedWhenClosed = false
        p.contentView = NSHostingView(rootView: AssistantView(a: a).environmentObject(self))
        if let screen = NSScreen.main?.visibleFrame {
            p.setFrameOrigin(NSPoint(x: screen.maxX - 360, y: screen.maxY - 580))
        }
        p.orderFrontRegardless()
        p.makeKey()
        NSApp.activate(ignoringOtherApps: true)
        assistant = a; assistantPanel = p
        a.start()
    }

    func closeAssistant() {
        assistant?.stop(); assistant = nil
        assistantPanel?.close(); assistantPanel = nil
    }

    /// 線上會議錄音中把自己這邊的麥克風加進來／拿掉（開始時選錯了可以改）
    func setMic(_ on: Bool) async {
        guard let s = session, !isPhysical, !micBusy else { return }
        micBusy = true; defer { micBusy = false }
        do { try await s.setMic(on); micOn = s.micOn }
        catch { micOn = s.micOn; warning = "麥克風打不開：\(error.localizedDescription)" }
    }

    func stop() async {
        guard let s = session else { return }
        ticker?.invalidate(); ticker = nil
        await s.stop()
        session = nil; micOn = false
        closeAssistant()
        lastDir = s.dir
        phase = .idle
        transcribe(dir: s.dir)
        // 錄這場時轉好的前幾場，現在才跳整理視窗
        for d in waitingFinish { openFinish(dir: d) }
        waitingFinish = []
    }

    /// 整場轉文字（結束擷取、匯入、重新轉文字）。fresh＝清掉之前逐段轉好的結果重轉
    func transcribe(dir: URL, fresh: Bool = false) {
        guard !jobs.contains(where: { $0.isFull && $0.dir == dir }) else { return }
        enqueue(.full(dir: dir, fresh: fresh))
    }

    func isQueued(_ dir: URL) -> Bool {
        (runningJob.map { $0.isFull && $0.dir == dir } ?? false) || jobs.contains { $0.isFull && $0.dir == dir }
    }

    private func enqueue(_ job: TJob) {
        guard runningJob != job, !jobs.contains(job) else { return }
        jobs.append(job)
        if runningJob == nil { Task { await runQueue() } }
    }

    private func runQueue() async {
        while let i = jobs.indices.min(by: { jobs[$0].rank < jobs[$1].rank || (jobs[$0].rank == jobs[$1].rank && $0 < $1) }) {
            let job = jobs.remove(at: i)
            runningJob = job
            let s = settings
            switch job {
            case .draft(let dir, let file), .segment(let dir, let file):
                let ok = await Transcriber.runLive(file: file, dir: dir, settings: s)
                if !ok, case .segment = job { warning = "會議中轉文字失敗一段，結束後會再轉一次" }
                runningJob = nil
            case .speakers(_, let file):
                // 分人失敗不擋後面：原本的逐字稿照常產生，整理時只是沒有分人版
                if let e = await Speakers.process(file: file, settings: s) { warning = "分人逐字稿有一段沒處理成功：\(e.suffix(160))" }
                runningJob = nil
            case .full(let dir, let fresh):
                // 逐檔轉的引擎：拆成一段一段排隊，中間可以插入會議中的草稿
                let first = !expanded.contains(dir)
                let todo = first ? await Transcriber.pending(dir: dir, settings: s, fresh: fresh) : []
                if first && fresh { Speakers.clear(dir: dir) }
                let spk = first && Speakers.enabled(s) ? Speakers.pending(dir: dir) : []
                if !todo.isEmpty || !spk.isEmpty {
                    expanded.insert(dir)
                    jobs.append(contentsOf: todo.map { TJob.segment(dir: dir, file: $0) })
                    jobs.append(contentsOf: spk.map { TJob.speakers(dir: dir, file: $0) })
                    jobs.append(.full(dir: dir, fresh: false))
                    runningJob = nil
                    continue
                }
                expanded.remove(dir)
                var failure: String?
                do { try await Transcriber.transcribe(dir: dir, settings: s) }
                catch { failure = error.localizedDescription }
                if Speakers.enabled(s) { Speakers.assemble(dir: dir, settings: s) }
                if failure == nil { Transcriber.clearLive(dir: dir) }
                runningJob = nil
                finished(dir: dir, failure: failure)
            }
        }
    }

    private func finished(dir: URL, failure: String?) {
        let name = Self.displayName(dir)
        if let failure {
            warning = "轉文字失敗（\(name)）：\(failure)"
            notify("轉文字失敗：\(name)", failure)
        }
        if phase == .recording {
            waitingFinish.append(dir)
            if failure == nil { notify("「\(name)」文字已轉好", "這場結束後再跳出整理視窗；也可以從「整理會議」選單先打開") }
        } else {
            if failure == nil { notify("「\(name)」文字已轉好", "接著選擇整理方式") }
            openFinish(dir: dir)   // 失敗也開：仍可只用字幕與截圖整理
        }
    }

    // MARK: 視窗

    func openFinish(dir: URL) {
        waitingFinish.removeAll { $0 == dir }
        finishWindows[dir]?.close()
        let view = FinishView(dir: dir).environmentObject(self)
        finishWindows[dir] = makeWindow(title: "整理會議：\(dir.lastPathComponent)", view: view, size: NSSize(width: 620, height: 560))
    }

    func openSettings() {
        settingsWindow?.close()
        settingsWindow = makeWindow(title: "Meeting Capture 設定", view: SettingsView().environmentObject(self), size: NSSize(width: 620, height: 640))
    }

    private func makeWindow<V: View>(title: String, view: V, size: NSSize) -> NSWindow {
        let w = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                         styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        w.title = title
        w.contentView = NSHostingView(rootView: view)
        w.isReleasedWhenClosed = false
        w.center()
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        return w
    }

    func openFolder(_ url: URL?) {
        if let url { NSWorkspace.shared.open(url) }
    }

    // MARK: 小工具

    func notify(_ title: String, _ body: String) {
        let esc = { (s: String) in s.replacingOccurrences(of: "\"", with: "'") }
        Shell.run("/usr/bin/osascript", ["-e", "display notification \"\(esc(body))\" with title \"\(esc(title))\""])
    }

    func alert(_ title: String, _ message: String) {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert(); a.messageText = title; a.informativeText = message; a.runModal()
    }

    static func latestMeetingDir(root: String) -> URL? { meetings(root: root, limit: 1).first?.dir }

    /// 會議資料夾清單，依 meta.json 的開始時間由新到舊（不靠資料夾名稱排序）
    static func meetings(root: String, limit: Int = 10) -> [MeetingEntry] {
        let fm = FileManager.default
        let items = (try? fm.contentsOfDirectory(at: URL(fileURLWithPath: root), includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        let iso = ISO8601DateFormatter()
        let list: [MeetingEntry] = items.compactMap { dir in
            let metaURL = dir.appendingPathComponent("meta.json")
            guard fm.fileExists(atPath: metaURL.path) else { return nil }
            let o = (try? Data(contentsOf: metaURL)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
            let started = (o["startedAt"] as? String).flatMap { iso.date(from: $0) }
                ?? (try? dir.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let outputs = ["summary.md", "minutes.md", "article.md", "output.md", "notion-page.md"]
            let done = outputs.contains { fm.fileExists(atPath: dir.appendingPathComponent($0).path) }
            return MeetingEntry(dir: dir, title: o["title"] as? String ?? dir.lastPathComponent, started: started, organized: done)
        }
        return Array(list.sorted { $0.started > $1.started }.prefix(limit))
    }

    /// 選單「匯入錄影或錄音檔…」：抽音軌與簡報 → 轉文字 → 跳出整理視窗
    func importVideo() {
        NSApp.activate(ignoringOtherApps: true)
        let p = NSOpenPanel()
        p.canChooseFiles = true; p.canChooseDirectories = false
        p.allowedContentTypes = [.movie, .mpeg4Movie, .quickTimeMovie, .audio]
        p.message = "選會議錄影或錄音檔（mp4、mov、m4a、mp3、wav 等）"
        guard p.runModal() == .OK, let url = p.url else { return }
        phase = .importing("準備中")
        Task {
            do {
                let dir = try await VideoImporter.run(video: url, settings: settings) { frac, msg in
                    Task { @MainActor in self.phase = .importing("\(Int(frac * 100))%　\(msg)") }
                }
                lastDir = dir
                phase = .idle
                transcribe(dir: dir)
            } catch {
                phase = .error("匯入失敗：\(error.localizedDescription)")
                notify("匯入錄影失敗", error.localizedDescription)
            }
        }
    }

    /// 選單「開啟其他會議資料夾…」
    func chooseMeeting() {
        NSApp.activate(ignoringOtherApps: true)
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false
        p.directoryURL = URL(fileURLWithPath: settings.outputRoot)
        p.message = "選一場會議的資料夾（裡面要有 meta.json 或錄音、逐字稿）"
        guard p.runModal() == .OK, let url = p.url else { return }
        lastDir = url
        openFinish(dir: url)
    }
}

struct MeetingEntry: Identifiable {
    let dir: URL
    let title: String
    let started: Date
    let organized: Bool
    var id: String { dir.path }
    var label: String {
        let f = DateFormatter(); f.dateFormat = "M/d HH:mm"
        return "\(organized ? "✓ " : "　 ")\(f.string(from: started))　\(title.prefix(28))"
    }
}
