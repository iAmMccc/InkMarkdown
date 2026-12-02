import UIKit
import Markdown

// MARK: - 内部公共渲染工具

/// 表格行/单元格/分割线的共享构建逻辑，供 InkTableBlockView 和 InkStreamTableView 复用。
@MainActor enum InkTableRenderHelper {

  /// 列宽分配方式
  enum ColumnWidthMode {
    /// 按比例分配（wrap 模式）
    case ratio([CGFloat])
    /// 固定像素宽度（scroll 模式）
    case fixed([CGFloat])
  }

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
  /// 每次新建三件套而非复用一份静态的：测量可能发生在后台解析队列上，共享
  /// `NSTextStorage` 要加锁，而这里的开销只在列宽失效时付一次。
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

    let inlineAttr = InkAttributedRenderer.renderInline(
      preparedSource: cell.prepared,
      configuration: configuration,
      baseFont: baseFont,
      textColor: textColor,
      fallbackText: cell.original
    )
    let attrText = NSMutableAttributedString(attributedString: inlineAttr)
    let fullRange = NSRange(location: 0, length: attrText.length)
    attrText.addAttributes([
      .paragraphStyle: measuringStyle,
      .baselineOffset: baselineOffset,
    ], range: fullRange)

    // 先按测宽口径量，再换成显示用的对齐：两者只差 alignment，
    // 字体 / 字形 / baselineOffset 完全同一份，仍是"按它量、用它排"
    let contentWidth = measureContentWidth(attrText)
    if textAlignment != .left {
      attrText.addAttribute(.paragraphStyle, value: paragraphStyle, range: fullRange)
    }

    return InkRenderedCell(attributedText: attrText, contentWidth: contentWidth)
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

  /// 建一行并返回各列的 cell 容器。
  ///
  /// 返回 cellViews 而不在内部挂表头点击：命中要读 cell 的实际 frame，而 frame 要等
  /// 约束生效后才有值，故把"谁来处理点击"交给持有行的调用方（见 ``InkTableHeaderRowView``）。
  @discardableResult
  static func makeRow(
    rendered: [InkRenderedCell],
    isHeader: Bool,
    widthMode: ColumnWidthMode,
    config: InkAppearance.Table,
    configuration: InkConfiguration,
    sorting: InkTableSorting? = nil,
    rowContainer: UIView
  ) -> [UIView] {
    if isHeader {
      rowContainer.backgroundColor = config.headerBackgroundColor
    }
    // 排序只作用于表头；数据行传 nil，免得每个 cell 再判一次
    let rowSorting = isHeader ? sorting : nil

    var cellViews: [UIView] = []
    for (colIndex, cell) in rendered.enumerated() {
      let cellView = makeCellView(
        rendered: cell,
        columnIndex: colIndex,
        config: config,
        configuration: configuration,
        sorting: rowSorting
      )
      cellView.translatesAutoresizingMaskIntoConstraints = false
      rowContainer.addSubview(cellView)
      cellViews.append(cellView)
    }

    for (colIndex, cellView) in cellViews.enumerated() {
      let top = cellView.topAnchor.constraint(equalTo: rowContainer.topAnchor)
      let bottom = cellView.bottomAnchor.constraint(equalTo: rowContainer.bottomAnchor)
      bottom.priority = .defaultHigh
      let bottomLimit = cellView.bottomAnchor.constraint(lessThanOrEqualTo: rowContainer.bottomAnchor)
      NSLayoutConstraint.activate([top, bottom, bottomLimit])

      if colIndex == 0 {
        cellView.leadingAnchor.constraint(equalTo: rowContainer.leadingAnchor).isActive = true
      } else {
        cellView.leadingAnchor.constraint(equalTo: cellViews[colIndex - 1].trailingAnchor).isActive = true
      }
      if colIndex == cellViews.count - 1 {
        cellView.trailingAnchor.constraint(equalTo: rowContainer.trailingAnchor).isActive = true
      }

      switch widthMode {
      case .ratio(let ratios):
        if colIndex < ratios.count && colIndex < cellViews.count - 1 {
          cellView.widthAnchor.constraint(equalTo: rowContainer.widthAnchor, multiplier: ratios[colIndex]).isActive = true
        }
      case .fixed(let widths):
        if colIndex < widths.count && colIndex < cellViews.count - 1 {
          let wc = cellView.widthAnchor.constraint(equalToConstant: widths[colIndex])
          wc.priority = .required
          wc.isActive = true
        }
      }
    }

    // 列间线：首列左边是表格外框，故从第二列起。空行不进这个循环——
    // `1..<0` 构不出 Range，会直接崩
    for i in stride(from: 1, to: cellViews.count, by: 1) {
      let vLine = UIView()
      vLine.backgroundColor = config.separatorColor
      vLine.translatesAutoresizingMaskIntoConstraints = false
      rowContainer.addSubview(vLine)
      NSLayoutConstraint.activate([
        vLine.leadingAnchor.constraint(equalTo: cellViews[i].leadingAnchor),
        vLine.topAnchor.constraint(equalTo: rowContainer.topAnchor),
        vLine.bottomAnchor.constraint(equalTo: rowContainer.bottomAnchor),
        vLine.widthAnchor.constraint(equalToConstant: config.separatorThickness),
      ])
    }

    return cellViews
  }

  static func makeCellView(
    rendered: InkRenderedCell,
    columnIndex: Int,
    config: InkAppearance.Table,
    configuration: InkConfiguration,
    sorting: InkTableSorting? = nil
  ) -> UIView {
    let cellView = UIView()
    let isSortable = sorting?.sortableColumns.contains(columnIndex) == true

    let textView = InkTableCellTextView(
      attributedText: rendered.attributedText,
      linkColor: configuration.appearance.link.color,
      linkTapHandler: configuration.linkTapHandler
    )
    textView.translatesAutoresizingMaskIntoConstraints = false
    if isSortable {
      // 可排序表头格的点击要整格生效。UITextView 可选中、会参与手势竞争，
      // 把它从触摸链里摘出去，点击才稳定落到表头行上（见 InkTableHeaderRowView）。
      // 代价是该列表头的文字不可选、其中的链接点不了——排序列的表头是标签而非内容，
      // 这个取舍只影响显式配置为可排序的列。
      textView.isUserInteractionEnabled = false
    }
    textView.setContentCompressionResistancePriority(.required, for: .vertical)
    textView.setContentHuggingPriority(.required, for: .vertical)

    cellView.addSubview(textView)
    // 可排序列在文字右侧留出箭头的位置；测宽侧用同一个加码（见 measureColumnContentWidths），
    // 两边不一致就会把表头文字挤到换行
    let textTrailingInset = isSortable
      ? config.horizontalPadding + InkTableSortArrow.reservedWidth + sortArrowGap
      : config.horizontalPadding
    NSLayoutConstraint.activate([
      textView.leadingAnchor.constraint(equalTo: cellView.leadingAnchor, constant: config.horizontalPadding),
      textView.trailingAnchor.constraint(equalTo: cellView.trailingAnchor, constant: -textTrailingInset),
      textView.topAnchor.constraint(equalTo: cellView.topAnchor, constant: config.verticalPadding),
      textView.bottomAnchor.constraint(equalTo: cellView.bottomAnchor, constant: -config.verticalPadding),
    ])

    if isSortable, let sorting {
      let arrow = InkTableSortArrow(
        activeColor: config.headerColor,
        inactiveColor: config.headerColor.withAlphaComponent(0.35)
      )
      arrow.apply(order: sorting.order(forColumn: columnIndex))
      // 未结束吐字时整体压暗，表示现在点不了
      arrow.alpha = sorting.isInteractive ? 1 : InkTableSortArrow.disabledAlpha
      arrow.translatesAutoresizingMaskIntoConstraints = false
      cellView.addSubview(arrow)
      let size = arrow.intrinsicContentSize
      NSLayoutConstraint.activate([
        arrow.trailingAnchor.constraint(equalTo: cellView.trailingAnchor, constant: -config.horizontalPadding),
        arrow.centerYAnchor.constraint(equalTo: cellView.centerYAnchor),
        arrow.widthAnchor.constraint(equalToConstant: size.width),
        arrow.heightAnchor.constraint(equalToConstant: size.height),
      ])
    }

    return cellView
  }



  static func makeSeparator(config: InkAppearance.Table) -> UIView {
    let separator = UIView()
    separator.backgroundColor = config.separatorColor
    separator.translatesAutoresizingMaskIntoConstraints = false
    separator.heightAnchor.constraint(equalToConstant: config.separatorThickness).isActive = true
    return separator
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
