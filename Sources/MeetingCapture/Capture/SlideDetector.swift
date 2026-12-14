import Foundation
import CoreGraphics

/// 從整個會議視窗找出簡報區：分享畫面在 Teams 裡四周是純黑（或接近純黑）的舞台，
/// 所以找「四周一圈幾乎都是黑色的最大非黑區塊」。不用固定比例，版面怎麼變都跟著走。
enum SlideDetector {
    struct Result {
        let rect: CGRect?          // 原圖座標；nil 代表找不到可信的簡報區
        let reason: String
    }

    static let gridWidth = 240
    /// 舞台背景亮度上限：Teams 是純黑，Meet 是深灰，所以每張圖先估背景色再加一點容許值。
    /// 只看視窗左右兩側：分享內容本身是深色（深色模式、變暗的彈窗背景）時，整張圖最常見的深色是內容，
    /// 拿它當背景會把整個分享區當成舞台、只剩稍亮的瀏覽器工具列被切出來。兩側沒有深色時才退回看整張圖。
    static func stageLevel(_ g: [UInt8], W: Int, H: Int) -> UInt8 {
        var side = [Int](repeating: 0, count: 256)
        let band = max(2, W / 20)
        for y in 0..<H {
            for x in 0..<band { side[Int(g[y * W + x])] += 1; side[Int(g[y * W + W - 1 - x])] += 1 }
        }
        var hist = side
        if side[0...70].reduce(0, +) * 20 < band * 2 * H {   // 兩側深色不到 5%
            hist = [Int](repeating: 0, count: 256)
            for v in g { hist[Int(v)] += 1 }
        }
        // 取 0～70 之間最常見的深色當舞台背景
        let bg = (0...70).max { hist[$0] < hist[$1] } ?? 0
        return UInt8(min(90, bg + 12))
    }

    /// 簡報不會是細長條：寬高比超出這個範圍就當成切錯（舊版深色畫面切出 3600×162 的工具列）
    static let aspectRange = 0.3...3.5

    static func detect(_ image: CGImage) -> Result {
        let W = gridWidth
        let H = max(1, Int(Double(image.height) / Double(image.width) * Double(W)))
        guard let gray = grayscale(image, width: W, height: H) else { return Result(rect: nil, reason: "無法縮圖") }
        let blackLevel = stageLevel(gray, W: W, H: H)

        var label = [Int32](repeating: 0, count: W * H)
        var best: (minX: Int, minY: Int, maxX: Int, maxY: Int)? = nil
        var bestArea = 0
        var next: Int32 = 0
        var stack: [Int] = []

        for start in 0..<(W * H) where gray[start] > blackLevel && label[start] == 0 {
            next += 1
            var minX = W, minY = H, maxX = 0, maxY = 0
            stack.append(start); label[start] = next
            while let p = stack.popLast() {
                let x = p % W, y = p / W
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
                for (dx, dy) in [(1, 0), (-1, 0), (0, 1), (0, -1)] {
                    let nx = x + dx, ny = y + dy
                    guard nx >= 0, ny >= 0, nx < W, ny < H else { continue }
                    let q = ny * W + nx
                    if label[q] == 0 && gray[q] > blackLevel { label[q] = next; stack.append(q) }
                }
            }
            let area = (maxX - minX + 1) * (maxY - minY + 1)
            guard area >= W * H / 12 else { continue }                       // 太小不是簡報
            guard minX > 0, minY > 0, maxX < W - 1, maxY < H - 1 else { continue } // 貼到視窗邊緣
            guard ringBlackRatio(gray, W: W, H: H, minX: minX, minY: minY, maxX: maxX, maxY: maxY, level: blackLevel) >= 0.75 else { continue }
            if area > bestArea { bestArea = area; best = (minX, minY, maxX, maxY) }
        }

        // 四邊都是黑邊的找不到，再試「只有左右黑邊」的版面（分享區直接接在參與者列下面）
        guard var b = best ?? sideMarginBox(gray, W: W, H: H, level: blackLevel) else {
            return Result(rect: nil, reason: "找不到黑邊包住的簡報區")
        }
        // 講者名字標籤等疊在黑邊上的小東西會把區塊撐大：從四邊往內修掉「大部分是黑色」的欄與列
        func darkRatio(col x: Int) -> Double {
            var n = 0; for y in b.minY...b.maxY where gray[y * W + x] <= blackLevel { n += 1 }
            return Double(n) / Double(b.maxY - b.minY + 1)
        }
        func darkRatio(row y: Int) -> Double {
            var n = 0; for x in b.minX...b.maxX where gray[y * W + x] <= blackLevel { n += 1 }
            return Double(n) / Double(b.maxX - b.minX + 1)
        }
        while b.maxX - b.minX > 10, darkRatio(col: b.minX) > 0.5 { b.minX += 1 }
        while b.maxX - b.minX > 10, darkRatio(col: b.maxX) > 0.5 { b.maxX -= 1 }
        while b.maxY - b.minY > 10, darkRatio(row: b.minY) > 0.5 { b.minY += 1 }
        while b.maxY - b.minY > 10, darkRatio(row: b.maxY) > 0.5 { b.maxY -= 1 }
        let gw = b.maxX - b.minX + 1, gh = b.maxY - b.minY + 1
        guard gw * gh >= W * H / 12 else { return Result(rect: nil, reason: "找到的簡報區太小") }
        let sx0 = Double(image.width) / Double(W), sy0 = Double(image.height) / Double(H)
        guard aspectRange.contains(Double(gw) * sx0 / (Double(gh) * sy0)) else {
            return Result(rect: nil, reason: "找到的區塊是細長條，不像簡報")
        }
        let sx = Double(image.width) / Double(W), sy = Double(image.height) / Double(H)
        // 縮圖一格約 sx 像素，往內收半格避免帶到黑邊
        let rect = CGRect(x: (Double(b.minX) + 0.5) * sx, y: (Double(b.minY) + 0.5) * sy,
                          width: Double(b.maxX - b.minX) * sx, height: Double(b.maxY - b.minY) * sy).integral
        return Result(rect: rect, reason: "ok")
    }

    /// 左右兩側是黑邊、上方直接接著 Teams 參與者列（沒有黑邊）的版面：
    /// 逐列看從左、從右各有多長的黑色，有黑邊的列連成一段就是分享區的上下範圍，黑邊結束的地方就是左右邊界。
    /// 整列都是黑色的（舞台上下的空白）不算；左下角講者名字標籤會蓋掉幾列的左邊黑邊，所以一邊有黑邊就算，中間斷幾列也接起來。
    static func sideMarginBox(_ g: [UInt8], W: Int, H: Int, level: UInt8) -> (minX: Int, minY: Int, maxX: Int, maxY: Int)? {
        let minRun = max(2, W / 80)   // 黑邊至少約視窗寬的 1.25%
        let border = 2                // 視窗外框可能是亮的，最外面兩格可以略過
        var left = [Int?](repeating: nil, count: H), right = [Int?](repeating: nil, count: H)
        var isRow = [Bool](repeating: false, count: H)
        for y in 0..<H {
            let row = y * W
            var x = 0
            while x < border, g[row + x] > level { x += 1 }
            let ls = x
            while x < W, g[row + x] <= level { x += 1 }
            if x >= W { continue }                               // 整列都是黑的
            let lEnd = x                                          // 第一格非黑
            var r = W - 1
            while r > W - 1 - border, g[row + r] > level { r -= 1 }
            let rs = r
            while r >= 0, g[row + r] <= level { r -= 1 }
            let rEnd = r                                          // 從右邊數第一格非黑
            if lEnd - ls >= minRun { left[y] = lEnd }
            if rs - rEnd >= minRun { right[y] = rEnd }
            isRow[y] = left[y] != nil || right[y] != nil
        }
        // 找最長的一段（中間斷 3 列以內接起來）
        var blocks: [(Int, Int)] = []
        var s = -1, last = -1
        for y in 0..<H where isRow[y] {
            if s >= 0, y - last <= 4 { last = y; continue }
            if s >= 0 { blocks.append((s, last)) }
            s = y; last = y
        }
        if s >= 0 { blocks.append((s, last)) }
        guard let (y0, y1) = blocks.max(by: { $0.1 - $0.0 < $1.1 - $1.0 }), y1 - y0 + 1 >= H / 4 else { return nil }
        let ls = (y0...y1).compactMap { left[$0] }.sorted()
        let rs = (y0...y1).compactMap { right[$0] }.sorted()
        let n = y1 - y0 + 1
        // 兩邊都要有黑邊（Teams 分享畫面置中）；內容靠邊是深色時黑色會看起來更長，所以取最貼邊的一成
        guard ls.count * 2 >= n, rs.count * 2 >= n else { return nil }
        let minX = ls[ls.count / 10], maxX = rs[rs.count - 1 - rs.count / 10]
        guard maxX - minX >= W / 4 else { return nil }
        return (minX, y0, maxX, y1)
    }

    /// 區塊外圍一圈有多少比例是黑色；越高代表簡報被完整包在黑色舞台裡、沒有被切到
    private static func ringBlackRatio(_ g: [UInt8], W: Int, H: Int, minX: Int, minY: Int, maxX: Int, maxY: Int, level blackLevel: UInt8) -> Double {
        var black = 0, total = 0
        let x0 = minX - 1, x1 = maxX + 1, y0 = minY - 1, y1 = maxY + 1
        for x in x0...x1 {
            for y in [y0, y1] { total += 1; if g[y * W + x] <= blackLevel { black += 1 } }
        }
        for y in (y0 + 1)..<y1 {
            for x in [x0, x1] { total += 1; if g[y * W + x] <= blackLevel { black += 1 } }
        }
        return total == 0 ? 0 : Double(black) / Double(total)
    }

    static func grayscale(_ image: CGImage, width: Int, height: Int) -> [UInt8]? {
        var buf = [UInt8](repeating: 0, count: width * height)
        let ok = buf.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return ok ? buf : nil
    }

    /// 64×64 灰階簽章，用來判斷換頁
    static func signature(_ image: CGImage) -> [UInt8] {
        grayscale(image, width: 64, height: 64) ?? []
    }

    /// 換頁判斷：整張平均差超過 meanThreshold（整個畫面換掉），或有 cellFraction 以上的小格子明顯變了（版型相同、只換字的簡報頁）。
    /// 只看平均差的話，白底、版型一樣的簡報換頁平均差不到 6，2026-12-11 那場連翻約 10 頁只存到 4 張；
    /// 會議計時器、講者框這種小地方變動只占不到 1% 的格子，不會被當成換頁。
    static func changed(_ a: [UInt8], _ b: [UInt8], meanThreshold: Double = 6,
                        cellDelta: Int = 24, cellFraction: Double = 0.04) -> Bool {
        guard a.count == b.count, !a.isEmpty else { return true }
        var d = 0, cells = 0
        for i in 0..<a.count {
            let x = abs(Int(a[i]) - Int(b[i]))
            d += x
            if x > cellDelta { cells += 1 }
        }
        return Double(d) / Double(a.count) > meanThreshold || Double(cells) / Double(a.count) >= cellFraction
    }
}
