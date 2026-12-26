import SwiftUI

/// 全 App 动效口径（MOTION-STUDY.md 定稿）：任何地方不许再写裸动画参数，一律走这里。
/// 连贯性的来源是同一个 App 只说一套弹簧语言。
enum Motion {
    /// 展开/收起、置顶重排、整页切换：临界阻尼（响应 0.42、阻尼 1.0）——快、稳、不回弹，系统设置/文件 App 同类
    static let standard = Animation.spring(response: 0.42, dampingFraction: 1.0)
    /// 小幅值变化：数字滚动、走势线、图标 morph——系统 .snappy 预设
    static let snappy = Animation.snappy
    /// 纯透明度：easeOut 0.25（入场逐行显现沿用此曲线 + 卡片自带延迟）
    static let fade = Animation.easeOut(duration: 0.25)
    /// （横滑已交给系统 List 的 swipeActions，不再有自制手势弹簧——见 DeviceCard 的说明。）
}

/// 触感口径：只在「提交 / 完成」时刻给（MOTION-STUDY 纪律）。声明式反馈（复制、保存、筛选）
/// 继续走各视图的 sensoryFeedback；命令式只有两处（1.16，mi 要求）：手动测速 / 手动刷新——
/// 触发时轻震一次、测完 success 一次。自动刷新（打开 App、下拉以外的程序触发）不走这里、不震。
enum Haptics {
    /// 手动动作触发：轻档 impact
    static func light() { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
    /// 手动动作完成：success 通知震
    static func done() { UINotificationFeedbackGenerator().notificationOccurred(.success) }
}
