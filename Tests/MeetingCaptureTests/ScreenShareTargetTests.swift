import XCTest
import CoreGraphics
@testable import MeetingCapture

/// 2026-12-16 的問題：自己在 Teams 分享螢幕時，「開始擷取」的清單裡沒有 Teams。
/// 分享時 Teams 會把會議主視窗收起來，畫面上只剩左上角的小預覽和分享控制列（都很小、也不讓人截），
/// 而清單只列「在畫面上、夠大」的視窗。就算把主視窗叫回來選它，截到的也是與會者頭像，不是自己分享的內容。
/// 改法：會議軟體正在分享某個螢幕時，清單最前面多一項「截整個螢幕」；另外每個螢幕都能手動選。
/// 下面的視窗資料是當天實際量到的。
final class ScreenShareTargetTests: XCTestCase {
    typealias W = WindowFinder.WindowInfo
    typealias S = WindowFinder.ScreenInfo

    let builtin = S(id: 1, frame: CGRect(x: 0, y: 0, width: 1512, height: 982), builtin: true)
    let external = S(id: 2, frame: CGRect(x: 1512, y: 0, width: 1920, height: 1080), builtin: false)
    var screens: [S] { [builtin, external] }

    /// 分享螢幕中、會議主視窗被收起來（當天的狀況）
    var sharingWithMainHidden: [W] {
        [
            W(app: "Microsoft Teams ModuleHost", title: "Sharing Indicator", layer: 2147483631,
              frame: CGRect(x: 1512, y: 0, width: 1920, height: 1080), onScreen: true),
            W(app: "Microsoft Teams", title: "共用控制列 | anonymous", layer: 24,
              frame: CGRect(x: 2300, y: 0, width: 297, height: 35), onScreen: true),
            W(app: "Microsoft Teams", title: "會議精簡檢視 | Mobius 交接 | anonymous", layer: 24,
              frame: CGRect(x: 1520, y: 40, width: 192, height: 307), onScreen: true),
            W(app: "Microsoft Teams", title: "Mobius 交接 | anonymous", layer: 0,
              frame: CGRect(x: 80, y: 60, width: 1344, height: 840), onScreen: false),
            W(app: "Microsoft Teams", title: "會議加入 | Microsoft Teams 會議", layer: 0,
              frame: CGRect(x: 80, y: 60, width: 1344, height: 840), onScreen: false),
            W(app: "Microsoft Teams", title: "Microsoft Teams", layer: 0,
              frame: CGRect(x: 0, y: 0, width: 800, height: 600), onScreen: false),
            W(app: "Firefox", title: "CSD-KHCathayLab Team Epics Backlog - Boards", layer: 0,
              frame: CGRect(x: 1512, y: 30, width: 1920, height: 1050), onScreen: true),
        ]
    }

    // MARK: 會議軟體正在分享的螢幕

    func testSharedScreenIsOfferedFirstAndMarked() {
        let t = WindowFinder.screenTargets(screens: screens, windows: sharingWithMainHidden)
        XCTAssertEqual(t.count, 2)
        XCTAssertTrue(t[0].wholeScreen)
        XCTAssertTrue(t[0].shared)
        XCTAssertEqual(t[0].id, 2)
        XCTAssertEqual(t[0].size, CGSize(width: 1920, height: 1080))
        XCTAssertFalse(t[1].shared)
        XCTAssertEqual(t[1].id, 1)
    }

    func testSharedScreenUsesMeetingNameSoTheFolderIsNamedAfterTheMeeting() {
        let t = WindowFinder.screenTargets(screens: screens, windows: sharingWithMainHidden)
        XCTAssertEqual(t[0].title, "Mobius 交接 | anonymous")
        XCTAssertEqual(t[0].app, "Microsoft Teams")
        XCTAssertEqual(t[0].label, "你正在分享的螢幕（截整個螢幕）：Mobius 交接 | anonymous  1920×1080")
    }

    func testMeetingNameComesFromMainWindowWhenItIsBackOnScreen() {
        // 使用者把主視窗叫回來：小預覽消失，主視窗在畫面上
        let w = sharingWithMainHidden.filter { !$0.title.hasPrefix("會議精簡檢視") }.map {
            $0.title == "Mobius 交接 | anonymous" ? W(app: $0.app, title: $0.title, layer: 0, frame: $0.frame, onScreen: true) : $0
        }
        XCTAssertEqual(WindowFinder.meetingTitle(windows: w), "Mobius 交接 | anonymous")
        XCTAssertTrue(WindowFinder.screenTargets(screens: screens, windows: w)[0].shared)
    }

    func testMeetingNameIsNilWhenNothingMatches() {
        let w = sharingWithMainHidden.filter { !$0.title.contains("Mobius") }
        XCTAssertNil(WindowFinder.meetingTitle(windows: w))
        let t = WindowFinder.screenTargets(screens: screens, windows: w)
        XCTAssertEqual(t[0].title, "分享螢幕")
        XCTAssertEqual(t[0].label, "你正在分享的螢幕（截整個螢幕）  1920×1080")
    }

    // MARK: 沒在分享

    func testNoSharingListsEveryScreenUnmarked() {
        let w = [W(app: "Microsoft Teams", title: "Mobius 交接 | anonymous", layer: 0,
                   frame: CGRect(x: 80, y: 60, width: 1344, height: 840), onScreen: true)]
        let t = WindowFinder.screenTargets(screens: screens, windows: w)
        XCTAssertEqual(t.map(\.shared), [false, false])
        XCTAssertEqual(t.map(\.label), ["內建螢幕  1512×982", "外接螢幕  1920×1080"])
        XCTAssertEqual(t[0].title, "Mobius 交接 | anonymous")
    }

    func testFullScreenWindowOfAnotherAppIsNotSharing() {
        // 別的 app 蓋滿整個螢幕的浮層（例如截圖工具）不算分享
        let w = [W(app: "Screenshot", title: "", layer: 1000, frame: external.frame, onScreen: true)]
        XCTAssertEqual(WindowFinder.screenTargets(screens: screens, windows: w).map(\.shared), [false, false])
    }

    func testMeetingWindowMaximizedOnAScreenIsNotSharing() {
        // 會議主視窗自己放到最大（一般視窗層）不算分享
        let w = [W(app: "Microsoft Teams", title: "Mobius 交接 | anonymous", layer: 0, frame: external.frame, onScreen: true)]
        XCTAssertEqual(WindowFinder.screenTargets(screens: screens, windows: w).map(\.shared), [false, false])
    }

    // MARK: 錄音中自動跟著分享切換（2026-12-16：實際流程是先加入會議開錄音，正式開始才分享；線上同事也會分享）

    let teamsMainID: CGWindowID = 41434
    var teamsWindowTarget: CaptureTarget {
        CaptureTarget(id: teamsMainID, app: "Microsoft Teams", title: "Mobius 交接 | anonymous", size: CGSize(width: 1344, height: 840))
    }
    /// 沒人在分享、或同事在分享：會議主視窗在畫面上，沒有紅框
    var notSharing: [W] {
        [W(app: "Microsoft Teams", title: "Mobius 交接 | anonymous", layer: 0,
           frame: CGRect(x: 80, y: 60, width: 1344, height: 840), onScreen: true, id: teamsMainID),
         W(app: "Firefox", title: "Boards", layer: 0, frame: CGRect(x: 1512, y: 30, width: 1920, height: 1050), onScreen: true, id: 900)]
    }

    func testStartedOnTeamsWindowCapturesTheWindowWhileNotSharing() {
        XCTAssertEqual(WindowFinder.source(for: teamsWindowTarget, screens: screens, windows: notSharing), .window(teamsMainID))
    }

    func testStartedOnTeamsWindowSwitchesToMyScreenWhenIStartSharing() {
        XCTAssertEqual(WindowFinder.source(for: teamsWindowTarget, screens: screens, windows: sharingWithMainHidden), .screen(2))
    }

    func testStartedWhileSharingGoesBackToTeamsWindowWhenIStop() {
        let started = WindowFinder.screenTargets(screens: screens, windows: sharingWithMainHidden)[0]
        XCTAssertEqual(WindowFinder.source(for: started, screens: screens, windows: sharingWithMainHidden), .screen(2))
        XCTAssertEqual(WindowFinder.source(for: started, screens: screens, windows: notSharing), .window(teamsMainID))
    }

    func testStartedWhileSharingKeepsTheScreenWhenNoMeetingWindowIsVisible() {
        let started = WindowFinder.screenTargets(screens: screens, windows: sharingWithMainHidden)[0]
        let w = [W(app: "Firefox", title: "Boards", layer: 0, frame: external.frame, onScreen: true, id: 900)]
        XCTAssertEqual(WindowFinder.source(for: started, screens: screens, windows: w), .screen(2))
    }

    func testFollowsWhenISwitchToSharingTheOtherScreen() {
        let w = [W(app: "Microsoft Teams ModuleHost", title: "Sharing Indicator", layer: 2147483631, frame: builtin.frame, onScreen: true)]
        XCTAssertEqual(WindowFinder.source(for: teamsWindowTarget, screens: screens, windows: w), .screen(1))
    }

    func testScreenPickedByHandNeverSwitches() {
        // 從「整個螢幕」手動選的（例如會議室接螢幕的實體會議）照使用者選的截
        let manual = WindowFinder.screenTargets(screens: screens, windows: notSharing).first { $0.id == 1 }!
        XCTAssertEqual(WindowFinder.source(for: manual, screens: screens, windows: sharingWithMainHidden), .screen(1))
    }

    func testWindowOfAnotherAppNeverSwitches() {
        // 從「其他視窗」「瀏覽器」選的不是會議軟體的視窗，照使用者選的截
        let firefox = CaptureTarget(id: 900, app: "Firefox", title: "Firefox：Boards", size: CGSize(width: 1920, height: 1050))
        XCTAssertEqual(WindowFinder.source(for: firefox, screens: screens, windows: sharingWithMainHidden), .window(900))
    }

    // MARK: 選單上顯示現在截的是哪裡

    func testSourceLineSaysWhichPictureIsBeingCaptured() {
        XCTAssertEqual(RecordingStatus.frameSourceLine(follows: true, source: .screen(2)), "🖥 正在截：你分享的螢幕（停止分享會自動切回會議視窗）")
        XCTAssertEqual(RecordingStatus.frameSourceLine(follows: true, source: .window(1)), "正在截：會議視窗（你開始分享螢幕會自動改截螢幕）")
        XCTAssertEqual(RecordingStatus.frameSourceLine(follows: false, source: .screen(2)), "正在截：整個螢幕")
        XCTAssertNil(RecordingStatus.frameSourceLine(follows: false, source: .window(1)))
        XCTAssertNil(RecordingStatus.frameSourceLine(follows: true, source: nil))
    }

    // MARK: 跟一般視窗分得開

    func testScreenTargetNeverEqualsAWindowWithTheSameNumber() {
        let screen = WindowFinder.screenTargets(screens: [builtin], windows: [])[0]
        let window = CaptureTarget(id: 1, app: screen.app, title: screen.title, size: screen.size)
        XCTAssertNotEqual(screen, window)
    }
}
