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

  /// 建一行并返回各列的 cell 容器。
  ///
  /// 返回 cellViews 而不在内部挂表头点击：命中要读 cell 的实际 frame，而 frame 要等
  /// 约束生效后才有值，故把"谁来处理点击"交给持有行的调用方（见 ``InkTableHeaderRowView``）。
  @discardableResult
  static func makeRow(
    cells: [InkTablePreparedCell],
    isHeader: Bool,
    widthMode: ColumnWidthMode,
    alignments: [Table.ColumnAlignment?],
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
    for (colIndex, cell) in cells.enumerated() {
      let cellView = makeCellView(
        cell: cell,
        isHeader: isHeader,
        columnIndex: colIndex,
        alignments: alignments,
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

    for i in 1..<cellViews.count {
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
    cell: InkTablePreparedCell,
    isHeader: Bool,
    columnIndex: Int,
    alignments: [Table.ColumnAlignment?],
    config: InkAppearance.Table,
    configuration: InkConfiguration,
    sorting: InkTableSorting? = nil
  ) -> UIView {
    let cellView = UIView()

    let baseFont = font(isHeader: isHeader, config: config, configuration: configuration)
    let textColor: UIColor = isHeader ? config.headerColor : config.bodyColor

    let textAlignment: NSTextAlignment
    let alignment = (columnIndex < alignments.count) ? alignments[columnIndex] : nil
    switch alignment {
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
      .paragraphStyle: paragraphStyle,
      .baselineOffset: baselineOffset,
    ], range: fullRange)

    let isSortable = sorting?.sortableColumns.contains(columnIndex) == true

    let textView = InkTableCellTextView(
      attributedText: attrText,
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
    headers: [InkTablePreparedCell],
    rows: [[InkTablePreparedCell]],
    config: InkAppearance.Table,
    configuration: InkConfiguration,
    containerWidth: CGFloat,
    maximumColumnWidth: CGFloat? = nil,
    sortableColumns: Set<Int> = []
  ) -> [CGFloat] {
    let colCount = headers.count
    // 未知容器宽不夹到 1pt 再产出等分比例；正宽到达后再测。
    guard colCount > 0, containerWidth > 0 else { return [] }

    let headerFont = font(isHeader: true, config: config, configuration: configuration)
    let bodyFont = font(isHeader: false, config: config, configuration: configuration)
    let maxColumnWidth = max(1, maximumColumnWidth ?? containerWidth * config.columnMaxWidthRatio)
    var widths: [CGFloat] = Array(repeating: 0, count: colCount)

    for colIndex in 0..<colCount {
      let headerAttr = InkAttributedRenderer.renderInline(
        preparedSource: headers[colIndex].prepared,
        configuration: configuration,
        baseFont: headerFont,
        textColor: config.headerColor,
        fallbackText: headers[colIndex].original
      )
      var headerWidth = ceil(headerAttr.boundingRect(with: CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude), options: .usesLineFragmentOrigin, context: nil).width)
      if sortableColumns.contains(colIndex) {
        headerWidth += InkTableSortArrow.reservedWidth + sortArrowGap
      }
      widths[colIndex] = headerWidth

      for row in rows {
        guard colIndex < row.count else { continue }
        let cell = row[colIndex]
        let cellAttr = InkAttributedRenderer.renderInline(
          preparedSource: cell.prepared,
          configuration: configuration,
          baseFont: bodyFont,
          textColor: config.bodyColor,
          fallbackText: cell.original
        )
        let cellWidth = ceil(cellAttr.boundingRect(with: CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude), options: .usesLineFragmentOrigin, context: nil).width)
        widths[colIndex] = max(widths[colIndex], cellWidth)
      }
      widths[colIndex] = min(widths[colIndex] + config.horizontalPadding * 2, maxColumnWidth)
    }
    return widths
  }

  /// 将内容宽度转化为比例
  static func widthsToRatios(_ widths: [CGFloat]) -> [CGFloat] {
    let total = widths.reduce(0, +)
    guard total > 0 else {
      let equal = 1.0 / CGFloat(max(widths.count, 1))
      return Array(repeating: equal, count: widths.count)
    }
    return widths.map { $0 / total }
  }
}
