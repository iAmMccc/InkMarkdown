import UIKit

/// 表格单元格的一次性渲染产物。
///
/// 作为列宽相关计算的**唯一真相（SSOT）**：`attributedText` 整表只渲染一次，
/// `contentWidth` 用与显示完全相同的 TextKit 配置测得，供测宽、流式扩列判断与实际
/// 排版三处共用。测量入口是 ``InkTableRenderHelper`` 的私有方法——内容宽只能随渲染
/// 产物一起产出，别处无从绕过这份产物自己量一个数。
///
/// ## 为什么要有这一层
///
/// 此前测宽与建行各自调一次 `renderInline`：整表的行内解析跑两遍，且两边的属性构造
/// 一旦漂移（段落样式、baselineOffset 少设一样），就会出现"按 A 量、用 B 排"——
/// 列宽差几 pt，表现为蹭字或多折一行。渲染产物收成一个值类型后，这类分叉在类型层面
/// 就不成立了。
struct InkRenderedCell {

  /// 已渲染的富文本（含段落样式与 `baselineOffset`）。
  let attributedText: NSAttributedString

  /// 裸内容宽度（不含 padding、未经列宽上限 clamp），列宽计算的基准。
  let contentWidth: CGFloat
}
