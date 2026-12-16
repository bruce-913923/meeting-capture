import Foundation

/// 錄音中要讓使用者一眼知道「現在錄的是哪些聲音」。
/// 2026-12-14：線上會議只錄電腦播出的聲音，自己講的話不會從自己的電腦播出來；
/// 以前要開始後再去選單打開麥克風，19 場線上會議只有 1 場開過。
enum RecordingStatus {
    /// 選單第一行。實體會議本來就只錄麥克風，狀態列已經寫了，不另外顯示
    static func sourcesLine(physical: Bool, micOn: Bool) -> String? {
        if physical { return nil }
        return micOn ? "🎙 正在錄：會議聲音＋我的麥克風" : "正在錄：只有會議聲音（你這邊講的話不會錄到）"
    }

    /// 選單第二行：現在截的是哪裡。會自動跟著分享切換時才需要講；使用者自己選定一個視窗就不用再講一次
    static func frameSourceLine(follows: Bool, source: FrameSource?) -> String? {
        switch (follows, source) {
        case (_, nil): return nil
        case (true, .screen): return "🖥 正在截：你分享的螢幕（停止分享會自動切回會議視窗）"
        case (true, .window): return "正在截：會議視窗（你開始分享螢幕會自動改截螢幕）"
        case (false, .screen): return "正在截：整個螢幕"
        case (false, .window): return nil
        }
    }

    /// 選單列圖示：分享螢幕時 macOS 不顯示通知，圖示是唯一一直看得到的地方
    static func menuBarSymbol(recording: Bool, physical: Bool, micOn: Bool) -> String {
        guard recording else { return "waveform.circle" }
        return physical || micOn ? "mic.circle.fill" : "record.circle.fill"
    }

    /// 已經多久沒人講話（秒）。有錄麥克風時，自己這邊在講話也算有聲音，
    /// 否則選了「我會發言」的人自己講超過一分鐘就會被提醒「沒錄到聲音」
    static func silentSeconds(now: Date, started: Date, audioLast: Date?, micSpeechLast: Date?) -> Int {
        let last = [audioLast, micSpeechLast].compactMap { $0 }.max() ?? started
        return max(0, Int(now.timeIntervalSince(last)))
    }

    static let silenceTitles = ["已經 1 分鐘沒錄到聲音", "1 分鐘都沒收到聲音"]

    /// 連續 1 分鐘無聲的提醒。只聽模式最可能的原因是「自己在講話」，直接講怎麼辦
    static func silenceNotice(everHeard: Bool, physical: Bool, micOn: Bool) -> (title: String, body: String) {
        let title = everHeard ? silenceTitles[0] : silenceTitles[1]
        if physical { return (title, "請確認麥克風權限與收音") }
        return (title, micOn ? "請確認會議還有聲音" : "如果是你這邊在講話，請從選單把麥克風也錄進去")
    }
}
