import SwiftUI

/// 24h 走势（1.17 风机大屏版式）：细棒图——每个采样一根发丝细棒，高度表延迟；
/// 空样本断开不画，掉线段只在基线留一个红色小记号。正常棒走中性色，
/// 只有异常高延迟（> 200 ms）才染功能红（口径：飞牛每分钟一个采样，
/// 采样过多时按桶聚合、桶内取最大值，保住尖峰不被平均掉）。
struct HistoryChart: View {
    let series: FeiniuPing.Series
    @Environment(\.colorScheme) private var colorScheme

    /// 异常阈值：超过它算异常高延迟，棒染红
    static let anomalyMs = 200.0
    /// 画布上最多约 110 根棒，采样再多也按桶聚合
    private static let maxBars = 110

    /// 一个桶：桶内最大延迟（全空为 nil）+ 桶内是否有掉线采样
    private struct Bucket { var value: Double?; var hasDown: Bool }

    private var buckets: [Bucket] {
        let n = series.ms.count
        guard n > 0 else { return [] }
        let group = max(1, Int(ceil(Double(n) / Double(Self.maxBars))))
        var out: [Bucket] = []
        var i = 0
        while i < n {
            let end = min(i + group, n)
            var v: Double? = nil
            var down = false
            for j in i..<end {
                if let m = series.ms[j] { v = max(v ?? m, m) }
                if j < series.down.count, series.down[j] == 1 { down = true }
            }
            out.append(Bucket(value: v, hasDown: down))
            i = end
        }
        return out
    }

    var body: some View {
        let bs = buckets
        // 归一口径（1.18 自适应量程）：0 基线，满格 = max(最高值 × 1.2, 20)——
        // 旧的 100 ms 下限下，恒定 2 ms 的局域网设备整图塌成贴底虚线、看着像空图（mi 真机截图）；
        // 量程跟着数据走，低延迟的起伏也看得出来。>200 ms 染红是绝对异常口径，不随量程缩放
        let scaleMax = max((bs.compactMap(\.value).max() ?? 0) * 1.2, 20)
        VStack(alignment: .leading, spacing: 4) {
            Canvas { ctx, size in
                guard !bs.isEmpty else { return }
                let bw = size.width / CGFloat(bs.count)
                let barW = max(min(bw * 0.55, 1.6), 0.8)
                for (i, b) in bs.enumerated() {
                    let cx = bw * (CGFloat(i) + 0.5)
                    if let v = b.value {
                        let h = max(CGFloat(v / scaleMax) * (size.height - 4), 1.5)
                        let rect = CGRect(x: cx - barW / 2, y: size.height - h, width: barW, height: h)
                        let color: Color = v > Self.anomalyMs ? .red : Color.primary.opacity(0.5)
                        ctx.fill(Path(rect), with: .color(color))
                    } else if b.hasDown {
                        // 掉线段：基线一个红色小记号，不整列涂红、不编造延迟值
                        let rect = CGRect(x: cx - barW / 2, y: size.height - 2.5, width: barW, height: 2.5)
                        ctx.fill(Path(rect), with: .color(.red.opacity(0.75)))
                    }
                    // 全空桶：什么都不画（断开）
                }
                // 基线发丝
                ctx.fill(Path(CGRect(x: 0, y: size.height - 0.5, width: size.width, height: 0.5)),
                         with: .color(Color.secondary.opacity(0.3)))
            }
            .frame(height: 56)

            HStack {
                Text("24 小时前").foregroundStyle(.tertiary)
                Spacer()
                Text("现在").foregroundStyle(.tertiary)
            }
            .font(.caption)

            HStack(spacing: 8) {
                if let lo = series.min, let avg = series.avg, let hi = series.max {
                    statsText(lo: lo, avg: avg, hi: hi)
                }
                if series.downMinutes > 0 {
                    Text("掉线约 \(durationText(series.downMinutes))").foregroundStyle(.red)
                }
            }
            .font(.caption.monospacedDigit())
        }
    }

    /// 统计行（1.24）：最低/平均/最高三个延迟值各自按分档色点缀（与延迟数字同一套
    /// latencyTextColor），标签、分隔符与单位保持次级色——颜色只落在数字上
    private func statsText(lo: Double, avg: Double, hi: Double) -> Text {
        func seg(_ label: String, _ v: Double) -> Text {
            Text(label).foregroundColor(.secondary)
                + Text(String(format: " %.0f", v)).foregroundColor(latencyTextColor(v, scheme: colorScheme))
        }
        return seg("最低", lo) + Text(" · ").foregroundColor(.secondary)
            + seg("平均", avg) + Text(" · ").foregroundColor(.secondary)
            + seg("最高", hi) + Text(" ms").foregroundColor(.secondary)
    }

    private func durationText(_ minutes: Int) -> String {
        minutes >= 60 ? "\(minutes / 60) 小时 \(minutes % 60) 分" : "\(minutes) 分钟"
    }
}

// MARK: - 丢包细刻度弧线表（1.17；1.23 起详情页已移除此卡，组件保留未删、当前无引用）

/// 丢包率仪表：发丝弧 + 细刻度 + 一段值弧，中央放主数字。
/// 颜色口径：0% 是正常态走中性色；只要有丢包就是异常，值弧染功能红。
struct LossGauge: View {
    let loss: Double // 百分比 0–100

    private var fraction: Double { min(max(loss, 0), 100) / 100 }

    var body: some View {
        ZStack {
            Canvas { ctx, size in
                let c = CGPoint(x: size.width / 2, y: size.height / 2)
                let r = min(size.width, size.height) / 2 - 4
                // 240° 表盘：从 150° 起、顺时针扫 240°，底部留口（角度按屏幕坐标，y 向下）
                let start = 150.0, sweep = 240.0
                func point(_ frac: Double, _ rad: CGFloat) -> CGPoint {
                    let a = (start + sweep * frac) * Double.pi / 180
                    return CGPoint(x: c.x + rad * CGFloat(cos(a)), y: c.y + rad * CGFloat(sin(a)))
                }
                // 底弧（发丝）：按 point() 逐段描，和刻度共用同一角度函数，不赌 addArc 的方向语义
                var track = Path()
                for i in 0...48 {
                    let p = point(Double(i) / 48, r)
                    if i == 0 { track.move(to: p) } else { track.addLine(to: p) }
                }
                ctx.stroke(track, with: .color(.secondary.opacity(0.35)), style: StrokeStyle(lineWidth: 1))
                // 刻度：每 10% 一根发丝，0 / 50 / 100 略长
                for i in 0...10 {
                    let f = Double(i) / 10
                    let len: CGFloat = (i % 5 == 0) ? 6 : 3.5
                    var tick = Path()
                    tick.move(to: point(f, r - 2))
                    tick.addLine(to: point(f, r - 2 - len))
                    ctx.stroke(tick, with: .color(.secondary.opacity(0.55)), style: StrokeStyle(lineWidth: 0.75))
                }
                // 值弧：有丢包才染红，0% 只留起点一个小点（中性）
                if fraction > 0 {
                    var value = Path()
                    let steps = max(2, Int(48 * fraction))
                    for i in 0...steps {
                        let p = point(fraction * Double(i) / Double(steps), r)
                        if i == 0 { value.move(to: p) } else { value.addLine(to: p) }
                    }
                    ctx.stroke(value, with: .color(.red), style: StrokeStyle(lineWidth: 2, lineCap: .round))
                } else {
                    let p = point(0, r)
                    ctx.fill(Path(ellipseIn: CGRect(x: p.x - 1.5, y: p.y - 1.5, width: 3, height: 3)),
                             with: .color(.secondary.opacity(0.6)))
                }
            }
            VStack(spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: 1) {
                    Text(String(format: "%.0f", loss))
                        .font(.system(size: 30, weight: .light)).monospacedDigit()
                        .contentTransition(.numericText())
                    Text("%").font(.caption).foregroundStyle(.secondary)
                }
                Text("丢包").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
