import Foundation

extension PlanResponse.Option {
    /// AI 有時會在 single 題放「我自己填」「其他」這種選項，選了要讓使用者自己輸入
    var isFreeInput: Bool {
        let v = value.trimmingCharacters(in: .whitespaces).lowercased()
        if ["custom", "other", "others", "自訂", "其他", "自己填"].contains(v) { return true }
        let l = label.trimmingCharacters(in: .whitespaces)
        return l == "其他" || ["自己填", "自行填", "自行輸入", "自己輸入", "自訂"].contains { l.contains($0) }
    }
}

/// 確認頁的回答組成交給 AI 執行的答案。
/// AI 在說明裡自己決定的事（例如「截圖不上傳」）沒有題目可以改，所以確認頁另有一格「補充或修正」，
/// 重新規劃與執行都會帶上，跟整理方式的預設衝突時以它為準。
enum PlanAnswers {
    static let correctionLabel = "補充或修正（使用者看完規劃後寫的；跟上面的安排或整理方式的預設衝突時，以這段為準）"
    static let correctionHeading = "使用者看完上一次規劃後寫的補充或修正"
    static let emptyFreeInput = "（選了自己填但沒有填內容，用你推薦的）"

    static func collect(plan: PlanResponse, answers: [String: String], multi: [String: Set<String>],
                        typed: [String: String], correction: String) -> [String: String] {
        var all: [String: String] = [:]
        for q in plan.questions {
            var v: String
            if q.type == "multi" {
                v = multi[q.id, default: []].sorted().joined(separator: "、")
            } else {
                v = answers[q.id] ?? ""
                if q.type == "single", let o = q.options?.first(where: { $0.value == v }), o.isFreeInput {
                    let t = (typed[q.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    v = t.isEmpty ? emptyFreeInput : t
                }
            }
            all["\(q.label)（\(q.id)）"] = v
        }
        let c = correction.trimmingCharacters(in: .whitespacesAndNewlines)
        if !c.isEmpty { all[correctionLabel] = c }
        return all
    }

    /// 重新規劃時附在規劃提示後面的一段；沒寫就不加
    static func planBlock(_ correction: String) -> String {
        let c = correction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !c.isEmpty else { return "" }
        return "\(correctionHeading)（優先於整理方式的預設；照它調整安排與題目，summary 要寫調整後的安排）：\n\(c)"
    }
}
