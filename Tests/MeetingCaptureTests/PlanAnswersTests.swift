import XCTest
@testable import MeetingCapture

/// 整理視窗的確認頁：把使用者的回答、自己填的內容、補充或修正組成交給 AI 執行的答案。
final class PlanAnswersTests: XCTestCase {
    private func opt(_ value: String, _ label: String, _ rec: Bool = false) -> PlanResponse.Option {
        PlanResponse.Option(value: value, label: label, recommended: rec)
    }
    private func question(_ id: String, _ type: String, _ label: String, _ options: [PlanResponse.Option]? = nil) -> PlanResponse.Question {
        PlanResponse.Question(id: id, type: type, label: label, help: nil, options: options, defaultValue: nil)
    }
    private let titleQuestion = PlanResponse.Question(
        id: "title", type: "single", label: "Notion 頁面標題要用哪個？", help: nil,
        options: [PlanResponse.Option(value: "讀書會分享 3：怎麼信任 AI 寫的程式", label: "讀書會分享 3：怎麼信任 AI 寫的程式", recommended: true),
                  PlanResponse.Option(value: "custom", label: "我自己填", recommended: false)],
        defaultValue: nil)

    // MARK: 「我自己填」這種選項

    func testFreeInputOptionsAreRecognized() {
        XCTAssertTrue(opt("custom", "我自己填").isFreeInput)
        XCTAssertTrue(opt("other", "其他").isFreeInput)
        XCTAssertTrue(opt("x", "自行輸入標題").isFreeInput)
        XCTAssertFalse(opt("讀書會分享 3：怎麼信任 AI 寫的程式", "讀書會分享 3：怎麼信任 AI 寫的程式").isFreeInput)
        XCTAssertFalse(opt("tech", "技術會議").isFreeInput)
    }

    func testTypedTextReplacesTheFreeInputChoice() {
        let plan = PlanResponse(summary: "", questions: [titleQuestion])
        let all = PlanAnswers.collect(plan: plan, answers: ["title": "custom"], multi: [:],
                                      typed: ["title": "  倒金字塔：信任 AI 程式的三層  "], correction: "")
        XCTAssertEqual(all["Notion 頁面標題要用哪個？（title）"], "倒金字塔：信任 AI 程式的三層")
    }

    func testFreeInputLeftEmptyTellsAIToUseItsRecommendation() {
        let plan = PlanResponse(summary: "", questions: [titleQuestion])
        let all = PlanAnswers.collect(plan: plan, answers: ["title": "custom"], multi: [:], typed: [:], correction: "")
        XCTAssertEqual(all["Notion 頁面標題要用哪個？（title）"], PlanAnswers.emptyFreeInput)
    }

    func testTypedTextIsIgnoredWhenARegularOptionIsChosen() {
        let plan = PlanResponse(summary: "", questions: [titleQuestion])
        let all = PlanAnswers.collect(plan: plan, answers: ["title": "讀書會分享 3：怎麼信任 AI 寫的程式"], multi: [:],
                                      typed: ["title": "打到一半又改選推薦的"], correction: "")
        XCTAssertEqual(all["Notion 頁面標題要用哪個？（title）"], "讀書會分享 3：怎麼信任 AI 寫的程式")
    }

    // MARK: 補充或修正

    func testCorrectionIsAddedOnlyWhenWritten() {
        let plan = PlanResponse(summary: "", questions: [titleQuestion])
        let with = PlanAnswers.collect(plan: plan, answers: ["title": "讀書會分享 3：怎麼信任 AI 寫的程式"], multi: [:], typed: [:],
                                       correction: " 挑 5～8 張簡報截圖上傳到 Notion 頁面 \n")
        XCTAssertEqual(with[PlanAnswers.correctionLabel], "挑 5～8 張簡報截圖上傳到 Notion 頁面")
        let without = PlanAnswers.collect(plan: plan, answers: ["title": "讀書會分享 3：怎麼信任 AI 寫的程式"], multi: [:], typed: [:],
                                          correction: "  \n ")
        XCTAssertNil(without[PlanAnswers.correctionLabel])
        XCTAssertEqual(without.count, 1)
    }

    func testOtherAnswerTypesKeepTheirFormat() {
        let plan = PlanResponse(summary: "", questions: [
            question("db", "single", "放到哪個資料庫？", [opt("meet", "技術會議", true), opt("log", "工作紀錄")]),
            question("parts", "multi", "要哪些段落？", [opt("todo", "待辦"), opt("decision", "決議"), opt("risk", "風險")]),
            question("kind", "confirm", "類型設成讀書會？"),
            question("date", "text", "日期"),
        ])
        let all = PlanAnswers.collect(plan: plan, answers: ["db": "meet", "kind": "是", "date": "2026-12-17"],
                                      multi: ["parts": ["todo", "decision"]], typed: [:], correction: "")
        XCTAssertEqual(all["放到哪個資料庫？（db）"], "meet")
        XCTAssertEqual(all["要哪些段落？（parts）"], "decision、todo")
        XCTAssertEqual(all["類型設成讀書會？（kind）"], "是")
        XCTAssertEqual(all["日期（date）"], "2026-12-17")
    }

    // MARK: 重新規劃時帶上補充或修正

    private let skill = SkillInfo(id: "builtin", name: "內建", description: "", source: "內建")
    private let dir = URL(fileURLWithPath: "/tmp/meeting-capture-plan-test")

    func testPlanPromptCarriesTheCorrection() {
        let p = AIRunner.planPrompt(dir: dir, skill: skill, context: RunContext(title: "讀書會"),
                                    correction: "挑 5～8 張簡報截圖上傳到 Notion 頁面")
        XCTAssertTrue(p.contains("挑 5～8 張簡報截圖上傳到 Notion 頁面"))
        XCTAssertTrue(p.contains(PlanAnswers.correctionHeading))
    }

    func testPlanPromptWithoutCorrectionHasNoCorrectionBlock() {
        let p = AIRunner.planPrompt(dir: dir, skill: skill, context: RunContext(title: "讀書會"), correction: " \n")
        XCTAssertFalse(p.contains(PlanAnswers.correctionHeading))
    }

    func testPlanPromptAsksForATextQuestionInsteadOfAFreeInputOption() {
        let p = AIRunner.planPrompt(dir: dir, skill: skill, context: RunContext(title: "讀書會"), correction: "")
        XCTAssertTrue(p.contains("不要在 single 題放「我自己填」"))
    }

    // MARK: 說明文字

    func testSummaryShowsBoldWithoutAsterisksAndKeepsLineBreaks() {
        let a = FinishView.markdown("成品安排如下：\n- **附圖**：挑 5～8 張上傳")
        let plain = String(a.characters)
        XCTAssertEqual(plain, "成品安排如下：\n- 附圖：挑 5～8 張上傳")
        XCTAssertTrue(a.runs.contains { $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true })
    }
}
