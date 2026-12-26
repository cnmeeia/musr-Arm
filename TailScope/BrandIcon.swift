import SwiftUI

// MARK: - 极简 SVG path 解析（覆盖 simple-icons 用到的 M L H V C S A Z，含相对形式）

enum SVGPath {
    static func parse(_ d: String, scale: CGFloat) -> Path {
        let chars = Array(d)
        var i = 0
        var path = Path()
        var cur = CGPoint.zero
        var subStart = CGPoint.zero
        var prevC2: CGPoint?
        var cmd: Character = " "

        func skipSep() {
            while i < chars.count && (chars[i] == " " || chars[i] == "," || chars[i] == "\n" || chars[i] == "\t") { i += 1 }
        }
        func readNum() -> CGFloat {
            skipSep()
            var s = ""
            if i < chars.count && (chars[i] == "-" || chars[i] == "+") { s.append(chars[i]); i += 1 }
            var dot = false
            while i < chars.count {
                let c = chars[i]
                if c >= "0" && c <= "9" { s.append(c); i += 1 }
                else if c == "." && !dot { dot = true; s.append(c); i += 1 }
                else { break }
            }
            return CGFloat(Double(s) ?? 0)
        }
        func readFlag() -> Bool {
            skipSep()
            guard i < chars.count else { return false }
            let c = chars[i]; i += 1
            return c == "1"
        }
        func hasNum() -> Bool {
            var j = i
            while j < chars.count && (chars[j] == " " || chars[j] == "," || chars[j] == "\n" || chars[j] == "\t") { j += 1 }
            guard j < chars.count else { return false }
            let c = chars[j]
            return (c >= "0" && c <= "9") || c == "-" || c == "+" || c == "."
        }
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * scale, y: y * scale) }

        while true {
            skipSep()
            guard i < chars.count else { break }
            if chars[i].isLetter {
                cmd = chars[i]; i += 1
                if cmd == "Z" || cmd == "z" {
                    path.closeSubpath()
                    cur = subStart
                    prevC2 = nil
                    continue
                }
            }
            guard hasNum() else { continue }
            let rel = cmd.isLowercase
            switch String(cmd).uppercased() {
            case "M":
                var x = readNum(), y = readNum()
                if rel { x += cur.x; y += cur.y }
                cur = CGPoint(x: x, y: y); subStart = cur
                path.move(to: pt(x, y))
                prevC2 = nil
                cmd = rel ? "l" : "L" // 后续坐标对按隐含 lineto 处理
            case "L":
                var x = readNum(), y = readNum()
                if rel { x += cur.x; y += cur.y }
                cur = CGPoint(x: x, y: y)
                path.addLine(to: pt(x, y))
                prevC2 = nil
            case "H":
                var x = readNum()
                if rel { x += cur.x }
                cur = CGPoint(x: x, y: cur.y)
                path.addLine(to: pt(cur.x, cur.y))
                prevC2 = nil
            case "V":
                var y = readNum()
                if rel { y += cur.y }
                cur = CGPoint(x: cur.x, y: y)
                path.addLine(to: pt(cur.x, cur.y))
                prevC2 = nil
            case "C":
                var x1 = readNum(), y1 = readNum(), x2 = readNum(), y2 = readNum(), x = readNum(), y = readNum()
                if rel { x1 += cur.x; y1 += cur.y; x2 += cur.x; y2 += cur.y; x += cur.x; y += cur.y }
                path.addCurve(to: pt(x, y), control1: pt(x1, y1), control2: pt(x2, y2))
                prevC2 = CGPoint(x: x2, y: y2)
                cur = CGPoint(x: x, y: y)
            case "S":
                var x2 = readNum(), y2 = readNum(), x = readNum(), y = readNum()
                if rel { x2 += cur.x; y2 += cur.y; x += cur.x; y += cur.y }
                let c1 = prevC2.map { CGPoint(x: 2 * cur.x - $0.x, y: 2 * cur.y - $0.y) } ?? cur
                path.addCurve(to: pt(x, y), control1: pt(c1.x, c1.y), control2: pt(x2, y2))
                prevC2 = CGPoint(x: x2, y: y2)
                cur = CGPoint(x: x, y: y)
            case "A":
                let rx = readNum(), ry = readNum()
                _ = readNum() // x-axis-rotation：这批图标均为 0
                let large = readFlag(), sweep = readFlag()
                var x = readNum(), y = readNum()
                if rel { x += cur.x; y += cur.y }
                let end = CGPoint(x: x, y: y)
                arc(&path, from: cur, to: end, rx: abs(rx), ry: abs(ry), large: large, sweep: sweep, scale: scale)
                prevC2 = nil
                cur = end
            default:
                _ = readNum() // 未知命令吞掉一个数，避免原地打转
            }
        }
        return path
    }

    /// 椭圆弧：端点参数化 → 中心参数化（SVG 规范 F.6.5），再按 ≤90° 分段用三次曲线近似
    private static func arc(_ path: inout Path, from p0: CGPoint, to p1: CGPoint,
                            rx rxi: CGFloat, ry ryi: CGFloat, large: Bool, sweep: Bool, scale: CGFloat) {
        var rx = rxi, ry = ryi
        guard rx > 0, ry > 0, p0 != p1 else {
            path.addLine(to: CGPoint(x: p1.x * scale, y: p1.y * scale)); return
        }
        let dx = (p0.x - p1.x) / 2, dy = (p0.y - p1.y) / 2
        let lambda = dx * dx / (rx * rx) + dy * dy / (ry * ry)
        if lambda > 1 { let f = sqrt(lambda); rx *= f; ry *= f }
        let num = rx * rx * ry * ry - rx * rx * dy * dy - ry * ry * dx * dx
        let den = rx * rx * dy * dy + ry * ry * dx * dx
        var co = den > 0 ? sqrt(max(0, num / den)) : 0
        if large == sweep { co = -co }
        let cxp = co * rx * dy / ry
        let cyp = co * -ry * dx / rx
        let cx = cxp + (p0.x + p1.x) / 2
        let cy = cyp + (p0.y + p1.y) / 2

        func ang(_ ux: CGFloat, _ uy: CGFloat, _ vx: CGFloat, _ vy: CGFloat) -> CGFloat {
            let dot = ux * vx + uy * vy
            let len = sqrt((ux * ux + uy * uy) * (vx * vx + vy * vy))
            var a = acos(min(1, max(-1, dot / max(len, 0.000001))))
            if ux * vy - uy * vx < 0 { a = -a }
            return a
        }
        let th1 = ang(1, 0, (dx - cxp) / rx, (dy - cyp) / ry)
        var dth = ang((dx - cxp) / rx, (dy - cyp) / ry, (-dx - cxp) / rx, (-dy - cyp) / ry)
        if !sweep && dth > 0 { dth -= 2 * .pi }
        if sweep && dth < 0 { dth += 2 * .pi }

        let segs = max(1, Int(ceil(abs(dth) / (.pi / 2))))
        let step = dth / CGFloat(segs)
        let k = 4.0 / 3.0 * tan(step / 4)
        var th = th1
        func pnt(_ t: CGFloat) -> CGPoint { CGPoint(x: cx + rx * cos(t), y: cy + ry * sin(t)) }
        func der(_ t: CGFloat) -> CGPoint { CGPoint(x: -rx * sin(t), y: ry * cos(t)) }
        for _ in 0..<segs {
            let pa = pnt(th), da = der(th)
            let th2 = th + step
            let pb = pnt(th2), db = der(th2)
            path.addCurve(to: CGPoint(x: pb.x * scale, y: pb.y * scale),
                          control1: CGPoint(x: (pa.x + k * da.x) * scale, y: (pa.y + k * da.y) * scale),
                          control2: CGPoint(x: (pb.x - k * db.x) * scale, y: (pb.y - k * db.y) * scale))
            th = th2
        }
    }
}

// MARK: - 品牌字形与图标 tile

struct BrandGlyph: View {
    let key: String
    let color: Color

    var body: some View {
        GeometryReader { geo in
            let s = min(geo.size.width, geo.size.height) / 24
            if key == "windows" {
                // simple-icons 已下架 Windows 标志，四格窗自绘
                let gap = geo.size.width * 0.09
                VStack(spacing: gap) {
                    HStack(spacing: gap) { Rectangle(); Rectangle() }
                    HStack(spacing: gap) { Rectangle(); Rectangle() }
                }
                .foregroundStyle(color)
            } else if let d = brandPaths[key] {
                SVGPath.parse(d, scale: s).fill(color)
            }
        }
    }
}

/// 设备图标：识别出品牌就用真品牌字形 + 品牌色 tile；识别不出退回 SF 符号 tile
struct BrandTile: View {
    let device: TSDevice
    /// tile 边长（1.23 网格卡按档位用小一号：高卡 36 / 离线矮卡 32；默认 42 与旧卡面一致）
    var size: CGFloat = 42

    private var spec: (bg: Color, fg: Color)? {
        switch device.brandKey {
        case "ubuntu": return (Color(red: 0.91, green: 0.33, blue: 0.13), .white)
        case "debian": return (Color(red: 0.66, green: 0.0, blue: 0.19), .white)
        case "apple": return (.primary, Color(.systemBackground))
        case "windows": return (Color(red: 0.0, green: 0.47, blue: 0.83), .white)
        case "android": return (Color(red: 0.24, green: 0.86, blue: 0.52), .white)
        case "linux": return (Color(red: 0.99, green: 0.78, blue: 0.14), .black)
        case "raspberrypi": return (Color(red: 0.64, green: 0.16, blue: 0.27), .white)
        case "archlinux": return (Color(red: 0.09, green: 0.58, blue: 0.82), .white)
        case "fedora": return (Color(red: 0.32, green: 0.64, blue: 0.85), .white)
        case "openwrt": return (Color(red: 0.0, green: 0.71, blue: 0.89), .white)
        default: return nil
        }
    }

    var body: some View {
        if let key = device.brandKey, let spec {
            ZStack {
                RoundedRectangle(cornerRadius: 12).fill(spec.bg)
                BrandGlyph(key: key, color: spec.fg)
                    .frame(width: size * 0.55, height: size * 0.55)
            }
            .frame(width: size, height: size)
        } else {
            Image(systemName: device.osSymbol)
                .font(.system(size: size * 0.45))
                .foregroundStyle(osTint(device.os))
                .frame(width: size, height: size)
                .background(osTint(device.os).opacity(0.15), in: .rect(cornerRadius: 12))
        }
    }
}
