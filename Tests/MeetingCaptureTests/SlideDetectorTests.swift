import XCTest
import CoreGraphics
import ImageIO
@testable import MeetingCapture

/// 2026-12-11 的問題（Figma to Code 續場）：
/// 1. 分享者用深色介面時，程式把深灰色內容當成舞台黑邊，只切到瀏覽器工具列（3600×162 的長條）。
/// 2. 自己的 Teams 版面是分享畫面直接接在參與者列下面、只有左右有黑邊，四邊都要黑邊的找法整場幾乎都切不出來。
/// 3. 白底、版型相同的簡報換頁，整張平均差不到 6，10:13～10:20 翻了約 10 頁只存到 4 張。
final class SlideDetectorTests: XCTestCase {
    // 模擬早上那場的視窗：1920×1250，上方工具列＋參與者列，下面是分享區，左右黑邊各約 50px
    static let W = 1920, H = 1250
    static let share = CGRect(x: 50, y: 140, width: 1820, height: 1105)

    /// rects：(左上原點座標, 灰階 0～255)，依序畫上去
    static func image(_ rects: [(CGRect, CGFloat)]) -> CGImage {
        let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        for (r, v) in rects {
            ctx.setFillColor(CGColor(gray: v / 255, alpha: 1))
            ctx.fill(CGRect(x: r.minX, y: CGFloat(H) - r.maxY, width: r.width, height: r.height))
        }
        return ctx.makeImage()!
    }

    /// Teams 外框：白色工具列、淺色參與者列、黑色舞台、左下角講者名字標籤
    static func teamsChrome() -> [(CGRect, CGFloat)] {
        var r: [(CGRect, CGFloat)] = [
            (CGRect(x: 0, y: 0, width: W, height: H), 0),
            (CGRect(x: 0, y: 0, width: W, height: 60), 245),
            (CGRect(x: 0, y: 60, width: W, height: 80), 232),
        ]
        for i in 0..<12 { r.append((CGRect(x: 30 + i * 155, y: 65, width: 145, height: 70), 200)) }
        return r
    }
    static let nameLabel: (CGRect, CGFloat) = (CGRect(x: 2, y: 1220, width: 60, height: 22), 70)

    /// 深色模式分享：Mac 選單列、Chrome 工具列（稍亮），內容是變暗的深灰背景加上幾塊亮字
    static func darkShare() -> CGImage {
        let s = share
        var r = teamsChrome()
        r.append((s, 38))
        r.append((CGRect(x: s.minX, y: s.minY, width: s.width, height: 18), 60))
        r.append((CGRect(x: s.minX, y: s.minY + 20, width: s.width, height: 80), 72))
        r.append((CGRect(x: 600, y: 330, width: 700, height: 600), 30))
        for i in 0..<10 { r.append((CGRect(x: 640, y: 360 + i * 55, width: 560, height: 16), 210)) }
        r.append(nameLabel)
        return image(r)
    }

    /// 淺色簡報：白底，標題＋幾行字＋右側淺灰卡片；page 0、1 版型與底色相同，只有標題和內文不同
    /// （像 HTML 簡報的第 49 頁翻到第 50 頁，整張平均差不到 6）
    /// built：逐步出現的動畫多跑出一個小方塊（差異不到換頁門檻）
    static func lightSlide(page: Int = 0, timer: CGFloat = 0, built: Bool = false) -> CGImage {
        let s = share
        var r = teamsChrome()
        r.append((s, 248))
        let p = CGFloat(page)
        r.append((CGRect(x: 150, y: 260, width: 900 - 150 * p, height: 40), 40))
        for i in 0..<6 {
            let w = 520 + CGFloat((i + page) % 3) * 120
            r.append((CGRect(x: 150, y: 380 + p * 35 + CGFloat(i) * 70, width: w, height: 18), 90))
        }
        r.append((CGRect(x: 1100, y: 380, width: 600, height: 400), 225))
        r.append((CGRect(x: 120, y: 20, width: 60, height: 20), 60 + timer))   // 會議計時器
        if built { r.append((CGRect(x: 1150, y: 850, width: 180, height: 60), 120)) }
        r.append(nameLabel)
        return image(r)
    }

    private func assertShareRect(_ rect: CGRect?, file: StaticString = #filePath, line: UInt = #line) {
        guard let rect else { return XCTFail("應該要找到分享區", file: file, line: line) }
        let tol: CGFloat = 30
        XCTAssertEqual(rect.minX, Self.share.minX, accuracy: tol, "左邊", file: file, line: line)
        XCTAssertEqual(rect.maxX, Self.share.maxX, accuracy: tol, "右邊", file: file, line: line)
        XCTAssertEqual(rect.minY, Self.share.minY, accuracy: tol, "上緣", file: file, line: line)
        XCTAssertEqual(rect.maxY, Self.share.maxY, accuracy: tol, "下緣", file: file, line: line)
    }

    func testDarkShareIsNotCutToToolbarStrip() {
        let r = SlideDetector.detect(Self.darkShare())
        assertShareRect(r.rect)
    }

    func testLightShareTouchingGalleryIsFound() {
        let r = SlideDetector.detect(Self.lightSlide())
        assertShareRect(r.rect)
    }

    func testOwnGalleryViewHasNoSlide() {
        var r = Self.teamsChrome()
        r.append((CGRect(x: 0, y: 140, width: Self.W, height: Self.H - 140), 235))
        for i in 0..<3 { r.append((CGRect(x: 100 + i * 600, y: 300, width: 500, height: 400), 205)) }
        XCTAssertNil(SlideDetector.detect(Self.image(r)).rect)
    }

    func testThinStripIsRejected() {
        // 舞台四周是黑的，但中間只有一條細長亮帶（舊版在深色畫面切出的就是這種）
        let img = Self.image([(CGRect(x: 0, y: 0, width: Self.W, height: Self.H), 0),
                              (CGRect(x: 60, y: 500, width: 1800, height: 140), 120)])
        XCTAssertNil(SlideDetector.detect(img).rect)
    }

    func testSameLayoutNextPageCountsAsChange() {
        // FrameProcessor 比的是切出的簡報區
        func slideSig(_ img: CGImage) -> [UInt8] {
            SlideDetector.signature(img.cropping(to: SlideDetector.detect(img).rect!)!)
        }
        let a = slideSig(Self.lightSlide()), b = slideSig(Self.lightSlide(page: 1))
        // 舊判斷（只看 32×32 平均差 > 6）會漏掉這一頁
        let old = (SlideDetector.grayscale(Self.lightSlide(), width: 32, height: 32)!,
                   SlideDetector.grayscale(Self.lightSlide(page: 1), width: 32, height: 32)!)
        XCTAssertFalse(SlideDetector.changed(old.0, old.1, cellFraction: 1.1))
        XCTAssertTrue(SlideDetector.changed(a, b))
    }

    func testPageKeepsItsMostCompleteBuildState() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mc-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let p = FrameProcessor(dir: dir)
        p.process(Self.lightSlide(), time: "10:17:27")
        p.process(Self.lightSlide(built: true), time: "10:17:31")   // 動畫多出一塊，不算換頁
        p.process(Self.lightSlide(page: 1), time: "10:17:35")
        p.finish()
        XCTAssertEqual(p.slideCount, 2)

        // 第 1 頁存的應該是動畫跑完、有那一塊的版本
        let saved = try XCTUnwrap(CGImageSourceCreateWithURL(dir.appendingPathComponent("frames/001_101727.jpg") as CFURL, nil)
            .flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) })
        func dist(_ a: CGImage, _ b: CGImage) -> Int {
            let x = SlideDetector.signature(a), y = SlideDetector.signature(b)
            return zip(x, y).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }
        }
        XCTAssertLessThan(dist(saved, Self.lightSlide(built: true)), dist(saved, Self.lightSlide()))
    }

    func testTimerTickIsNotAChange() {
        let a = SlideDetector.signature(Self.lightSlide())
        let b = SlideDetector.signature(Self.lightSlide(timer: 150))
        XCTAssertFalse(SlideDetector.changed(a, b))
        XCTAssertFalse(SlideDetector.changed(a, a))
    }
}
