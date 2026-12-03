import UIKit
import Markdown

// MARK: - 内部公共渲染工具

/// 表格行/单元格/分割线的共享构建逻辑，供 InkTableBlockView 和 InkStreamTableView 复用。
@MainActor enum InkTableRenderHelper {

  /// 渲染与测量共用同一 trait 快照下的字体，避免 Dynamic Type 视觉值与布局值漂移。
  static func font(
    isHeader: Bool,
    config: InkAppearance.Table,
    configuration: InkConfiguration
  ) -> UIFont {
    let size = isHeader ? config.headerFontSize : config.bodyFontSize
    let weight: UIFont.Weight = isHeader ? .bold : .regular
    return configuration.appearance.scaledFont(
      .systemFont(ofSize: size, weight: weight),
      textStyle: .body,
      compatibleWith: configuration.renderEnvironment.traitCollection
    )
  }

  /// 这段富文本在不折行时占的宽度。
  ///
  /// 自己搭 TextKit 而不用 `boundingRect(with:options:context:)`：后者走的是另一套
  /// 内部排版配置，与单元格实际显示用的 ``InkTableCellTextView``（`lineFragmentPadding = 0`
  /// 且 `usesFontLeading = false`）口径不同。"按 A 量、用 B 排"的结果是列宽差几 pt——
  /// 宽了留白、窄了蹭字或多折一行。
  ///
  /// 每次新建三件套而非复用一份静态的：本类型是 `@MainActor`，测宽只在列宽失效时付
  /// 一次（冷路径），不值得为它维护一份可复用的静态 storage。测高那条是热路径，才复用
  /// （见 `measuringStorage`）。两者都在主线程，均无需加锁。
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

  /// 测高共用的 TextKit 三件套：只换 `textStorage` 内容与容器宽度，复用同一个 layoutManager。
  ///
  /// 配置必须与 ``InkTableCellTextView`` 严格一致（`lineFragmentPadding = 0`、
  /// 不用 fontLeading），否则"按 A 量、用 B 排"会差一行。
  ///
  /// 测宽那边每次新建（见 `measureContentWidth`），这边复用：测高是热路径——表格每一个
  /// 折行的格子都要问一次，长表上成百上千次。本类型是 `@MainActor`，共享不需要加锁。
  private static let measuringStorage: NSTextStorage = {
    let storage = NSTextStorage()
    let container = NSTextContainer(
      size: CGSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
    )
    container.lineFragmentPadding = 0
    let manager = InkMarkdownLayoutManager()
    manager.usesFontLeading = false
    manager.addTextContainer(container)
    storage.addLayoutManager(manager)
    return storage
  }()

  /// 给定文字区宽度时，这段富文本占的高度。**不建视图。**
  static func textHeight(of attributedText: NSAttributedString, forWidth width: CGFloat) -> CGFloat {
    guard attributedText.length > 0 else { return 0 }
    let storage = measuringStorage
    guard let manager = storage.layoutManagers.first,
          let container = manager.textContainers.first else { return 0 }
    storage.setAttributedString(attributedText)
    container.size = CGSize(width: max(width, 1), height: .greatestFiniteMagnitude)
    manager.ensureLayout(for: container)
    return ceil(manager.usedRect(for: container).height)
  }

  /// 这段富文本首行基线距行盒顶端多远。
  ///
  /// 表头右侧的排序箭头按它定位。不自己按 `lineHeight + descender` 推算：那个关系只在
  /// `lineHeight` 不小于字体自然行高时成立，而大字号档位下行高可能反而偏小，此时
  /// TextKit 的分配规则不同，推算会偏。
  ///
  /// **不复用 `measuringStorage`**：那个 storage 空着建、用时才 `setAttributedString`，
  /// 这种用法在字体自然行高明显超过 `lineHeight` 时给出的基线与真实 `UITextView` 不一致，
  /// 而新建 storage 处处相同。只有可排序的表头格会走到这里，每表数格，这点开销换准确值。
  static func firstBaselineOffset(of attributedText: NSAttributedString) -> CGFloat? {
    guard attributedText.length > 0 else { return nil }
    let container = NSTextContainer(
      size: CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
    )
    container.lineFragmentPadding = 0
    let manager = InkMarkdownLayoutManager()
    manager.usesFontLeading = false
    manager.addTextContainer(container)
    let storage = NSTextStorage(attributedString: attributedText)
    storage.addLayoutManager(manager)
    manager.ensureLayout(for: container)
    guard manager.numberOfGlyphs > 0 else { return nil }
    return manager.location(forGlyphAt: 0).y
  }

  /// 把各列内容宽折算成各行实际使用的**绝对**列宽。
  ///
  /// 手动摆 frame 的行只认绝对数（见 ``InkTableRowView``）：
  /// - wrap：先转比例（带列宽下限与"富余给末列"的分配策略），再乘容器宽；
  /// - scroll：各列保持自然宽度，内容宽就是列宽，由外层 `UIScrollView` 提供 viewport。
  static func layoutWidths(
    contentWidths: [CGFloat],
    layoutMode: InkTableLayoutMode,
    containerWidth: CGFloat,
    config: InkAppearance.Table
  ) -> [CGFloat] {
    switch layoutMode {
    case .wrap:
      guard containerWidth > 0 else { return contentWidths }
      return widthsToRatios(contentWidths, containerWidth: containerWidth, config: config)
        .map { $0 * containerWidth }
    case .scroll:
      return contentWidths
    }
  }

  /// 返回表格内容区宽度。列宽上限、测量和实际 row 约束必须使用同一输入，
  /// 因此这里扣除表格两侧 inset，而不是回退到全局 screen 宽度。
  /// 宿主宽未知时返回 0，禁止用假宽度重建列布局。
  static func contentWidth(for view: UIView, config: InkAppearance.Table) -> CGFloat {
    let available = InkDisplayMetrics.availableWidth(for: view)
    guard available > 0 else { return 0 }
    return max(1, available - config.horizontalInset * 2)
  }

  /// 可排序表头里箭头与文字之间的间隙。
  static let sortArrowGap: CGFloat = 4

  // MARK: - 渲染（SSOT）

  /// 渲染一个单元格，产出测宽与排版共用的 ``InkRenderedCell``。
  ///
  /// 段落样式、`baselineOffset` 与内容宽都在这里一次定案：测量侧与显示侧读同一个值，
  /// 不存在两边属性漂移导致列宽与实际排版打架的可能。
  ///
  /// 排序箭头的占位**不进**产物：那是列宽分配与行内布局的事（见
  /// `measureColumnContentWidths` 的 `sortableColumns`），与这段文字本身占多宽无关。
  /// 因此可排序列变化时无需重新渲染。
  static func renderCell(
    _ cell: InkTablePreparedCell,
    isHeader: Bool,
    columnIndex: Int,
    alignments: [Table.ColumnAlignment?],
    config: InkAppearance.Table,
    configuration: InkConfiguration
  ) -> InkRenderedCell {
    let baseFont = font(isHeader: isHeader, config: config, configuration: configuration)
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
    // 两个串各写一次、互不覆写，不再有"测宽必须发生在覆写之前"的时序不变量
    let measuringText = NSMutableAttributedString(attributedString: inlineAttr)
    measuringText.addAttribute(.paragraphStyle, value: measuringStyle, range: fullRange)
    let contentWidth = measureContentWidth(measuringText)

    // 显示串：最终对齐 + baselineOffset
    let displayText = NSMutableAttributedString(attributedString: inlineAttr)
    displayText.addAttributes([
      .paragraphStyle: paragraphStyle,
      .baselineOffset: baselineOffset,
    ], range: fullRange)

    return InkRenderedCell(attributedText: displayText, contentWidth: contentWidth)
  }

  /// 渲染一行。
  static func renderRow(
    _ cells: [InkTablePreparedCell],
    isHeader: Bool,
    alignments: [Table.ColumnAlignment?],
    config: InkAppearance.Table,
    configuration: InkConfiguration
  ) -> [InkRenderedCell] {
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

  static func makeContainer(config: InkAppearance.Table) -> UIView {
    let container = UIView()
    container.layer.cornerRadius = config.cornerRadius
    container.layer.cornerCurve = .continuous
    container.layer.borderWidth = config.borderWidth
    container.layer.borderColor = config.separatorColor.cgColor
    container.clipsToBounds = true
    return container
  }

  static func buildPlainText(headers: [String], rows: [[String]]) -> String {
    var lines: [String] = []
    if !headers.isEmpty {
      lines.append(headers.joined(separator: "\t"))
    }
    for row in rows {
      lines.append(row.joined(separator: "\t"))
    }
    return lines.joined(separator: "\n")
  }

  static func showCopyFeedback(on view: UIView, config: InkAppearance.Table) {
    if let custom = config.onCopyFeedback {
      custom(view)
      return
    }
    let toast = UILabel()
    toast.adjustsFontForContentSizeCategory = true
    toast.text = "已复制"
    toast.font = .systemFont(ofSize: 13)
    toast.textColor = .white
    toast.backgroundColor = UIColor.black.withAlphaComponent(0.7)
    toast.textAlignment = .center
    toast.layer.cornerRadius = 4
    toast.clipsToBounds = true
    toast.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(toast)
    NSLayoutConstraint.activate([
      toast.centerXAnchor.constraint(equalTo: view.centerXAnchor),
      toast.centerYAnchor.constraint(equalTo: view.centerYAnchor),
      toast.widthAnchor.constraint(equalToConstant: 64),
      toast.heightAnchor.constraint(equalToConstant: 28),
    ])
    UIView.animate(withDuration: 0.2, delay: 1.0, options: [], animations: {
      toast.alpha = 0
    }, completion: { _ in
      toast.removeFromSuperview()
    })
  }

  /// 测量各列最大内容宽度（含 padding）。
  ///
  /// wrap 模式传入默认上限；scroll 模式可传入无穷上限，保留内容的自然宽度，
  /// 由外层 UIScrollView 提供 viewport。
  /// 使用渲染后的 attributed string 测量，自动适配所有内联样式。
  /// - Parameter sortableColumns: 带排序箭头的列。这些列的表头要额外容纳箭头，
  ///   否则列宽按纯文字算、箭头挤得表头文字换行
  static func measureColumnContentWidths(
    headers: [InkRenderedCell],
    rows: [[InkRenderedCell]],
    config: InkAppearance.Table,
    containerWidth: CGFloat,
    maximumColumnWidth: CGFloat? = nil,
    sortableColumns: Set<Int> = []
  ) -> [CGFloat] {
    let colCount = headers.count
    // 未知容器宽不夹到 1pt 再产出等分比例；正宽到达后再测。
    guard colCount > 0, containerWidth > 0 else { return [] }

    let maxColumnWidth = max(1, maximumColumnWidth ?? containerWidth * config.columnMaxWidthRatio)
    var widths: [CGFloat] = Array(repeating: 0, count: colCount)

    for colIndex in 0..<colCount {
      var headerWidth = headers[colIndex].contentWidth
      if sortableColumns.contains(colIndex) {
        headerWidth += InkTableSortArrow.reservedWidth + sortArrowGap
      }
      widths[colIndex] = headerWidth

      for row in rows {
        guard colIndex < row.count else { continue }
        widths[colIndex] = max(widths[colIndex], row[colIndex].contentWidth)
      }
      widths[colIndex] = min(widths[colIndex] + config.horizontalPadding * 2, maxColumnWidth)
    }
    return widths
  }

  /// 列宽下限：padding 加上 `minimumContentCharacters` 个字的宽度。
  ///
  /// 按字号推而非写死点数：字号变大时下限要跟着变，否则大字号下仍会一字一行。
  static func minimumColumnWidth(config: InkAppearance.Table) -> CGFloat {
    config.horizontalPadding * 2
      + config.bodyFontSize * config.minimumContentCharacters
  }

  /// 将内容宽度转化为比例。
  ///
  /// 给了 `containerWidth` 与 `config` 时带上列宽下限：按原比例分配会把窄列挤到装不下
  /// 一个字（两字列只剩几 pt 文字区，表现为一字一行）。下限是绝对尺寸，故必须知道
  /// 容器宽度才能折算成比例。
  ///
  /// 分配用水位填充：按原比例试分，低于下限的按下限定案、退出分配池，富余的在其余列间
  /// 继续按原比例分，反复到收敛。这样窄列保住可读宽度，压缩落在本就宽的列上。
  ///
  /// ## 装得下时富余全给末列
  ///
  /// 内容总宽小于容器时（两三列的小表很常见），富余**不按比例摊**：那样会把本来只差
  /// 几十 pt 的两列拉开成一倍差，前面那列空出大片。各列按自己的内容宽定案、富余整块
  /// 给末列，前面的列就都是"刚好够用"的宽度；末列通常是最长的描述性字段，多给它不浪费。
  ///
  /// 下限必须**算进比例本身**，不能靠额外加一条 required 的 `>=` 约束：各行独立布局，
  /// 只有"列宽完全由同一组比例唯一确定"才能保证表头与数据行对齐。加约束那条路在末列
  /// 剩余不足时会与其余列的比例冲突，Auto Layout 断哪条随单元格内容而异，各行就对不齐。
  static func widthsToRatios(
    _ widths: [CGFloat],
    containerWidth: CGFloat? = nil,
    config: InkAppearance.Table? = nil
  ) -> [CGFloat] {
    func equalRatios() -> [CGFloat] {
      let equal = 1.0 / CGFloat(max(widths.count, 1))
      return Array(repeating: equal, count: widths.count)
    }

    let total = widths.reduce(0, +)
    guard total > 0 else { return equalRatios() }
    guard let containerWidth, containerWidth > 0, let config else {
      return widths.map { $0 / total }
    }

    let minWidth = minimumColumnWidth(config: config)
    // 列太多，连下限都排不下：等分。各列一样窄，总比个别列归零可读
    guard minWidth * CGFloat(widths.count) <= containerWidth else {
      return equalRatios()
    }

    // 装得下：各列按内容宽（不低于下限）定案，富余整块给末列。
    //
    // 判据必须是"每一列都没被 columnMaxWidthRatio 压过"。传进来的 widths 已被
    // measureColumnContentWidths 压到容器的 columnMaxWidthRatio，只看它们的和会误判：
    // 400 + 50 的真实需求被压成 179 + 50 = 229，看着装得下，于是富余全给了只要 50 的
    // 末列、而要 400 的首列仍在折行。有列被压过就说明空间本来不够，该走下面的水位填充
    let maxColumnWidth = containerWidth * config.columnMaxWidthRatio
    let anyClamped = widths.contains { $0 >= maxColumnWidth - 0.5 }
    if total <= containerWidth, !anyClamped {
      var allowance = widths.map { max($0, minWidth) }
      let used = allowance.reduce(0, +)
      if used < containerWidth, let last = allowance.indices.last {
        allowance[last] += containerWidth - used
      }
      return allowance.map { $0 / containerWidth }
    }

    var allowance = [CGFloat](repeating: 0, count: widths.count)
    var pending = Array(widths.indices)
    var budget = containerWidth

    // 每轮至少定下一列，故最多 widths.count 轮
    while !pending.isEmpty {
      let pendingTotal = pending.reduce(0) { $0 + widths[$1] }
      guard pendingTotal > 0 else {
        let share = budget / CGFloat(pending.count)
        for index in pending { allowance[index] = share }
        break
      }
      let below = pending.filter { budget * (widths[$0] / pendingTotal) < minWidth }
      guard !below.isEmpty else {
        for index in pending {
          allowance[index] = budget * (widths[index] / pendingTotal)
        }
        break
      }
      for index in below {
        allowance[index] = minWidth
        budget -= minWidth
      }
      pending.removeAll { below.contains($0) }
    }

    return allowance.map { $0 / containerWidth }
  }
}
