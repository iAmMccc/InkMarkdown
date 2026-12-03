import UIKit
import CoreText

// 列表 marker 的宽度度量：有序编号的等宽数字字体、缩进基准、单 marker 实测宽。
// 由 InkAttributedRenderer 渲染列表时取用，核心约束是流式渲染全程缩进不漂移。

/// 列表 marker 的度量中心。
///
/// ## 契约：流式稳定
///
/// 同一个列表在流式渲染的**任意阶段**算出的缩进基准必须一致，已渲染项的位置
/// 不被后到的项追溯修改。
///
/// 这是本类型存在的唯一理由。朴素做法是取所有**实际** marker 宽度的最大值：
///
/// ```swift
/// let markerWidth = markers.map { ceil($0.size(...).width) }.max() ?? 0  // ← 随项数增长
/// ```
///
/// 流式中第 10 项到达时 `"10. "` 比 `"9. "` 宽，基准随之变化，前 9 项的正文列被
/// 整体右推；又因系统字体数字非等宽 + `ceil`，变化方向并非单调（编号变长、基准
/// 反而窄 1pt 的情况存在），观感是无规律抖动。
///
/// 解决办法是让基准与"已解析到多少项"解耦：
/// - marker 用等宽数字字体，同位数编号宽度恒定
/// - 基准按**预留位数**算（默认两位，即 `"00. "` 的宽度），不读实际项数
///
/// 代价是有序列表左侧恒定地比紧凑排布宽出约一位数字；收益是流式全程零位移。
/// 编号位数超过预留位数时（默认 100 项起）基准按实际位数走一个台阶，整列表变一次
/// ——不这么做的话 marker 会宽过基准、把正文挤出列。
///
/// ## 与字体上下文的关系
///
/// 所有入口都接受调用方的基准字体而非字号：列表可能出现在引用块、Thought 等派生
/// 了字体的 block 内，且 Ink 的字号经过 Dynamic Type 缩放。等宽数字是在传入字体上
/// **叠加** feature 得到的，family / 字重 / 字号一概保留。
enum InkListMarkerMetrics {

  /// 无序列表 marker（含尾部间隔）。
  static let bullet = "\u{2022} "
  /// 未勾选任务项 marker（含尾部间隔）。
  static let uncheckedBox = "\u{2610} "
  /// 已勾选任务项 marker（含尾部间隔）。
  static let checkedBox = "\u{2611} "

  /// 有序列表 marker 的渲染字体：在传入字体上开启等宽数字。
  ///
  /// 等宽数字保证 `"1. "` 与 `"9. "` 等宽，否则同位数编号之间也会出现宽度差、
  /// 正文起点参差。这里走 font feature 而非 `UIFont.monospacedDigitSystemFont`，
  /// 是为了保留传入字体的 family 与字重——后者会把引用块里的派生字体打回系统字体。
  ///
  /// 字体不支持该 feature 时 `addingAttributes` 静默无效，退化为原字体。
  static func orderedMarkerFont(basedOn font: UIFont) -> UIFont {
    let descriptor = font.fontDescriptor.addingAttributes([
      .featureSettings: [
        [
          UIFontDescriptor.FeatureKey.type: kNumberSpacingType,
          UIFontDescriptor.FeatureKey.selector: kMonospacedNumbersSelector,
        ]
      ]
    ])
    // size 0 表示沿用 descriptor 自带字号
    return UIFont(descriptor: descriptor, size: 0)
  }

  /// 有序列表的缩进基准宽度。
  ///
  /// - Parameters:
  ///   - font: 正文基准字体（内部自行取等宽数字变体）
  ///   - reservedDigits: 预留位数，1-99 项用 2 位即可覆盖
  ///   - highestNumber: 当前已解析到的最大编号。仅用于在编号位数超过预留位数时
  ///     抬高一个台阶；位数相同则基准不变，故不破坏流式稳定
  ///   - reservesCheckbox: 该列表是否含任务项，含则额外预留勾选框宽度
  static func orderedIndent(
    font: UIFont,
    reservedDigits: Int,
    highestNumber: Int,
    reservesCheckbox: Bool
  ) -> CGFloat {
    let digits = max(max(1, reservedDigits), String(max(1, highestNumber)).count)
    // 用 "0" 重复而非真实编号：等宽数字下任意数字同宽，"0" 只是取宽度的占位
    var sample = String(repeating: "0", count: digits) + ". "
    if reservesCheckbox {
      sample += uncheckedBox
    }
    return width(of: sample, font: orderedMarkerFont(basedOn: font))
  }

  /// 无序 / 任务列表的缩进基准宽度。
  ///
  /// 这类 marker 宽度与项数无关，本不存在流式漂移；按 `reservesCheckbox` 分两种
  /// 口径而非一律取三者最大，是为了不让普通无序列表凭空担上勾选框的宽度。
  ///
  /// - Parameter reservesCheckbox: 该列表是否含任务项
  static func unorderedIndent(font: UIFont, reservesCheckbox: Bool) -> CGFloat {
    let samples = reservesCheckbox ? [uncheckedBox, checkedBox] : [bullet]
    return samples.map { width(of: $0, font: font) }.max() ?? 0
  }

  /// 单个 marker 的实际渲染宽度。
  ///
  /// 调用方据此把窄于基准的 marker 用 `.kern` 补到基准宽，让首行正文与折行后的
  /// 正文对齐在同一列。
  static func markerWidth(of marker: String, font: UIFont) -> CGFloat {
    width(of: marker, font: font)
  }

  private static func width(of string: String, font: UIFont) -> CGFloat {
    ceil((string as NSString).size(withAttributes: [.font: font]).width)
  }
}
