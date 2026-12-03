import UIKit
import Markdown

// 表格单元格渲染的唯一入口（命名空间 enum）：把 InkTablePreparedCell 渲染成测宽与
// 排版共用的 InkTableRenderedCell；内容宽的测量封在内部，别处不得绕过产物自行测量。

/// 单元格渲染的唯一入口：把 ``InkTablePreparedCell`` 产出测宽与排版共用的 ``InkTableRenderedCell``。
///
/// 内容宽的测量入口 `measureContentWidth` 是本类型的**私有**方法——内容宽只能随渲染产物
/// 一起产出，别处无从绕过产物自己量一个数（见 ``InkTableRenderedCell``）。字体解析与文本度量
/// 复用 ``InkTableTextMetrics``，列宽分配见 ``InkTableColumnLayout``。
@MainActor enum InkTableCellRenderer {

  /// 这段富文本在不折行时占的宽度。
  ///
  /// 自己搭 TextKit 而不用 `boundingRect(with:options:context:)`：后者走的是另一套
  /// 内部排版配置，与单元格实际显示用的 ``InkTableCellTextView``（`lineFragmentPadding = 0`
  /// 且 `usesFontLeading = false`）口径不同。"按 A 量、用 B 排"的结果是列宽差几 pt——
  /// 宽了留白、窄了蹭字或多折一行。
  ///
  /// 每次新建三件套而非复用一份静态的：本类型是 `@MainActor`，测宽只在列宽失效时付
  /// 一次（冷路径），不值得为它维护一份可复用的静态 storage。测高那条是热路径，才复用
  /// （见 ``InkTableTextMetrics`` 的 `measuringStorage`）。两者都在主线程，均无需加锁。
  private static func measureContentWidth(_ attributedText: NSAttributedString) -> CGFloat {
    guard attributedText.length > 0 else { return 0 }
    let storage = NSTextStorage(attributedString: attributedText)
    let container = NSTextContainer(
      size: CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
    )
    container.lineFragmentPadding = 0
    let manager = NSLayoutManager()
    manager.usesFontLeading = false
    manager.addTextContainer(container)
    storage.addLayoutManager(manager)
    manager.ensureLayout(for: container)
    return ceil(manager.usedRect(for: container).width)
  }

  /// 渲染一个单元格，产出测宽与排版共用的 ``InkTableRenderedCell``。
  ///
  /// 段落样式、`baselineOffset` 与内容宽都在这里一次定案：测量侧与显示侧读同一个值，
  /// 不存在两边属性漂移导致列宽与实际排版打架的可能。
  ///
  /// 排序箭头的占位**不进**产物：那是列宽分配与行内布局的事（见 ``InkTableColumnLayout``
  /// 的 `measureColumnContentWidths` 的 `sortableColumns`），与这段文字本身占多宽无关。
  /// 因此可排序列变化时无需重新渲染。
  static func renderCell(
    _ cell: InkTablePreparedCell,
    isHeader: Bool,
    columnIndex: Int,
    alignments: [Table.ColumnAlignment?],
    config: InkAppearance.Table,
    configuration: InkConfiguration
  ) -> InkTableRenderedCell {
    let baseFont = InkTableTextMetrics.font(isHeader: isHeader, config: config, configuration: configuration)
    let textColor: UIColor = isHeader ? config.headerColor : config.bodyColor

    let textAlignment: NSTextAlignment
    switch (columnIndex < alignments.count) ? alignments[columnIndex] : nil {
    case .center:
      textAlignment = .center
    case .right:
      textAlignment = .right
    default:
      textAlignment = .left
    }

    let scaledLineHeight = configuration.appearance.scaledValue(
      config.lineHeight,
      textStyle: .body,
      compatibleWith: configuration.renderEnvironment.traitCollection
    )
    let paragraphStyle = NSMutableParagraphStyle()
    paragraphStyle.minimumLineHeight = scaledLineHeight
    paragraphStyle.maximumLineHeight = scaledLineHeight
    paragraphStyle.alignment = textAlignment
    paragraphStyle.lineBreakMode = .byCharWrapping

    // 测宽专用样式：只把对齐改成左。
    //
    // 内容"需要多宽"与它摆在哪无关，但 `measureContentWidth` 用的是无限宽容器，
    // 居中 / 右对齐的行片段会把 used rect 推到容器中段或末端，`usedRect` 随之
    // 偏大甚至发散——居中列的列宽会被算成一个荒谬的数。
    // 行高与折行方式不影响单行无限宽下的宽度，照抄即可
    let measuringStyle = paragraphStyle
      .mutableCopy() as? NSMutableParagraphStyle ?? NSMutableParagraphStyle()
    measuringStyle.alignment = .left

    // 按 CJK 度量算，不用 baseFont（SF）自身的 lineHeight：表格行高余量本就小
    // （字号 14 / 行高 20 只剩 0.4pt），按 SF 算会抬 1.63pt，中文直接顶出行外。
    // 与正文段落同一套口径，见 InkBaselineMetrics
    let baselineOffset = InkBaselineMetrics.offset(
      for: baseFont,
      fixedLineHeight: scaledLineHeight
    )

    // 行内元素只解析一次，测宽串与显示串各自从它派生
    let inlineAttr = InkAttributedRenderer.renderInline(
      preparedSource: cell.prepared,
      configuration: configuration,
      baseFont: baseFont,
      textColor: textColor,
      fallbackText: cell.original
    )
    let fullRange = NSRange(location: 0, length: inlineAttr.length)

    // 测宽串：只加左对齐样式。baselineOffset 是纵向偏移、不影响水平步进，测宽不需要。
    // 与显示串共享同一份 inlineAttr（字体 / 字形完全一致），仍是"按它量、用它排"；
    // 两个串各写一次、互不覆写，彼此独立
    let measuringText = NSMutableAttributedString(attributedString: inlineAttr)
    measuringText.addAttribute(.paragraphStyle, value: measuringStyle, range: fullRange)
    let contentWidth = measureContentWidth(measuringText)

    // 显示串：最终对齐 + baselineOffset
    let displayText = NSMutableAttributedString(attributedString: inlineAttr)
    displayText.addAttributes([
      .paragraphStyle: paragraphStyle,
      .baselineOffset: baselineOffset,
    ], range: fullRange)

    return InkTableRenderedCell(attributedText: displayText, contentWidth: contentWidth)
  }

  /// 渲染一行。
  static func renderRow(
    _ cells: [InkTablePreparedCell],
    isHeader: Bool,
    alignments: [Table.ColumnAlignment?],
    config: InkAppearance.Table,
    configuration: InkConfiguration
  ) -> [InkTableRenderedCell] {
    cells.enumerated().map { columnIndex, cell in
      renderCell(
        cell,
        isHeader: isHeader,
        columnIndex: columnIndex,
        alignments: alignments,
        config: config,
        configuration: configuration
      )
    }
  }
}
