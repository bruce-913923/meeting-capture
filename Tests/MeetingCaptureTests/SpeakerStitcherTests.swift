import XCTest
@testable import MeetingCapture

/// 分人逐字稿：模型一次只看一個 10 分鐘的音檔，每個檔的說話者都從頭編號。
/// 把同一個人接起來的做法（2026-12-16 用真實會議實測）：
/// 每個檔開頭先放「前面每個人的一小段聲音」，模型給樣本的標籤就是對照表。
final class SpeakerStitcherTests: XCTestCase {
    private func raw(_ s: Double, _ e: Double, _ label: String, _ text: String = "話") -> RawSpeakerSegment {
        RawSpeakerSegment(start: s, end: e, label: label, text: text)
    }
    private func seg(_ s: Double, _ e: Double, _ speaker: Int, _ text: String = "話") -> SpeakerSegment {
        SpeakerSegment(start: s, end: e, speaker: speaker, text: text)
    }

    // MARK: 把模型的臨時標籤換成整場共用的編號

    func testFirstFileNumbersSpeakersInOrderOfFirstSpeaking() {
        let r = SpeakerStitcher.resolve(raw: [raw(0, 3, "S02", "甲"), raw(3, 5, "S01", "乙"), raw(6, 8, "S02", "丙")],
                                        prefix: 0, windows: [], nextID: 1)
        XCTAssertEqual(r.segments, [seg(0, 3, 1, "甲"), seg(3, 5, 2, "乙"), seg(6, 8, 1, "丙")])
        XCTAssertEqual(r.nextID, 3)
    }

    func testLabelsFollowTheVoiceSamplesNotTheModelNumbering() {
        // 這個檔裡模型把 1 號的樣本叫 S02、2 號的樣本叫 S01
        let windows = [AnchorWindow(speaker: 1, start: 0, end: 9), AnchorWindow(speaker: 2, start: 10, end: 19)]
        let r = SpeakerStitcher.resolve(raw: [raw(0.3, 8.9, "S02"), raw(10.5, 18.5, "S01"),
                                              raw(21, 25, "S01", "甲"), raw(26, 30, "S02", "乙")],
                                        prefix: 20, windows: windows, nextID: 3)
        XCTAssertEqual(r.segments, [seg(1, 5, 2, "甲"), seg(6, 10, 1, "乙")], "樣本那一段要拿掉，時間改回以這個檔的開頭為 0")
        XCTAssertEqual(r.nextID, 3, "沒有新的人")
    }

    func testSomeoneWhoFirstSpeaksLaterGetsANewNumber() {
        // 線上會議：提問的人到第二段才第一次開口
        let windows = [AnchorWindow(speaker: 1, start: 0, end: 9), AnchorWindow(speaker: 2, start: 10, end: 19)]
        let r = SpeakerStitcher.resolve(raw: [raw(0.3, 8.9, "S01"), raw(10.5, 18.5, "S02"),
                                              raw(22, 30, "S02", "回答"), raw(109, 120, "S03", "提問")],
                                        prefix: 20, windows: windows, nextID: 3)
        XCTAssertEqual(r.segments, [seg(2, 10, 2, "回答"), seg(89, 100, 3, "提問")])
        XCTAssertEqual(r.nextID, 4)
    }

    func testSentenceAcrossTheSampleBoundaryIsClipped() {
        let windows = [AnchorWindow(speaker: 1, start: 0, end: 19)]
        let r = SpeakerStitcher.resolve(raw: [raw(1, 18, "S01"), raw(19.5, 22, "S01", "跨過去")],
                                        prefix: 20, windows: windows, nextID: 2)
        XCTAssertEqual(r.segments, [seg(0, 2, 1, "跨過去")])
    }

    func testBarelyTouchingASampleIsNotAMatch() {
        // 只碰到樣本不到 1 秒，不能當成同一個人
        let windows = [AnchorWindow(speaker: 1, start: 0, end: 9)]
        let r = SpeakerStitcher.resolve(raw: [raw(0, 8.5, "S01"), raw(8.6, 9.2, "S02"), raw(25, 30, "S02", "新的人")],
                                        prefix: 10, windows: windows, nextID: 2)
        XCTAssertEqual(r.segments.map(\.speaker), [2])
        XCTAssertEqual(r.nextID, 3)
    }

    func testTwoLabelsOnOneSampleBothBecomeThatPerson() {
        // 模型把同一個人的樣本切成兩個標籤：兩個都算他
        let windows = [AnchorWindow(speaker: 1, start: 0, end: 9)]
        let r = SpeakerStitcher.resolve(raw: [raw(0, 4, "S01"), raw(4.5, 9, "S02"), raw(12, 15, "S01"), raw(16, 20, "S02")],
                                        prefix: 10, windows: windows, nextID: 2)
        XCTAssertEqual(r.segments.map(\.speaker), [1, 1])
        XCTAssertEqual(r.nextID, 2)
    }

    func testSameSentenceRepeatedOverAndOverIsMadeUpAndRemoved() {
        // 11/18 那場的電腦聲音整段沒聲音，模型自己編出「語音轉文字」連續 118 次
        var made = [raw(0, 1, "S01", "AI智能的語音轉文字")]
        for i in 0..<20 { made.append(raw(1 + Double(i) * 0.5, 1.5 + Double(i) * 0.5, "S01", "語音轉文字")) }
        made.append(raw(30, 34, "S01", "後面真的有人講話。"))
        let r = SpeakerStitcher.resolve(raw: made, prefix: 0, windows: [], nextID: 1)
        XCTAssertEqual(r.segments.map(\.text), ["AI智能的語音轉文字", "後面真的有人講話。"])
    }

    func testAFewRepeatedAcknowledgementsAreKept() {
        // 真的有人連說幾次「對」不是編的：四次以內照留
        let r = SpeakerStitcher.resolve(raw: [raw(0, 0.5, "S01", "對"), raw(1, 1.5, "S01", "對"), raw(2, 2.5, "S01", "對"), raw(3, 3.5, "S01", "對"),
                                              raw(5, 9, "S02", "好，那就這樣。")], prefix: 0, windows: [], nextID: 1)
        XCTAssertEqual(r.segments.count, 5)
    }

    // MARK: 模型沒轉完就接著跑

    func testHotwordsKeepTermsWithSpacesWhole() {
        // 詞彙表用「、」接起來；用空白切會把「human in the loop」拆成四個詞
        XCTAssertEqual(Speakers.hotwords("PRD、human in the loop、Claude Code、 、AI Board"), ["PRD", "human in the loop", "Claude Code", "AI Board"])
        XCTAssertEqual(Speakers.hotwords(""), [])
    }

    func testResumesFromWhereTheModelStoppedWithoutHotwords() throws {
        // 實測吵雜的 10 分鐘：帶詞彙時模型自己停在 445 秒，後面 155 秒還有人講話
        var calls: [SpeakerRound] = []
        let r = try SpeakerStitcher.transcribe(file: "/m/audio/100000.m4a", earlier: [], nextID: 1, hotwords: ["PRD", "human in the loop"]) { round in
            calls.append(round)
            if calls.count == 1 {
                return SpeakerRoundResult(prefix: 0, windows: [], segments: [raw(0, 200, "S01", "前半段。"), raw(200, 445, "S02", "講到一半。")], duration: 600, lastSound: 598)
            }
            // 第二輪開頭是兩個人的聲音樣本；模型這一輪給的標籤跟第一輪無關
            let w = round.anchors.enumerated().map { AnchorWindow(speaker: $1.speaker, start: Double($0) * 10, end: Double($0) * 10 + 8) }
            return SpeakerRoundResult(prefix: 20, windows: w, segments: [raw(0, 8, "S07", "樣本"), raw(10, 18, "S03", "樣本"),
                                                                       raw(21, 81, "S03", "後面接著講。"), raw(90, 170, "S07", "講完了。")], duration: 155, lastSound: 153)
        }
        XCTAssertEqual(calls.map(\.start), [0, 445])
        XCTAssertEqual(calls[0].hotwords, ["PRD", "human in the loop"])
        XCTAssertEqual(calls[1].hotwords, [], "接著跑不帶詞彙：實測帶詞彙在吵雜處會提早停或卡住重複")
        XCTAssertEqual(calls[1].anchors.map(\.speaker), [1, 2])
        XCTAssertEqual(calls[1].anchors.first?.pieces.first?.file, "/m/audio/100000.m4a", "同一個檔已轉好的部分當聲音樣本")
        XCTAssertEqual(r.rounds, 2)
        XCTAssertEqual(r.segments.map(\.speaker), [1, 2, 2, 1])
        XCTAssertEqual(r.segments.map(\.start), [0, 200, 446, 515])
        XCTAssertEqual(r.segments.last?.end, 595)
    }

    func testRunsOnceWhenTheWholeFileWasCovered() throws {
        var n = 0
        let r = try SpeakerStitcher.transcribe(file: "/m/a.m4a", earlier: [], nextID: 1, hotwords: []) { _ in
            n += 1
            return SpeakerRoundResult(prefix: 0, windows: [], segments: [raw(0, 590, "S01", "講到最後。")], duration: 600, lastSound: 599)
        }
        XCTAssertEqual(n, 1)
        XCTAssertEqual(r.rounds, 1)
    }

    func testQuietTailIsNotRunAgain() throws {
        // 後面沒聲音（例如大家離開了）：模型停在 300 秒是對的
        var n = 0
        _ = try SpeakerStitcher.transcribe(file: "/m/a.m4a", earlier: [], nextID: 1, hotwords: []) { _ in
            n += 1
            return SpeakerRoundResult(prefix: 0, windows: [], segments: [raw(0, 300, "S01", "講完了。")], duration: 600, lastSound: 310)
        }
        XCTAssertEqual(n, 1)
    }

    func testNothingInFirstRoundIsNotRunAgain() throws {
        // 整段只有環境音、模型一句都沒轉：沒有證據有人講話，不一直重跑
        var n = 0
        let r = try SpeakerStitcher.transcribe(file: "/m/a.m4a", earlier: [], nextID: 1, hotwords: []) { _ in
            n += 1
            return SpeakerRoundResult(prefix: 0, windows: [], segments: [], duration: 600, lastSound: 599)
        }
        XCTAssertEqual(n, 1)
        XCTAssertTrue(r.segments.isEmpty)
    }

    func testSkipsAheadOnceWhenResumedRoundGetsNothingThenGivesUp() throws {
        var starts: [Double] = []
        let r = try SpeakerStitcher.transcribe(file: "/m/a.m4a", earlier: [], nextID: 1, hotwords: []) { round in
            starts.append(round.start)
            let left = 600 - round.start
            return SpeakerRoundResult(prefix: 0, windows: [], segments: starts.count == 1 ? [raw(0, 100, "S01", "講到這裡。")] : [], duration: left, lastSound: left - 1)
        }
        XCTAssertEqual(starts, [0, 100, 130], "接著跑沒結果先往後跳 30 秒再試一次，還是沒有就停")
        XCTAssertEqual(r.segments.count, 1)
    }

    func testNeverRunsMoreThanAFewRounds() throws {
        // 每一輪都只轉幾秒就停：有上限，不會無止盡地跑
        var n = 0
        _ = try SpeakerStitcher.transcribe(file: "/m/a.m4a", earlier: [], nextID: 1, hotwords: []) { round in
            n += 1
            return SpeakerRoundResult(prefix: round.anchors.isEmpty ? 0 : 10, windows: [], segments: [raw(round.anchors.isEmpty ? 0 : 10, round.anchors.isEmpty ? 6 : 16, "S01", "只轉了一點。")],
                                      duration: 600 - round.start, lastSound: 599 - round.start)
        }
        XCTAssertEqual(n, SpeakerStitcher.maxRounds)
    }

    func testLaterRoundFailingKeepsWhatWasAlreadyTranscribed() throws {
        struct Boom: Error {}
        var n = 0
        let r = try SpeakerStitcher.transcribe(file: "/m/a.m4a", earlier: [], nextID: 1, hotwords: []) { _ in
            n += 1
            if n > 1 { throw Boom() }
            return SpeakerRoundResult(prefix: 0, windows: [], segments: [raw(0, 100, "S01", "前面有轉到。")], duration: 600, lastSound: 599)
        }
        XCTAssertEqual(r.segments.map(\.text), ["前面有轉到。"])
        XCTAssertThrowsError(try SpeakerStitcher.transcribe(file: "/m/a.m4a", earlier: [], nextID: 1, hotwords: []) { _ in throw Boom() }, "第一輪就失敗要讓外面知道")
    }

    // MARK: 挑每個人的聲音樣本

    func testSampleIsTheLongestSentenceCappedAtTenSeconds() {
        let a = SpeakerStitcher.anchors(previous: [(file: "/m/100000.m4a", segments: [seg(0, 3, 1), seg(10, 16, 1), seg(20, 32, 1)])])
        XCTAssertEqual(a, [SpeakerAnchor(speaker: 1, pieces: [AnchorPiece(file: "/m/100000.m4a", start: 20, end: 30)])])
    }

    func testShortTalkerGetsSeveralSentencesUpToAboutEightSeconds() {
        // 會議室：話最少的那位每句只有兩三秒
        let a = SpeakerStitcher.anchors(previous: [(file: "/m/a.m4a", segments: [seg(40, 43, 2), seg(50, 54, 2), seg(60, 62, 2), seg(70, 71.5, 2)])])
        XCTAssertEqual(a.first?.pieces, [AnchorPiece(file: "/m/a.m4a", start: 50, end: 54),
                                         AnchorPiece(file: "/m/a.m4a", start: 40, end: 43),
                                         AnchorPiece(file: "/m/a.m4a", start: 60, end: 62)])
    }

    func testSampleAvoidsSentencesWhereSomeoneElseIsTalkingToo() {
        let a = SpeakerStitcher.anchors(previous: [(file: "/m/a.m4a", segments: [seg(0, 9, 1), seg(5, 6, 2), seg(20, 25, 1)])])
        XCTAssertEqual(a.first { $0.speaker == 1 }?.pieces, [AnchorPiece(file: "/m/a.m4a", start: 20, end: 25)])
    }

    func testSomeoneWhoOnlySaidAWordHasNoSample() {
        let a = SpeakerStitcher.anchors(previous: [(file: "/m/a.m4a", segments: [seg(0, 5, 1), seg(6, 6.5, 2, "嗯。")])])
        XCTAssertEqual(a.map(\.speaker), [1])
    }

    func testSamplesComeFromAllEarlierFilesInSpeakerOrder() {
        let a = SpeakerStitcher.anchors(previous: [
            (file: "/m/100000.m4a", segments: [seg(0, 4, 1), seg(5, 14, 2)]),
            (file: "/m/101000.m4a", segments: [seg(0, 9, 1), seg(20, 26, 3)]),
        ])
        XCTAssertEqual(a.map(\.speaker), [1, 2, 3])
        XCTAssertEqual(a[0].pieces, [AnchorPiece(file: "/m/101000.m4a", start: 0, end: 9)], "1 號最長的一句在第二個檔")
        XCTAssertEqual(a[2].pieces, [AnchorPiece(file: "/m/101000.m4a", start: 20, end: 26)])
    }

    // MARK: 接成逐字稿

    func testTranscriptLineHasClockSpeakerAndText() {
        let t = SpeakerStitcher.transcript(files: [(clock: 14 * 3600 + 43 * 60 + 40, segments: [
            seg(67, 69, 1, "會議記錄是後面上傳的嗎？"), seg(69.5, 75, 2, "我不知道。"),
        ])], label: "現場")
        XCTAssertEqual(t, "[14:44:47] 現場1：會議記錄是後面上傳的嗎？\n[14:44:49] 現場2：我不知道。\n")
    }

    func testSamePersonContinuingIsOneLine() {
        let t = SpeakerStitcher.transcript(files: [(clock: 0, segments: [
            seg(0, 3, 1, "第一句。"), seg(3.5, 6, 1, "第二句"), seg(6.2, 8, 1, "第三句。"), seg(8, 9, 2, "嗯。"), seg(20, 22, 1, "隔很久。"),
        ])], label: "說話者")
        XCTAssertEqual(t, "[00:00:00] 說話者1：第一句。第二句，第三句。\n[00:00:08] 說話者2：嗯。\n[00:00:20] 說話者1：隔很久。\n")
    }

    func testSamePersonAfterALongPauseStartsANewLine() {
        let t = SpeakerStitcher.transcript(files: [(clock: 0, segments: [seg(0, 3, 1, "前面。"), seg(10, 12, 1, "後面。")])], label: "說話者")
        XCTAssertEqual(t, "[00:00:00] 說話者1：前面。\n[00:00:10] 說話者1：後面。\n")
    }

    func testTranscriptIsInTimeOrderAndSkipsEmptyAndRepeatedText() {
        // 兩人同時講話時，模型給的順序不一定照時間；同一個人連續兩個「嗯。」只留一個
        let t = SpeakerStitcher.transcript(files: [(clock: 0, segments: [
            seg(5, 6, 2, "嗯。"), seg(0, 4, 1, "先講的。"), seg(6.5, 7, 2, "嗯。"), seg(7, 8, 2, "  "),
        ])], label: "說話者")
        XCTAssertEqual(t, "[00:00:00] 說話者1：先講的。\n[00:00:05] 說話者2：嗯。\n")
    }

    func testVoiceThatOnlyEverSaidMmIsLeftOutAndOthersRenumbered() {
        // 12/14 會議室第一段：模型把大家的附和聲歸成一個「人」（35 句、每句不到半秒）。
        // 這種「人」沒有聲音樣本、跨段也認不出來：附和聲略過，其他人照開口順序重新編號，不留跳號
        let t = SpeakerStitcher.transcript(files: [(clock: 0, segments: [
            seg(0, 0.5, 1, "對"), seg(0.2, 0.6, 2, "對"), seg(1, 3, 1, "他們可以知道意思"), seg(4, 20, 3, "所以其實這一段。"),
            seg(20.2, 20.6, 2, "嗯"), seg(30, 36, 4, "我不知道。"), seg(40, 40.4, 2, "嗯。"),
        ])], label: "現場")
        XCTAssertEqual(t, "[00:00:00] 現場1：對，他們可以知道意思\n[00:00:04] 現場2：所以其實這一段。\n[00:00:30] 現場3：我不知道。\n")
    }

    func testRealWordsFromAnUntrackableVoiceAreKeptAsUnknown() {
        let t = SpeakerStitcher.transcript(files: [(clock: 0, segments: [
            seg(0, 5, 1, "要不要先跑一對 N？"), seg(5.2, 6.0, 2, "可以啊"), seg(7, 12, 1, "好，那就這樣。"),
        ])], label: "現場")
        XCTAssertEqual(t, "[00:00:00] 現場1：要不要先跑一對 N？\n[00:00:05] 現場？：可以啊\n[00:00:07] 現場1：好，那就這樣。\n")
    }

    func testTranscriptContinuesAcrossFiles() {
        let t = SpeakerStitcher.transcript(files: [
            (clock: 36000, segments: [seg(590, 599, 1, "上一段的最後。")]),
            (clock: 36600, segments: [seg(4, 8, 2, "下一段的開頭。")]),
        ], label: "說話者")
        XCTAssertEqual(t, "[10:09:50] 說話者1：上一段的最後。\n[10:10:04] 說話者2：下一段的開頭。\n")
    }

    // MARK: 檔案與設定

    private func tempMeeting() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mc-spk-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("mic"), withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    func testResultIsKeptNextToEachAudioFile() {
        XCTAssertEqual(Speakers.cache(URL(fileURLWithPath: "/m/mic/144340.m4a")).path, "/m/mic/144340.spk.json")
    }

    func testPendingListsFilesNotDoneYetInOrder() throws {
        let dir = try tempMeeting()
        let mic = dir.appendingPathComponent("mic")
        for n in ["101000.m4a", "100000.m4a", "102000.m4a"] { try Data().write(to: mic.appendingPathComponent(n)) }
        try Speakers.save([seg(0, 3, 1)], for: mic.appendingPathComponent("100000.m4a"))
        XCTAssertEqual(Speakers.pending(dir: dir).map(\.lastPathComponent), ["101000.m4a", "102000.m4a"])
        Speakers.clear(dir: dir)
        XCTAssertEqual(Speakers.pending(dir: dir).count, 3, "重新轉文字時要連分人的結果一起清掉")
    }

    func testAssembleWritesSpeakerTranscriptPerTrack() throws {
        let dir = try tempMeeting()
        let mic = dir.appendingPathComponent("mic")
        for n in ["144340.m4a", "145340.m4a"] { try Data().write(to: mic.appendingPathComponent(n)) }
        try Speakers.save([seg(0, 4, 1, "第一段。")], for: mic.appendingPathComponent("144340.m4a"))
        try Speakers.save([seg(2, 5, 2, "第二段。")], for: mic.appendingPathComponent("145340.m4a"))
        Speakers.assemble(dir: dir, settings: Settings())
        let text = try String(contentsOf: dir.appendingPathComponent("transcript-mic-speakers.txt"), encoding: .utf8)
        XCTAssertEqual(text, "[14:43:40] 現場1：第一段。\n[14:53:42] 現場2：第二段。\n")
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("transcript-speakers.txt").path), "沒有電腦聲音那一路就不產生")
    }

    func testAssembleAppliesGlossary() throws {
        let dir = try tempMeeting()
        let f = dir.appendingPathComponent("mic/100000.m4a")
        try Data().write(to: f)
        try Speakers.save([seg(0, 4, 1, "我是曉明。")], for: f)
        var s = Settings(); s.glossary = "曉明 > 曉銘"
        Speakers.assemble(dir: dir, settings: s)
        XCTAssertEqual(try String(contentsOf: dir.appendingPathComponent("transcript-mic-speakers.txt"), encoding: .utf8), "[10:00:00] 現場1：我是曉銘。\n")
    }

    func testNothingIsWrittenWhenNoFileWasProcessed() throws {
        let dir = try tempMeeting()
        try Data().write(to: dir.appendingPathComponent("mic/100000.m4a"))
        Speakers.assemble(dir: dir, settings: Settings())
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("transcript-mic-speakers.txt").path))
    }

    func testSilentTrackLeavesNoSpeakerTranscript() throws {
        // 整段沒聲音的那一路：處理過了但沒有任何一句話，不能留一個空檔讓整理視窗顯示「有分人逐字稿」
        let dir = try tempMeeting()
        let f = dir.appendingPathComponent("mic/100000.m4a")
        try Data().write(to: f)
        try Speakers.save([], for: f)
        Speakers.assemble(dir: dir, settings: Settings())
        XCTAssertFalse(Speakers.hasTranscript(dir: dir))
        XCTAssertTrue(Speakers.pending(dir: dir).isEmpty, "處理過的檔不用再跑一次")
    }

    func testOldSettingsFileGetsSpeakerDefaults() throws {
        let s = try JSONDecoder().decode(Settings.self, from: Data(#"{"engine":"qwen3","pythonPath":"/p/python"}"#.utf8))
        XCTAssertTrue(s.speakerLabels)
        XCTAssertEqual(s.speakerModel, "kuotient/MOSS-Transcribe-Diarize-MLX-8bit")
        XCTAssertTrue(Speakers.enabled(s))
    }

    func testSpeakerLabelsNeedPythonAndCanBeTurnedOff() {
        var s = Settings()
        s.pythonPath = ""
        XCTAssertFalse(Speakers.enabled(s), "沒有 Python 環境就不做")
        s.pythonPath = "/p/python"; s.speakerLabels = false
        XCTAssertFalse(Speakers.enabled(s))
    }

    func testFilesDescriptionMentionsSpeakerTranscriptOnlyWhenItExists() throws {
        let dir = try tempMeeting()
        XCTAssertEqual(Speakers.promptNote(dir: dir), "")
        try "x".write(to: dir.appendingPathComponent("transcript-mic-speakers.txt"), atomically: true, encoding: .utf8)
        let note = Speakers.promptNote(dir: dir)
        XCTAssertTrue(note.contains("transcript-mic-speakers.txt"))
        XCTAssertFalse(note.contains("transcript-speakers.txt（"), "沒有的檔不要提")
    }
}
