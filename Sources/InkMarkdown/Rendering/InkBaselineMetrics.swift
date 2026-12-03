import UIKit

// 固定行高下把字形在行内垂直居中所需的基线偏移：度量一律按 CJK（PingFang）算，
// 与内容无关，流式全程恒定。供锁死 lineHeight 的渲染路径取 baselineOffset。

/// 固定行高下的基线偏移计算。
///
/// ## 为什么不能一律用字体自身的度量
///
/// 行高被 `minimumLineHeight = maximumLineHeight` 锁死后，字形在行内的垂直位置要靠
/// `baselineOffset` 摆，偏移量取"(行高 − 字形自然行高) ÷ 2"让字形居中。
///
/// 问题在"字形自然行高"取谁的。`UIFont.systemFont(ofSize:)` 返回 SF，但 SF 不含汉字
/// ——CoreText 渲染中文时级联到 PingFang SC，两者度量差得远：
///
/// | 字体 | 17pt 时的 lineHeight |
/// |---|---|
/// | SF | 20.3 |
/// | PingFang SC | 23.8 |
///
/// 按 SF 算，17pt / 行高 28 得到的偏移是 3.84；按实际画汉字的 PingFang 算应该是 2.10。
/// 差 1.74pt——中文整体被抬离行内居中位置，视觉上行间留白上下不对称。表格最明显：
/// 字号 14 / 行高 20 时余量只有 0.4pt，却抬了 1.63pt，中文直接顶出行外。
///
/// ## 为什么不按内容判断该用哪套度量
///
/// "含 CJK 就按 PingFang、纯西文按字体自身"看着更准，但在流式下站不住：一个段落从
/// `Hello` 增长到 `Hello 世界` 时基准会翻面，偏移从 3.84 变 2.10，**已经显示出来的
/// 那半句文字整体下移 1.74pt**，肉眼可见地跳一下。按 run 内容判断更糟——同一行里中文
/// run 与西文 run 取了不同基准，两者 baseline 直接错开。
///
/// 所以度量一律按 CJK 算，与内容无关，流式全程恒定。代价是纯西文文本在行盒里偏下
/// 约 1.7pt（按 CJK 算余量更小、上抬更少）；这个库的正文主场景含中文，让中文落在
/// 正确位置、西文略偏下，比反过来合适。
///
/// 每个 run 仍用自己的字号算偏移，混字号时各自在行盒内居中的既有语义不变。
enum InkBaselineMetrics {

  /// 中文渲染实际使用的字体。SF 不含汉字，CJK 字形由它提供。
  private static let cjkFontName = "PingFangSC-Regular"

  /// PingFang SC 的 lineHeight 与字号的固定比例。
  ///
  /// ascent 18.020 + descent 5.780 = 23.800 @ 17pt，即 1.4 倍，各字号一致。
  private static let cjkLineHeightRatio: CGFloat = 1.4

  /// 固定行高下的基线偏移。
  ///
  /// - Parameters:
  ///   - font: 只取 `pointSize`——PingFang 各字重的 ascent / descent 相同，字重不影响结果
  ///   - fixedLineHeight: 已锁死的行高
  /// - Returns: 正值表示把字形上抬；行高小于字形自然行高时返回 0（没有可分配的余量）
  static func offset(for font: UIFont, fixedLineHeight: CGFloat) -> CGFloat {
    let delta = fixedLineHeight - cjkLineHeight(forFontSize: font.pointSize)
    return max(0, delta / 2)
  }

  /// 指定字号下 CJK 字形占的行高。
  ///
  /// 优先问系统要真实度量，拿不到（PingFang 不可用）时按 1.4 倍折算。
  /// PingFang 各字重的 ascent / descent 相同，故字重不影响结果。
  static func cjkLineHeight(forFontSize fontSize: CGFloat) -> CGFloat {
    UIFont(name: cjkFontName, size: fontSize)?.lineHeight ?? fontSize * cjkLineHeightRatio
  }
}
