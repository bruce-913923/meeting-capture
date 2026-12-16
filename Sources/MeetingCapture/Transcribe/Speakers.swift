import Foundation

/// 一句話：誰、什麼時候、說了什麼。時間以這個音檔的開頭為 0；speaker 是整場會議共用的編號（從 1 起）
struct SpeakerSegment: Codable, Equatable {
    var start: Double
    var end: Double
    var speaker: Int
    var text: String
}

/// 模型對單一音檔的原始輸出：label 是那一次辨識的臨時標籤（S01、S02…），每個檔都從頭編
struct RawSpeakerSegment: Codable, Equatable {
    var start: Double
    var end: Double
    var label: String
    var text: String
}

/// 聲音樣本：某個人在前面某個音檔裡的一小段
struct AnchorPiece: Codable, Equatable {
    var file: String
    var start: Double
    var end: Double
}

struct SpeakerAnchor: Codable, Equatable {
    var speaker: Int
    var pieces: [AnchorPiece]
}

/// 某個人的樣本放在「樣本＋這個音檔」的哪一段（秒）
struct AnchorWindow: Codable, Equatable {
    var speaker: Int
    var start: Double
    var end: Double
}

/// 模型一次只看一個音檔，每個檔的說話者都從頭編號；這裡負責把不同檔的同一個人接起來。
/// 做法（2026-12-16 用真實會議實測，跟整場一次跑的結果 99.8% 以上一致）：
/// 每個檔開頭先放「前面每個人約 8 秒的聲音」，模型給樣本的標籤就是對照表。
/// 試過「每段往前重疊一分鐘」：話少的人在重疊那一分鐘沒開口，就會被當成新的人，所以不用。
enum SpeakerStitcher {
    /// 每個人的樣本要湊到幾秒、單句最多取幾秒、最多幾句
    static let sampleSeconds = 8.0, pieceSeconds = 10.0, maxPieces = 4
    /// 樣本至少要被標到幾秒才算認出來
    static let matchSeconds = 1.0
    /// 一句話至少要幾秒才能當聲音樣本
    static let minSample = 1.0

    private static func overlap(_ a0: Double, _ a1: Double, _ b0: Double, _ b1: Double) -> Double {
        max(0, min(a1, b1) - max(a0, b0))
    }

    /// 從前面的音檔替每個人挑聲音樣本：沒跟別人重疊、最長的幾句。只講過一兩個字的人沒有樣本
    static func anchors(previous: [(file: String, segments: [SpeakerSegment])]) -> [SpeakerAnchor] {
        var order: [Int] = []
        for f in previous {
            for s in f.segments.sorted(by: { $0.start < $1.start }) where !order.contains(s.speaker) { order.append(s.speaker) }
        }
        return order.compactMap { who in
            var mine: [(piece: AnchorPiece, clean: Bool, index: Int)] = []
            for (i, f) in previous.enumerated() {
                for s in f.segments where s.speaker == who && s.end - s.start >= minSample {
                    let clean = !f.segments.contains { $0.speaker != who && overlap(s.start, s.end, $0.start, $0.end) >= 0.05 }
                    mine.append((AnchorPiece(file: f.file, start: s.start, end: min(s.end, s.start + pieceSeconds)), clean, i))
                }
            }
            let pool = mine.contains { $0.clean } ? mine.filter(\.clean) : mine
            let sorted = pool.sorted {
                let a = $0.piece.end - $0.piece.start, b = $1.piece.end - $1.piece.start
                return a != b ? a > b : ($0.index != $1.index ? $0.index < $1.index : $0.piece.start < $1.piece.start)
            }
            var pieces: [AnchorPiece] = [], total = 0.0
            for c in sorted {
                pieces.append(c.piece); total += c.piece.end - c.piece.start
                if total >= sampleSeconds || pieces.count >= maxPieces { break }
            }
            return pieces.isEmpty ? nil : SpeakerAnchor(speaker: who, pieces: pieces)
        }
    }

    /// 把模型這個檔的臨時標籤換成整場共用的編號，並拿掉開頭的樣本。
    /// 標在某個樣本上的標籤＝那個人；樣本以外才出現的標籤＝新的人
    static func resolve(raw: [RawSpeakerSegment], prefix: Double, windows: [AnchorWindow],
                        nextID: Int) -> (segments: [SpeakerSegment], nextID: Int) {
        var map: [String: Int] = [:]
        for label in Set(raw.map(\.label)) {
            var best: (who: Int, seconds: Double)?
            for w in windows {
                let sec = raw.filter { $0.label == label }.reduce(0) { $0 + overlap($1.start, $1.end, w.start, w.end) }
                if sec > (best?.seconds ?? 0) { best = (w.speaker, sec) }
            }
            if let best, best.seconds >= matchSeconds { map[label] = best.who }
        }
        var next = nextID
        let body = dropLoops(raw.filter { $0.end > prefix + 0.05 }.sorted { $0.start < $1.start })
        for s in body where map[s.label] == nil { map[s.label] = next; next += 1 }
        let out = body.map {
            SpeakerSegment(start: max($0.start, prefix) - prefix, end: $0.end - prefix, speaker: map[$0.label] ?? 0, text: $0.text)
        }
        return (out, next)
    }

    /// 沒聲音或只有雜音時，模型會自己編一句話然後一直重複（實測整段無聲的音檔：同一句連續 118 次）。
    /// 同一個標籤連續 5 句以上一模一樣就整串拿掉；真的有人連說幾次「對」不會到這個次數
    static let loopRun = 5
    static func dropLoops(_ segs: [RawSpeakerSegment]) -> [RawSpeakerSegment] {
        var out: [RawSpeakerSegment] = [], i = 0
        while i < segs.count {
            var j = i + 1
            while j < segs.count, segs[j].label == segs[i].label, segs[j].text == segs[i].text { j += 1 }
            if j - i < loopRun { out.append(contentsOf: segs[i..<j]) }
            i = j
        }
        return out
    }

    /// 接成逐字稿：每行「[時:分:秒] 說話者1：文字」。同一個人接著講（停頓 2 秒內）併成一行。
    /// 整場都沒說過一句 1 秒以上的話的「人」不編號：他沒有聲音樣本、跨段認不出來，
    /// 實測多半是模型把大家的附和聲（嗯、對）歸成一堆。附和聲略過，有內容的話標成「？」。
    /// 其他人依第一次開口的先後重新編號，逐字稿上不留跳號
    static func transcript(files: [(clock: Int, segments: [SpeakerSegment])], label: String) -> String {
        struct Line { var at: Double; var end: Double; var who: String; var text: String; var last: String }
        let all = files.flatMap { f in
            f.segments.map { (at: Double(f.clock) + $0.start, end: Double(f.clock) + $0.end, seg: $0) }
        }.sorted { $0.at < $1.at }
        let trackable = Set(all.filter { $0.seg.end - $0.seg.start >= minSample }.map(\.seg.speaker))
        var number: [Int: Int] = [:]
        for s in all where trackable.contains(s.seg.speaker) && number[s.seg.speaker] == nil { number[s.seg.speaker] = number.count + 1 }

        var lines: [Line] = []
        for s in all {
            let text = s.seg.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let who: String
            if let n = number[s.seg.speaker] { who = "\(label)\(n)" }
            else if text.filter({ $0.isLetter || $0.isNumber }).count > 2 { who = "\(label)？" }
            else { continue }
            if var cur = lines.last, cur.who == who, s.at - cur.end <= 2.0, cur.text.count < 300 {
                if cur.last != text {   // 同一個人連續兩個「嗯。」只留一個
                    let joiner = cur.text.last.map { "。！？!?，,、；;：:…".contains($0) } == true ? "" : "，"
                    cur.text += joiner + text; cur.last = text
                }
                cur.end = max(cur.end, s.end)
                lines[lines.count - 1] = cur
            } else {
                lines.append(Line(at: s.at, end: s.end, who: who, text: text, last: text))
            }
        }
        return lines.map { "[\(Clock.add(0, $0.at))] \($0.who)：\($0.text)\n" }.joined()
    }
}

/// 分人逐字稿：逐檔交給 MOSS-Transcribe-Diarize（同時轉文字、分人、標時間），結果存在音檔旁邊的 .spk.json，
/// 最後接成 transcript-speakers.txt（電腦聲音）與 transcript-mic-speakers.txt（麥克風）。
/// 原本的 transcript.txt 照舊由轉文字引擎產生，兩份並存。
enum Speakers {
    /// 兩路聲音各自分人、各自編號；麥克風那一路叫「現場」，才不會跟線上的人混在一起
    static let tracks = [(sub: "audio", out: "transcript-speakers.txt", label: "說話者"),
                         (sub: "mic", out: "transcript-mic-speakers.txt", label: "現場")]

    static func enabled(_ s: Settings) -> Bool {
        s.speakerLabels && !s.pythonPath.isEmpty && !s.speakerModel.trimmingCharacters(in: .whitespaces).isEmpty
    }

    static func cache(_ file: URL) -> URL { file.deletingPathExtension().appendingPathExtension("spk.json") }

    static func load(_ file: URL) -> [SpeakerSegment]? {
        guard let d = try? Data(contentsOf: cache(file)) else { return nil }
        return try? JSONDecoder().decode([SpeakerSegment].self, from: d)
    }

    static func save(_ segments: [SpeakerSegment], for file: URL) throws {
        try JSONEncoder().encode(segments).write(to: cache(file), options: .atomic)
    }

    /// 還沒處理的音檔（依時間）。同一路要照順序處理：後面的檔要用前面的人當樣本
    static func pending(dir: URL) -> [URL] {
        tracks.flatMap { t in
            Transcriber.segments(dir.appendingPathComponent(t.sub)).filter { !FileManager.default.fileExists(atPath: cache($0).path) }
        }
    }

    static func clear(dir: URL) {
        for t in tracks {
            for f in Transcriber.segments(dir.appendingPathComponent(t.sub)) { try? FileManager.default.removeItem(at: cache(f)) }
            try? FileManager.default.removeItem(at: dir.appendingPathComponent(t.out))
        }
    }

    /// 處理一個音檔。失敗回傳原因（不丟錯：分人失敗不能擋住原本的逐字稿與整理）
    @discardableResult
    static func process(file: URL, settings: Settings) async -> String? {
        if FileManager.default.fileExists(atPath: cache(file).path) { return nil }
        let earlier = Transcriber.segments(file.deletingLastPathComponent())
            .filter { $0.lastPathComponent < file.lastPathComponent }
            .compactMap { f in load(f).map { (file: f.path, segments: $0) } }
        let anchors = SpeakerStitcher.anchors(previous: earlier)
        // 新的人的編號接在這一路「所有」已處理的檔後面：前面有一段失敗後補做時，才不會跟後面的檔撞號
        let used = Transcriber.segments(file.deletingLastPathComponent()).compactMap { load($0) }.flatMap { $0 }.map(\.speaker)
        let nextID = (used.max() ?? 0) + 1

        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("mc-spk-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        do {
            try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
            let job = tmp.appendingPathComponent("job.json"), out = tmp.appendingPathComponent("out.json")
            try JSONEncoder().encode(Job(audio: file.path, anchors: anchors, work: tmp.path)).write(to: job)
            let script = Resources.write(name: "diarize.py", content: Resources.diarizePy)
            var env = Shell.loginEnv
            env["PYTHONNOUSERSITE"] = "1"
            let hint = Glossary(settings.glossary).asrHint(root: settings.outputRoot)
            let r = Shell.run(settings.pythonPath, ["-I", script.path, "--model", settings.speakerModel, "--hint", hint,
                                                    "--job", job.path, "--out", out.path], env: env)
            guard r.code == 0 else { return String(r.err.suffix(600)) }
            let result = try JSONDecoder().decode(Output.self, from: Data(contentsOf: out))
            let resolved = SpeakerStitcher.resolve(raw: result.segments, prefix: result.prefix, windows: result.windows, nextID: nextID)
            try save(resolved.segments, for: file)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// 把逐檔結果接成分人逐字稿；一個檔都沒處理成功的那一路不產生檔案
    static func assemble(dir: URL, settings: Settings) {
        for t in tracks {
            let files = Transcriber.segments(dir.appendingPathComponent(t.sub))
                .compactMap { f in load(f).map { (clock: Clock.from(fileName: f.lastPathComponent), segments: $0) } }
            let out = dir.appendingPathComponent(t.out)
            let text = SpeakerStitcher.transcript(files: files, label: t.label)
            guard !text.isEmpty else { try? FileManager.default.removeItem(at: out); continue }
            try? text.write(to: out, atomically: true, encoding: .utf8)
            Glossary(settings.glossary).fix(file: out)
        }
    }

    static func hasTranscript(dir: URL) -> Bool {
        tracks.contains { FileManager.default.fileExists(atPath: dir.appendingPathComponent($0.out).path) }
    }

    /// 給 AI 的檔案說明：有分人逐字稿才提
    static func promptNote(dir: URL) -> String {
        let fm = FileManager.default
        let have = [("transcript-speakers.txt", "電腦播出的聲音"), ("transcript-mic-speakers.txt", "麥克風")]
            .filter { fm.fileExists(atPath: dir.appendingPathComponent($0.0).path) }
        guard !have.isEmpty else { return "" }
        let names = have.map { "\($0.0)（\($0.1)）" }.joined(separator: "、")
        return "另有分人逐字稿 \(names)：每行「[時:分:秒] 說話者1：文字」，由另一個模型同時轉文字並分出誰講的。"
            + "要分辨不同人的意見時以分人逐字稿為主，字句有出入時跟原本的 transcript 對照。"
            + "編號是自動分的，同一個檔裡同一個編號是同一個人；「說話者」是電腦播出的聲音裡的人，「現場」是麥克風收到的人，兩邊各自編號。"
            + "從自我介紹、互相稱呼或會議說明判斷得出是誰就寫名字，判斷不出來就寫「與會者 A」這類代稱，不要猜名字。"
    }

    private struct Job: Encodable {
        var audio: String
        var anchors: [SpeakerAnchor]
        var work: String
    }

    private struct Output: Decodable {
        var prefix: Double
        var windows: [AnchorWindow]
        var segments: [RawSpeakerSegment]
    }
}
