import UIKit

/// 表格的一行：各单元格**手动摆 frame**，不走 Auto Layout。
///
/// ## 为什么不用约束
///
/// 列宽在建行之前就已经算定（内容宽 → ``InkTableRenderHelper/layoutWidths(contentWidths:layoutMode:containerWidth:config:)``），
/// 是确定的数。既然确定，各格的位置就能直接算出来，不需要求解器参与。
///
/// 原先每列约 11 条约束（格子的 top/bottom/bottomLimit/leading/width、文字四边内边距、
/// 竖分隔线四边），一张 237 行 11 列的表要解两万多条——Auto Layout 的求解是超线性的。
/// 改手动 frame 后这部分归零，摆放成本是 O(列数) 的纯赋值。
///
/// ## 行高由谁定
///
/// 本视图的 `intrinsicContentSize.height` 报"各格文字高度的最大值 + 上下内边距 + 底边线"，
/// 由承载它的 `UIStackView` 读取。高度只跟列宽与文字有关，列宽变了要调
/// ``updateColumnWidths(_:)``，它会重新测高并失效 intrinsic。
///
/// ## 分隔线
///
/// 底边线与列间线都不建视图，合成一条 path 交给一个 `CAShapeLayer`。
/// 每行省下"列数"个节点与四倍的约束。底边线算进本行行高，故表格整体高度与
/// 原先"行视图 + 独立分隔线视图"逐个相加的结果一致。
@MainActor
final class InkTableRowView: UIView {

  /// 渲染产物。测高要读 `contentWidth` 与 `attributedText`，故一直留着
  private let rendered: [InkRenderedCell]

  /// 各列的单元格视图，按列序
  private var cells: [InkTableCellTextView] = []

  /// 各列宽度（绝对值，含内边距）。手动布局的唯一依据
  private var columnWidths: [CGFloat] = []

  /// 缓存的行高。只在 ``updateColumnWidths(_:)`` 里作废。
  ///
  /// 不监听 `traitCollectionDidChange`：整表渲染锁定在构造时捕获的 `InkRenderEnvironment`
  /// 快照上（见 ``InkTableCellTextView`` 的 `adjustsFontForContentSizeCategory = false`），
  /// 字体与行高都已钉死。trait 变更只经 `InkConfiguration` 重建进入，那会整表重建、行视图
  /// 连同缓存一起换新。若在这里单独按 trait 失效行高、文字却不重排，反而会算出与内容不符的高度
  private var cachedHeight: CGFloat?

  private let config: InkAppearance.Table

  /// 按 Dynamic Type 档位缩放后的行高。测高与渲染产物里的段落样式必须同一个值
  private let scaledLineHeight: CGFloat

  /// 分隔线图层：底边线 + 列间线合成一条 path。
  ///
  /// ## 为什么不用 `draw(_:)`
  ///
  /// `draw` 会按 `bounds` 分配 backing store。表格单元格不限长度，超长内容折行后行高
  /// 可达上万 pt，那一行的 backing store 是 `13360 × 358 × 3x × 4B ≈ 172MB`，直接爆内存。
  /// `CAShapeLayer` 填纯色走 GPU，不占 bitmap，行多高都一样
  private let separatorLayer = CAShapeLayer()

  /// 表头排序配置。非表头行或未配置排序时为 nil
  private let sorting: InkTableSorting?

  /// 各可排序列的箭头，按列下标索引
  private var sortArrows: [Int: InkTableSortArrow] = [:]

  init(
    rendered: [InkRenderedCell],
    isHeader: Bool,
    config: InkAppearance.Table,
    configuration: InkConfiguration,
    sorting: InkTableSorting? = nil
  ) {
    self.rendered = rendered
    self.config = config
    self.scaledLineHeight = configuration.appearance.scaledValue(
      config.lineHeight,
      textStyle: .body,
      compatibleWith: configuration.renderEnvironment.traitCollection
    )
    // 排序只作用于表头：数据行拿着它没有意义，还会让 layoutSubviews 多走一遍
    // 无用的箭头摆放
    self.sorting = isHeader ? sorting : nil
    super.init(frame: .zero)

    if isHeader {
      backgroundColor = config.headerBackgroundColor
    }
    separatorLayer.fillColor = config.separatorColor.cgColor
    layer.addSublayer(separatorLayer)

    // 行高只认自己测出来的那个数，不接受栈的分配。
    //
    // 承载行的 UIStackView 是 alignment = .fill，会把自身高度分摊给各 arranged
    // subview。原先行内有一整套约束（格子顶底 + 内边距）顶着，分摊不动；现在行内是
    // 手动 frame，只剩 intrinsicContentSize 这一个依据，不把两个优先级提到 required，
    // 行会被拉高或压扁，表现为分隔线错位
    setContentHuggingPriority(.required, for: .vertical)
    setContentCompressionResistancePriority(.required, for: .vertical)

    cells = rendered.enumerated().map { index, cell in
      let view = InkTableCellTextView(
        attributedText: cell.attributedText,
        linkColor: configuration.appearance.link.color,
        linkTapHandler: configuration.linkTapHandler,
        contentInset: cellInset(forColumn: index)
      )
      if self.sorting?.sortableColumns.contains(index) == true {
        // 可排序表头格的点击要整格生效。UITextView 可选中、会参与手势竞争，
        // 把它从触摸链里摘出去，点击才稳定落到本行上。
        // 代价是该列表头的文字不可选、其中的链接点不了——排序列的表头是标签而非内容，
        // 这个取舍只影响显式配置为可排序的列
        view.isUserInteractionEnabled = false
      }
      addSubview(view)
      return view
    }
    setupSortArrowsIfNeeded()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  /// 单元格内边距。
  ///
  /// 可排序的表头格右侧要多让出箭头的宽度——文字区真正排除箭头区，长标题会折行
  /// 而不是钻到箭头底下。测宽侧用同一个加码（见 `measureColumnContentWidths` 的
  /// `sortableColumns`），两边不一致就会把表头文字挤到换行
  private func cellInset(forColumn index: Int) -> UIEdgeInsets {
    var right = config.horizontalPadding
    if sorting?.sortableColumns.contains(index) == true {
      right += InkTableSortArrow.reservedWidth + InkTableRenderHelper.sortArrowGap
    }
    return UIEdgeInsets(
      top: config.verticalPadding,
      left: config.horizontalPadding,
      bottom: config.verticalPadding,
      right: right
    )
  }

  /// 给可排序列建箭头并挂整行点击。
  ///
  /// 点击区是**整个表头格**而非箭头本身：箭头只有 10pt 宽，手指按不准
  private func setupSortArrowsIfNeeded() {
    guard let sorting, !sorting.sortableColumns.isEmpty else { return }
    for index in sorting.sortableColumns where index < rendered.count {
      let arrow = InkTableSortArrow(
        activeColor: config.headerColor,
        inactiveColor: config.headerColor.withAlphaComponent(0.35)
      )
      arrow.apply(order: sorting.order(forColumn: index))
      // 未结束吐字时整体压暗，表示现在点不了
      arrow.alpha = sorting.isInteractive ? 1 : InkTableSortArrow.disabledAlpha
      addSubview(arrow)
      sortArrows[index] = arrow
    }
    guard sorting.isInteractive else { return }
    let tap = UITapGestureRecognizer()
    tap.addTarget(self, action: #selector(headerTapped(_:)))
    addGestureRecognizer(tap)
  }

  /// 按点击横坐标反查列下标，再回调给调用方。
  ///
  /// 命中用 `layoutSubviews` 已摆好的 `cells[].frame`（末列拉宽那一口径已包含在内），
  /// 只比横坐标、不限纵向，整格可点。tap 永远发生在布局之后，frame 是权威值，不再
  /// 另算一遍列的 x 范围——摆 frame 与命中两处由此不会漂移
  @objc private func headerTapped(_ gesture: UITapGestureRecognizer) {
    guard let sorting, sorting.isInteractive else { return }
    let x = gesture.location(in: self).x
    for (index, cell) in cells.enumerated() where x >= cell.frame.minX && x < cell.frame.maxX {
      guard sorting.sortableColumns.contains(index) else { return }
      sorting.onHeaderTap?(index)
      return
    }
  }

  // MARK: - 列宽

  /// 换一组列宽。**所有行必须用同一组**，否则表头与数据行对不齐。
  ///
  /// 流式表追加新行时若某列变宽，已渲染的行全部走这里同步——手动 frame 下这是一次
  /// 纯赋值，不像约束那样要拆了重建
  func updateColumnWidths(_ widths: [CGFloat]) {
    guard widths != columnWidths else { return }
    columnWidths = widths
    cachedHeight = nil
    invalidateIntrinsicContentSize()
    // 列间线位置随列宽变，由 layoutSubviews 一并更新
    setNeedsLayout()
  }

  // MARK: - 高度

  /// 行高 = 各格文字高度的最大值 + 上下内边距 + 底边分隔线。
  ///
  /// 文字高度按**该列的实际文字区宽度**测（列宽减去左右内边距），与显示用的 TextKit
  /// 配置一致，所以测出来就是排出来的。
  private func computeHeight() -> CGFloat {
    guard !columnWidths.isEmpty else { return 0 }
    var maxTextHeight: CGFloat = 0
    for (index, cell) in rendered.enumerated() where index < columnWidths.count {
      let inset = cellInset(forColumn: index)
      let textWidth = max(columnWidths[index] - inset.left - inset.right, 1)
      // 空格子不占高度。内容宽为 0 的格子不单独判会被算成一个行高，整行空的表就被撑开
      let contentWidth = cell.contentWidth
      if contentWidth <= 0 { continue }
      // 装得下就是单行，高度必然是行高，不必排版。
      //
      // contentWidth 是渲染那一刻按无限宽量出来的裸内容宽，不超过文字区宽度就不会折行；
      // 而行高被 minimumLineHeight/maximumLineHeight 钉成 scaledLineHeight，单行高度是
      // 确定的。这一跳很要紧：表格里绝大多数格子是单行，逐格排版会是上千次 ensureLayout
      if contentWidth <= textWidth {
        maxTextHeight = max(maxTextHeight, scaledLineHeight)
        continue
      }
      // 折行的格子才真排一次，用共享测量器，不建视图
      maxTextHeight = max(
        maxTextHeight,
        InkTableRenderHelper.textHeight(of: cell.attributedText, forWidth: textWidth)
      )
    }
    return ceil(maxTextHeight + config.verticalPadding * 2) + config.separatorThickness
  }

  /// 内容区高度：行高减去底边分隔线。各格摆在这个高度里
  private var contentHeight: CGFloat {
    max(bounds.height - config.separatorThickness, 0)
  }

  override var intrinsicContentSize: CGSize {
    if cachedHeight == nil {
      cachedHeight = computeHeight()
    }
    return CGSize(width: UIView.noIntrinsicMetric, height: cachedHeight ?? 0)
  }

  // MARK: - 布局

  override func layoutSubviews() {
    super.layoutSubviews()
    updateSeparators()
    guard !columnWidths.isEmpty else { return }
    let height = contentHeight
    var x: CGFloat = 0
    for (index, cell) in cells.enumerated() {
      var width = index < columnWidths.count ? columnWidths[index] : 0
      // 末列吃掉行宽与列宽之和的差额。
      //
      // 原先末格靠 trailing 约束撑满，手动摆就得自己补：scroll 模式下容器被要求
      // "不小于滚动视图可视宽"，窄表会被拉宽，不补的话末列右边会空出一块、表格右框
      // 与内容之间露出缝。只会变宽不会变窄，所以不影响已算好的行高
      if index == cells.count - 1 {
        width = max(width, bounds.width - x)
      }
      cell.frame = CGRect(x: x, y: 0, width: width, height: height)
      // 箭头贴该列右边缘。摆在这里而不是 cell 内部：cell 是 TextView，
      // 往里塞子视图会被它的文字布局影响
      if let arrow = sortArrows[index] {
        let size = arrow.intrinsicContentSize
        arrow.frame = CGRect(
          x: x + width - config.horizontalPadding - size.width,
          y: sortArrowTop(forHeight: size.height),
          width: size.width,
          height: size.height
        )
      }
      x += width
    }
  }

  /// 箭头的纵向起点：与表头文字的**墨迹**居中对齐，不是与行盒居中对齐。
  ///
  /// 两者不是一回事。`config.lineHeight` 比字体自然行高高一截，TextKit 把这段差额垫在
  /// 文字上方——基线落在行盒内偏下处，而非行盒中线。按行盒居中摆的箭头因此比文字高一截。
  ///
  /// 取基线实测值，再按 ascender / descender 反推字形的垂直范围（中文字形大致占满这一段）
  /// 取其中线。字号、行高、内边距变了都能自洽，不写死偏移量。取不到字体或基线时退回行盒居中
  private func sortArrowTop(forHeight height: CGFloat) -> CGFloat {
    let fallback = (contentHeight - height) / 2
    guard let cell = rendered.first(where: { $0.attributedText.length > 0 }),
          let font = cell.attributedText
            .attribute(.font, at: 0, effectiveRange: nil) as? UIFont,
          let baselineInLine = InkTableRenderHelper
            .firstBaselineOffset(of: cell.attributedText)
    else { return fallback }

    let baseline = config.verticalPadding + baselineInLine
    let inkCenter = baseline - (font.ascender + font.descender) / 2
    return inkCenter - height / 2
  }

  // MARK: - 分隔线

  /// 底边线 + 列间线合成一条 path 交给 `separatorLayer`。
  private func updateSeparators() {
    let thickness = config.separatorThickness
    let path = CGMutablePath()
    // 底边线。最后一行的底线与容器下边框重合，视觉上无差别
    path.addRect(CGRect(x: 0, y: bounds.height - thickness, width: bounds.width, height: thickness))
    // 列间线：每列左边界一条，首列不画（那是表格外框）。
    // 只画到内容区底部，不与底边线叠出一个小方块
    if rendered.count > 1, !columnWidths.isEmpty {
      var x: CGFloat = 0
      for width in columnWidths.dropLast() {
        x += width
        path.addRect(CGRect(x: x, y: 0, width: thickness, height: contentHeight))
      }
    }
    // 关掉隐式动画：本方法在 layoutSubviews 里调，而布局可能发生在动画块中
    // （流式表追加行就会）。图层属性默认跟随动画上下文，不关的话分隔线会从旧位置滑过来
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    separatorLayer.frame = bounds
    separatorLayer.path = path
    CATransaction.commit()
  }
}
