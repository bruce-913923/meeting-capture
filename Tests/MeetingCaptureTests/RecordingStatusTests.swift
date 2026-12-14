import XCTest
@testable import MeetingCapture

/// 2026-12-14 的問題：線上會議只錄電腦播出的聲音，使用者自己講了 25 分鐘、沒開麥克風，整段沒錄到。
/// 19 場線上會議只有 1 場開過麥克風——操作上沒有任何一步讓人知道要開。
/// 改法：開始擷取時就選「我會發言／我只聽」，錄音中明講現在錄的是哪些聲音。
final class RecordingStatusTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_000_000)

    // MARK: 選單第一行：現在錄的是哪些聲音

    func testOnlineWithMicSaysBothSources() {
        XCTAssertEqual(RecordingStatus.sourcesLine(physical: false, micOn: true), "🎙 正在錄：會議聲音＋我的麥克風")
    }

    func testOnlineWithoutMicSaysOwnVoiceIsNotRecorded() {
        XCTAssertEqual(RecordingStatus.sourcesLine(physical: false, micOn: false), "正在錄：只有會議聲音（你這邊講的話不會錄到）")
    }

    func testPhysicalMeetingHasNoSourcesLine() {
        XCTAssertNil(RecordingStatus.sourcesLine(physical: true, micOn: false))
    }

    // MARK: 選單列圖示：分享螢幕時看不到通知，圖示要分得出有沒有錄麥克風

    func testMenuBarSymbolIdle() {
        XCTAssertEqual(RecordingStatus.menuBarSymbol(recording: false, physical: false, micOn: false), "waveform.circle")
    }

    func testMenuBarSymbolListeningOnly() {
        XCTAssertEqual(RecordingStatus.menuBarSymbol(recording: true, physical: false, micOn: false), "record.circle.fill")
    }

    func testMenuBarSymbolShowsMicWhenMicIsRecorded() {
        XCTAssertEqual(RecordingStatus.menuBarSymbol(recording: true, physical: false, micOn: true), "mic.circle.fill")
        XCTAssertEqual(RecordingStatus.menuBarSymbol(recording: true, physical: true, micOn: false), "mic.circle.fill")
    }

    // MARK: 多久沒人講話

    func testSilentSecondsCountsFromLastMeetingSound() {
        let n = RecordingStatus.silentSeconds(now: t0.addingTimeInterval(200), started: t0,
                                              audioLast: t0.addingTimeInterval(110), micSpeechLast: nil)
        XCTAssertEqual(n, 90)
    }

    func testSilentSecondsCountsFromStartWhenNothingHeardYet() {
        let n = RecordingStatus.silentSeconds(now: t0.addingTimeInterval(75), started: t0, audioLast: nil, micSpeechLast: nil)
        XCTAssertEqual(n, 75)
    }

    /// 選了「我會發言」之後自己講超過一分鐘，不該被當成「沒錄到聲音」
    func testOwnSpeechOnMicIsNotSilence() {
        let n = RecordingStatus.silentSeconds(now: t0.addingTimeInterval(200), started: t0,
                                              audioLast: t0.addingTimeInterval(110), micSpeechLast: t0.addingTimeInterval(195))
        XCTAssertEqual(n, 5)
    }

    // MARK: 無聲提醒的文字

    func testSilenceNoticeWithoutMicPointsToTheMic() {
        let n = RecordingStatus.silenceNotice(everHeard: true, physical: false, micOn: false)
        XCTAssertEqual(n.title, "已經 1 分鐘沒錄到聲音")
        XCTAssertEqual(n.body, "如果是你這邊在講話，請從選單把麥克風也錄進去")
    }

    func testSilenceNoticeBeforeAnySound() {
        XCTAssertEqual(RecordingStatus.silenceNotice(everHeard: false, physical: false, micOn: false).title, "1 分鐘都沒收到聲音")
    }

    func testSilenceNoticeWithMicAsksToCheckMeetingSound() {
        XCTAssertEqual(RecordingStatus.silenceNotice(everHeard: true, physical: false, micOn: true).body, "請確認會議還有聲音")
    }

    func testSilenceNoticePhysicalAsksToCheckMic() {
        XCTAssertEqual(RecordingStatus.silenceNotice(everHeard: true, physical: true, micOn: false).body, "請確認麥克風權限與收音")
    }

    func testSilenceTitlesListsEveryTitleSoTheWarningCanBeCleared() {
        XCTAssertEqual(Set(RecordingStatus.silenceTitles), ["已經 1 分鐘沒錄到聲音", "1 分鐘都沒收到聲音"])
    }
}
