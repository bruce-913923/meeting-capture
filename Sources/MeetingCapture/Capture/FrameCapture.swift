import Foundation
import ScreenCaptureKit
import Vision
import ImageIO
import UniformTypeIdentifiers

/// 處理一張會議畫面：換頁時存整個畫面原圖與切出的簡報區，並 OCR 字幕（簡報區以外的文字）。
/// 即時擷取與錄影匯入共用；time 是要寫進紀錄的時間（即時＝時鐘，錄影＝影片內時間）。
final class FrameProcessor {
    struct SlideEntry: Codable {
        let index: Int
        let time: String
        let frame: String
        let slide: String?
        let note: String?
    }

    private let dir: URL
    private var lastSig: [UInt8] = []          // 上一張整個畫面的簽章
    private var lastSlideSig: [UInt8]? = nil   // 上一張簡報區的簽章（沒切出來是 nil）
    private var prevSig: [UInt8]? = nil        // 4 秒前那張（不論有沒有存）
    private var prevSlideSig: [UInt8]? = nil
    private var entries: [SlideEntry] = []
    private var seenLines: [String] = []
    private var seenSet = Set<String>()
    private let captions: FileHandle?
    private(set) var slideCount = 0

    init(dir: URL) {
        self.dir = dir
        for sub in ["frames", "slides"] {
            try? FileManager.default.createDirectory(at: dir.appendingPathComponent(sub), withIntermediateDirectories: true)
        }
        let capURL = dir.appendingPathComponent("captions.txt")
        FileManager.default.createFile(atPath: capURL.path, contents: nil)
        captions = try? FileHandle(forWritingTo: capURL)
    }

    func process(_ image: CGImage, time ts: String) {
        let det = SlideDetector.detect(image)
        let slideImage = det.rect.flatMap { image.cropping(to: $0) }
        // 簡報區有切出來就比簡報區（不受參與者列、計時器影響）；這張或對照的那張沒切出來就改比整個畫面，
        // 不然「切出的區塊」跟「整個畫面」互比一定差很多，同一頁會被重複存好幾次
        let fullSig = SlideDetector.signature(image)
        let slideSig = slideImage.map(SlideDetector.signature)
        func differs(from ref: (full: [UInt8], slide: [UInt8]?), meanThreshold: Double = 6, cellFraction: Double = 0.04) -> Bool {
            if let s = slideSig, let r = ref.slide {
                return SlideDetector.changed(r, s, meanThreshold: meanThreshold, cellFraction: cellFraction)
            }
            return SlideDetector.changed(ref.full, fullSig, meanThreshold: meanThreshold, cellFraction: cellFraction)
        }
        let saved = (full: lastSig, slide: lastSlideSig)
        // 換頁＝跟上一張存下的差很多（慢慢累積的變化），或跟 4 秒前那張差很多（翻頁是一下子變的；
        // 下一頁剛好跟這頁開頭很像時，只跟存下的比會被當成同一頁）
        let isNew = differs(from: saved) || (prevSig.map { differs(from: (full: $0, slide: prevSlideSig)) } ?? false)
        prevSig = fullSig
        prevSlideSig = slideSig

        if isNew {
            saveLatestOfCurrentPage()
            lastSig = fullSig
            lastSlideSig = slideSig
            slideCount += 1
            let n = String(format: "%03d", slideCount)
            let stamp = ts.replacingOccurrences(of: ":", with: "")
            let framePath = "frames/\(n)_\(stamp).jpg"
            FrameCapture.saveJPEG(image, to: dir.appendingPathComponent(framePath))
            var slidePath: String? = nil
            if let s = slideImage {
                slidePath = "slides/\(n)_\(stamp).jpg"
                FrameCapture.saveJPEG(s, to: dir.appendingPathComponent(slidePath!))
            }
            entries.append(SlideEntry(index: slideCount, time: ts, frame: framePath, slide: slidePath,
                                      note: slideImage == nil ? det.reason + "，只存整個畫面" : nil))
            currentPage = (framePath, slidePath)
            writeIndex()
            appendCaption("[\(ts)] <<畫面 \(n)>>")
        } else {
            // 跟存下的那張有一點點不同才記；又變回原樣就不用換
            latest = differs(from: saved, meanThreshold: 1, cellFraction: 0.002) ? (image, slideImage) : nil
        }
        ocrCaptions(image, excluding: det.rect, time: ts)
    }

    /// 簡報常有「逐步出現」的動畫：換頁當下存到的只有前幾個元素，後面加上的差異不到換頁門檻，舊版就一直沒存到完整那張。
    /// 所以同一頁裡記住最新的樣子，換到下一頁（或結束）時把這一頁存的圖換成最完整的那張；檔名與時間不變。
    private var currentPage: (frame: String, slide: String?)? = nil
    private var latest: (image: CGImage, slide: CGImage?)? = nil

    private func saveLatestOfCurrentPage() {
        defer { latest = nil }
        guard let l = latest, let page = currentPage else { return }
        FrameCapture.saveJPEG(l.image, to: dir.appendingPathComponent(page.frame))
        if let path = page.slide, let s = l.slide { FrameCapture.saveJPEG(s, to: dir.appendingPathComponent(path)) }
    }

    func finish() {
        saveLatestOfCurrentPage()
        try? captions?.close()
        writeIndex()
    }

    /// 字幕位置會隨版面變，所以 OCR 整個畫面（簡報區塗黑），去重後依時間記下。
    private func ocrCaptions(_ image: CGImage, excluding rect: CGRect?, time: String) {
        var source = image
        if let r = rect, let masked = FrameCapture.masked(image, rect: r) { source = masked }
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = .accurate
        req.recognitionLanguages = ["zh-Hant", "en-US"]
        req.usesLanguageCorrection = true
        try? VNImageRequestHandler(cgImage: source, options: [:]).perform([req])
        let lines = (req.results ?? [])
            .sorted { $0.boundingBox.minY > $1.boundingBox.minY }
            .compactMap { $0.topCandidates(1).first?.string.trimmingCharacters(in: .whitespaces) }
            .filter { $0.count >= 4 }
        // 最後兩行常是還在變動的字幕，先不記
        for line in lines.dropLast(2) where !seenSet.contains(line) {
            seenSet.insert(line); seenLines.append(line)
            if seenLines.count > 600 { seenSet.remove(seenLines.removeFirst()) }
            appendCaption("[\(time)] \(line)")
        }
    }

    private func appendCaption(_ s: String) {
        captions?.write((s + "\n").data(using: .utf8)!)
    }

    private func writeIndex() {
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
        if let d = try? enc.encode(entries) { try? d.write(to: dir.appendingPathComponent("slides/index.json")) }
    }
}

/// 定時截會議視窗，交給 FrameProcessor 處理。
final class FrameCapture {
    private let target: CaptureTarget
    private let interval: TimeInterval
    private let processor: FrameProcessor
    private var task: Task<Void, Never>?
    var slideCount: Int { processor.slideCount }
    var onError: ((String) -> Void)?
    /// 最近一次截的是哪裡（還沒截到是 nil）
    private(set) var source: FrameSource?
    var followsSharing: Bool { target.followsSharing }

    init(dir: URL, target: CaptureTarget, interval: TimeInterval = 4) {
        self.target = target; self.interval = interval
        processor = FrameProcessor(dir: dir)
    }

    func start() {
        task = Task.detached(priority: .utility) { [weak self] in
            var failures = 0
            while let self, !Task.isCancelled {
                do {
                    try await self.tick()
                    failures = 0
                } catch {
                    failures += 1
                    if failures == 3 { self.onError?("截圖失敗：\(error.localizedDescription)") }
                }
                try? await Task.sleep(nanoseconds: UInt64(self.interval * 1_000_000_000))
            }
        }
    }

    func stop() {
        task?.cancel(); task = nil
        processor.finish()
    }

    private func tick() async throws {
        let src = WindowFinder.currentSource(for: target)
        switch src {
        case .screen(let id): try await captureScreen(id)
        case .window(let id): try await captureWindow(id)
        }
        source = src
    }

    private func captureWindow(_ id: CGWindowID) async throws {
        guard let win = try await WindowFinder.scWindow(id: id) else { throw CaptureError.noWindow }
        let filter = SCContentFilter(desktopIndependentWindow: win)
        let cfg = SCStreamConfiguration()
        let scale = CGFloat(filter.pointPixelScale)
        cfg.width = Int(win.frame.width * scale)
        cfg.height = Int(win.frame.height * scale)
        cfg.showsCursor = false
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
        processor.process(image, time: Self.clock())
    }

    /// 截整個螢幕（自己分享螢幕時）：本 app 的視窗（會議助手面板）和會議軟體蓋在上面的浮層（分享紅框、控制列）不截進去
    private func captureScreen(_ id: CGDirectDisplayID) async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == id }) else { throw CaptureError.noDisplay }
        let me = Bundle.main.bundleIdentifier
        let skip = content.windows.filter { w in
            guard let app = w.owningApplication else { return false }
            if app.bundleIdentifier == me { return true }
            return w.windowLayer > 0 && WindowFinder.appKeywords.contains { app.applicationName.localizedCaseInsensitiveContains($0) }
        }
        let filter = SCContentFilter(display: display, excludingWindows: skip)
        let cfg = SCStreamConfiguration()
        let scale = CGFloat(filter.pointPixelScale)
        cfg.width = Int(CGFloat(display.width) * scale)
        cfg.height = Int(CGFloat(display.height) * scale)
        cfg.showsCursor = false
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
        processor.process(image, time: Self.clock())
    }

    static func clock() -> String {
        let f = DateFormatter(); f.dateFormat = "HH:mm:ss"; return f.string(from: Date())
    }

    static func saveJPEG(_ image: CGImage, to url: URL, quality: Double = 0.85) {
        guard let d = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(d, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        CGImageDestinationFinalize(d)
    }

    static func masked(_ image: CGImage, rect: CGRect) -> CGImage? {
        guard let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        ctx.setFillColor(CGColor(gray: 0, alpha: 1))
        // CGContext 原點在左下，rect 是左上原點座標
        ctx.fill(CGRect(x: rect.minX, y: CGFloat(image.height) - rect.maxY, width: rect.width, height: rect.height))
        return ctx.makeImage()
    }
}
