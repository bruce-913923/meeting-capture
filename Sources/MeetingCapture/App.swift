import SwiftUI

@main
struct MeetingCaptureApp: App {
    @StateObject private var state = AppState()

    init() { CLI.runIfRequested() }

    var body: some Scene {
        MenuBarExtra {
            MenuContent().environmentObject(state)
        } label: {
            Image(systemName: RecordingStatus.menuBarSymbol(
                recording: state.phase == .recording, physical: state.isPhysical, micOn: state.micOn))
        }
        .menuBarExtraStyle(.menu)
    }
}

struct MenuContent: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        Text(state.statusLine)
        if let q = state.queueLine { Text(q) }
        if let w = state.warning { Text("⚠️ \(w)") }
        if !state.hasScreenPermission {
            Text("系統設定 › 隱私權與安全性 › 螢幕與系統錄音：把 Meeting Capture 打開。")
            Text("如果它已經是開的，那是舊版留下的：先選它按「−」刪掉，再按「＋」加入 /Applications 裡的 Meeting Capture。")
            Button("打開螢幕錄音設定") { state.openScreenPermissionSettings() }
            Button("設定好了，重新開啟 app") { state.relaunch() }
            Divider()
        }
        if state.phase != .recording {
            Text("提醒：線上會議錄的是電腦播出的聲音，喇叭不能靜音（音量開最小即可）")
        }
        Divider()
        switch state.phase {
        case .recording:
            if let line = RecordingStatus.sourcesLine(physical: state.isPhysical, micOn: state.micOn) { Text(line) }
            if let line = state.frameSourceLine { Text(line) }
            Button("結束擷取") { Task { await state.stop() } }
            if let dir = state.recordingDir {
                Button("打開會議助手（重點整理＋問問題）") { state.openAssistant() }
                Button(Discussion.hasPrevious(dir) ? "在 \(state.providerName) 繼續討論這場會議" : "在 \(state.providerName) 討論這場會議") {
                    state.discuss(dir: dir, resume: Discussion.hasPrevious(dir))
                }
            }
            if !state.isPhysical {
                if #available(macOS 15.0, *) {
                    Button(state.micOn ? "改成只聽（不錄我的麥克風）" : "我要發言了：把我的麥克風也錄進去") {
                        Task { await state.setMic(!state.micOn) }
                    }
                    .disabled(state.micBusy)
                } else {
                    Text("錄麥克風需要 macOS 15 以上")
                }
            }
        case .importing:
            Text("匯入完成後會排進背景轉文字，轉好跳出整理視窗")
        default:
            // 選視窗的同時就選了錄法：以前麥克風要開始後再去開，19 場線上會議只有 1 場開過（2026-12-14）
            if #available(macOS 15.0, *) {
                Menu("開始擷取：我會發言（會議聲音＋我的麥克風）") { windowList(mic: true) }
                Menu("開始擷取：我只聽（只錄會議聲音）") { windowList(mic: false) }
            } else {
                Menu("開始擷取（只錄會議聲音）") { windowList(mic: false) }
                Text("連自己的麥克風一起錄需要 macOS 15 以上")
            }
            Button("只錄麥克風（實體會議，沒開會議軟體）") { Task { await state.start(physical: true) } }
            Button("匯入錄影或錄音檔…") { state.importVideo() }
        }
        Divider()
        if state.phase != .recording {
            // 每場會議一個子選單，所有動作都從這裡進去
            Menu("整理會議（✓＝整理過）") {
                ForEach(AppState.meetings(root: state.settings.outputRoot)) { m in
                    Menu(m.label) {
                        Button("整理…") { state.lastDir = m.dir; state.openFinish(dir: m.dir) }
                        // 討論過就接著上次的聊（要重來在對話裡打 /clear）
                        Button(Discussion.hasPrevious(m.dir) ? "在 \(state.providerName) 繼續討論" : "在 \(state.providerName) 討論") {
                            state.discuss(dir: m.dir, resume: Discussion.hasPrevious(m.dir))
                        }
                        Button(state.isQueued(m.dir) ? "轉文字中…" : "重新轉文字") { state.transcribe(dir: m.dir, fresh: true) }
                            .disabled(state.isQueued(m.dir))
                        Button("打開資料夾") { state.openFolder(m.dir) }
                    }
                }
                Divider()
                Button("開啟其他會議資料夾…") { state.chooseMeeting() }
            }
        }
        Button("設定…") { state.openSettings() }
        Divider()
        Button("結束 Meeting Capture") { NSApp.terminate(nil) }
    }

    /// 可以截的視窗清單；mic 決定這場要不要連自己這邊的麥克風一起錄
    @ViewBuilder
    private func windowList(mic: Bool) -> some View {
        if !state.windows.isEmpty {
            Text("會議軟體")
            // 螢幕編號可能跟視窗編號撞號，所以用整筆資料當識別
            ForEach(state.windows, id: \.self) { w in
                Button(w.label) { Task { await state.start(target: w, mic: mic) } }
            }
        }
        if !state.browserWindows.isEmpty {
            Divider()
            Text("瀏覽器（截的是最前面那個分頁，會議分頁要留在前面）")
            ForEach(state.browserWindows) { w in
                Button(w.label) { Task { await state.start(target: w, mic: mic) } }
            }
        }
        if !state.screens.isEmpty {
            Divider()
            Text("整個螢幕（自己分享螢幕時選這個）")
            ForEach(state.screens, id: \.self) { w in
                Button(w.label) { Task { await state.start(target: w, mic: mic) } }
            }
        }
        Divider()
        Menu("其他視窗") {
            ForEach(state.otherWindows) { w in
                Button(w.label) { Task { await state.start(target: w, mic: mic) } }
            }
        }
        Button("重新找視窗") { Task { await state.refreshWindows() } }
    }
}
