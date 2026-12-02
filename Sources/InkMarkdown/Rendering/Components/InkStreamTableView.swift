import UIKit
import Markdown

// MARK: - 流式表格视图（SSE 逐行渲染）

/// 支持 SSE 流式吐字场景的表格视图。
///
/// 使用方式：
/// ```swift
/// let tableView = InkStreamTableView(configuration: myConfiguration)
///
/// // SSE 收到表头行时
/// tableView.setHeaders(["序号", "股东名称", "持股比例"])
///
/// // SSE 每收到一行数据时
/// tableView.appendRow(["1", "镇立新", "32.25%"])
/// tableView.appendRow(["2", "罗希平", "6.84%"])
/// ```
public final class InkStreamTableView: UIView {

  private let config: InkAppearance.Table
  private let configuration: InkConfiguration
  private let layoutMode: InkTableLayoutMode
  private var presentation: InkTablePresentation
  private var lastSnapshot: InkTableLayoutSnapshot?

  private var contentStack: UIStackView!
  private var isRebuildingForWidth = false

  /// scroll 模式下横向内容宽度的约束。列宽变化时跟着更新
  private var scrollContentWidthConstraint: NSLayoutConstraint?

  /// 行数变化时回调（用于通知外部更新 cell 高度）
  public var onHeightChange: (() -> Void)?

  /// 表头排序配置。nil（默认）时表头无箭头、不可点。
  ///
  /// 流式进行中把 ``InkTableSorting/isInteractive`` 置 false，箭头置灰且不响应点击——
  /// 那时数据还在追加，让用户排序会排到一半又来新行。吐字结束后置 true 即可。
  /// 赋值后已渲染的表头会立即重建以反映新状态。
  public var sorting: InkTableSorting? {
    didSet {
      presentation.sortableColumns = sorting?.sortableColumns ?? []
      // 箭头占位会改列宽，拿旧 snapshot 重建会把表头文字挤到换行，故先重算列布局
      guard lastSnapshot?.hasColumnLayout == true else { return }
      let contentWidth = currentLayoutContentWidth
      guard contentWidth > 0 else { return }
      let snapshot = presentation.layout(contentWidth: contentWidth)
      lastSnapshot = snapshot
      guard snapshot.hasColumnLayout else { return }
      // 箭头与交互态都在表头行里，只有它要重建；数据行同步新列宽即可
      replaceHeaderRow(from: snapshot)
      syncColumnWidths(snapshot.layoutWidths)
      onHeightChange?()
    }
  }

  public init(layoutMode: InkTableLayoutMode = .wrap, configuration: InkConfiguration = .standard) {
    self.layoutMode = layoutMode
    self.config = configuration.appearance.table
    self.configuration = configuration
    self.presentation = InkTablePresentation(layoutMode: layoutMode, configuration: configuration)
    super.init(frame: .zero)
    setupContainer()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  public override func layoutSubviews() {
    super.layoutSubviews()
    guard !isRebuildingForWidth, lastSnapshot != nil, bounds.width > 0 else { return }
    let contentWidth = InkTableRenderHelper.contentWidth(for: self, config: config)
    guard contentWidth > 0 else { return }

    let pendingLayout = lastSnapshot?.hasColumnLayout != true
    if layoutMode == .wrap {
      // wrap：首轮正宽或宽度变化才重建。scroll 内容保持自然宽度，仅补做未知宽后的首次布局。
      guard pendingLayout || abs(contentWidth - (lastSnapshot?.contentWidth ?? 0)) > 0.5 else { return }
    } else if !pendingLayout {
      return
    }

    // 宽度变化只重算列布局；不调用 onHeightChange，避免在布局栈中递归触发宿主尺寸失效。
    isRebuildingForWidth = true
    defer { isRebuildingForWidth = false }
    let snapshot = presentation.layout(contentWidth: contentWidth)
    lastSnapshot = snapshot
    if pendingLayout || rowViews.isEmpty {
      // 首次拿到正宽，行视图还没建
      rebuildAllRows(from: snapshot)
    } else {
      // 宿主宽变化只换一组列宽，不重建：行高随之失效，由各行自己重测
      syncColumnWidths(snapshot.layoutWidths)
    }
  }

  // MARK: - Public API

  /// 设置表头（仅调用一次，后续调用会忽略）。
  ///
  /// 宿主内容宽未知时只接纳表头与参考行，不建列、不触发 `onHeightChange`；
  /// 真实宽到达后再布局。第二次调用仍忽略，避免丢失已接纳内容。
  /// - Parameters:
  ///   - headers: 表头文字
  ///   - alignments: 列对齐方式
  ///   - referenceRows: 用于列宽计算的参考数据（不会渲染），传入全部行数据可获得最优列宽
  public func setHeaders(_ headers: [String], alignments: [Table.ColumnAlignment?] = [], referenceRows: [[String]] = []) {
    setHeaders(
      headers,
      alignments: alignments,
      referenceRows: referenceRows,
      contentWidth: InkTableRenderHelper.contentWidth(for: self, config: config)
    )
  }

  /// 按指定内容宽接纳表头。`contentWidth <= 0` 时只保存数据。
  func setHeaders(
    _ headers: [String],
    alignments: [Table.ColumnAlignment?] = [],
    referenceRows: [[String]] = [],
    contentWidth: CGFloat
  ) {
    guard let snapshot = presentation.setHeaders(
      headers.map { .raw($0) },
      referenceRows: referenceRows.map { row in row.map { .raw($0) } },
      alignments: alignments,
      contentWidth: contentWidth
    ) else {
      return
    }
    lastSnapshot = snapshot
    guard snapshot.hasColumnLayout else { return }
    contentStack.addArrangedSubview(makeHeaderRow(from: snapshot))
    // 表头行自己已拿到列宽，这里是为了把 scroll 模式的横向内容宽一并钉上——
    // 不然在第一行数据到达前，容器宽还是 0（低优先级），表头末列会被拉到可视宽
    syncColumnWidths(snapshot.layoutWidths)
    onHeightChange?()
  }

  /// 追加一行数据（SSE 每吐出一行时调用）
  /// 自动忽略 Markdown 分隔行（如 `---`、`:---`、`---:`、`:---:`）
  ///
  /// 未知宽时只接纳行数据，不建列、不触发 `onHeightChange`。
  public func appendRow(_ cells: [String]) {
    appendRow(cells, contentWidth: currentLayoutContentWidth)
  }

  /// 按指定内容宽追加行。`contentWidth <= 0` 时只保存数据。
  func appendRow(_ cells: [String], contentWidth: CGFloat) {
    guard let snapshot = presentation.appendRow(
      cells.map { .raw($0) },
      contentWidth: contentWidth
    ) else {
      return
    }
    lastSnapshot = snapshot
    guard snapshot.hasColumnLayout else { return }

    switch snapshot.update {
    case .fullRebuild, .appendRow:
      guard let row = snapshot.renderedRows.last else { break }
      if snapshot.update == .fullRebuild {
        // 扩列不再整表重建：已建好的行原地换一组列宽，只有新行要建，其余行的视图实例、
        // 渲染产物与手势全部保留（见 syncColumnWidths）。
        //
        // 先确认视图与已接纳的行是对齐的：rowViews 含表头，它占掉的那一个正好被
        // "新行还没建"抵消，故对齐时两数相等。对不上（典型是未知宽阶段攒了多行、
        // 正宽到达前一个视图都没建）就老实重建
        guard rowViews.count == snapshot.renderedRows.count else {
          rebuildAllRows(from: snapshot)
          break
        }
        syncColumnWidths(snapshot.layoutWidths)
      }
      appendRowView(rendered: row, layoutWidths: snapshot.layoutWidths)
    case .none:
      break
    }
    onHeightChange?()
  }

  /// 当前已渲染的行数
  public var rowCount: Int { presentation.rows.count }

  /// 已按已知内容宽完成列布局。未知宽接纳阶段为 `false`。
  var hasColumnLayout: Bool { lastSnapshot?.hasColumnLayout ?? false }

  var layoutSnapshot: InkTableLayoutSnapshot? { lastSnapshot }

  private var currentLayoutContentWidth: CGFloat {
    if let snapshot = lastSnapshot, snapshot.hasColumnLayout {
      return snapshot.contentWidth
    }
    return InkTableRenderHelper.contentWidth(for: self, config: config)
  }

  // MARK: - Setup

  private func setupContainer() {
    let stack = UIStackView()
    stack.axis = .vertical
    stack.spacing = 0
    stack.alignment = .fill
    contentStack = stack

    switch layoutMode {
    case .wrap:
      setupWrapContainer(stack: stack)
    case .scroll:
      setupScrollContainer(stack: stack)
    }

    if config.enableLongPressCopy {
      let gesture = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
      addGestureRecognizer(gesture)
    }
  }

  private func setupWrapContainer(stack: UIStackView) {
    let container = InkTableRenderHelper.makeContainer(config: config)

    addSubview(container)
    container.translatesAutoresizingMaskIntoConstraints = false
    NSLayoutConstraint.activate([
      container.topAnchor.constraint(equalTo: topAnchor),
      container.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -config.verticalInset),
      container.leadingAnchor.constraint(equalTo: leadingAnchor, constant: config.horizontalInset),
      container.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -config.horizontalInset),
    ])

    container.addSubview(stack)
    stack.translatesAutoresizingMaskIntoConstraints = false
    NSLayoutConstraint.activate([
      stack.topAnchor.constraint(equalTo: container.topAnchor),
      stack.bottomAnchor.constraint(equalTo: container.bottomAnchor),
      stack.leadingAnchor.constraint(equalTo: container.leadingAnchor),
      stack.trailingAnchor.constraint(equalTo: container.trailingAnchor),
    ])
  }

  private func setupScrollContainer(stack: UIStackView) {
    let scrollView = UIScrollView()
    scrollView.showsHorizontalScrollIndicator = true
    scrollView.showsVerticalScrollIndicator = false
    scrollView.alwaysBounceHorizontal = true
    scrollView.alwaysBounceVertical = false
    scrollView.translatesAutoresizingMaskIntoConstraints = false
    addSubview(scrollView)
    NSLayoutConstraint.activate([
      scrollView.topAnchor.constraint(equalTo: topAnchor),
      scrollView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -config.verticalInset),
      scrollView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: config.horizontalInset),
      scrollView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -config.horizontalInset),
    ])

    let container = InkTableRenderHelper.makeContainer(config: config)
    scrollView.addSubview(container)
    container.translatesAutoresizingMaskIntoConstraints = false
    NSLayoutConstraint.activate([
      container.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
      container.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
      container.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
      container.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
      container.heightAnchor.constraint(equalTo: scrollView.frameLayoutGuide.heightAnchor),
      container.widthAnchor.constraint(greaterThanOrEqualTo: scrollView.frameLayoutGuide.widthAnchor),
    ])

    // 容器宽 = 各列宽之和（列宽确定后由 syncColumnWidths 填上）。
    // 行内手动摆 frame、不报固有宽度，横向滚动范围必须显式钉。
    // 优先级降一档，让上面"不小于可视宽"在窄表时取胜
    let widthConstraint = container.widthAnchor.constraint(equalToConstant: 0)
    widthConstraint.priority = .defaultHigh
    widthConstraint.isActive = true
    scrollContentWidthConstraint = widthConstraint

    container.addSubview(stack)
    stack.translatesAutoresizingMaskIntoConstraints = false
    NSLayoutConstraint.activate([
      stack.topAnchor.constraint(equalTo: container.topAnchor),
      stack.bottomAnchor.constraint(equalTo: container.bottomAnchor),
      stack.leadingAnchor.constraint(equalTo: container.leadingAnchor),
      stack.trailingAnchor.constraint(equalTo: container.trailingAnchor),
    ])
  }

  /// 当前栈里的行视图（含表头），按显示顺序。列宽同步要遍历它
  private var rowViews: [InkTableRowView] {
    contentStack.arrangedSubviews.compactMap { $0 as? InkTableRowView }
  }

  /// 建表头行。排序箭头与点击由行视图自己管
  private func makeHeaderRow(from snapshot: InkTableLayoutSnapshot) -> InkTableRowView {
    let headerRow = InkTableRowView(
      rendered: snapshot.renderedHeaders,
      isHeader: true,
      config: config,
      configuration: configuration,
      sorting: sorting
    )
    headerRow.updateColumnWidths(snapshot.layoutWidths)
    return headerRow
  }

  /// 原地换掉表头行，数据行不动。排序状态变化走这里
  private func replaceHeaderRow(from snapshot: InkTableLayoutSnapshot) {
    contentStack.arrangedSubviews.first?.removeFromSuperview()
    contentStack.insertArrangedSubview(makeHeaderRow(from: snapshot), at: 0)
  }

  private func appendRowView(rendered: [InkRenderedCell], layoutWidths: [CGFloat]) {
    let rowView = InkTableRowView(
      rendered: rendered,
      isHeader: false,
      config: config,
      configuration: configuration
    )
    rowView.updateColumnWidths(layoutWidths)
    contentStack.addArrangedSubview(rowView)
  }

  /// 把新的列宽同步给**所有**已建好的行。
  ///
  /// ## 为什么不再整表重建
  ///
  /// 原先走 `rebuildAllRows`：摘掉全部行、用缓存的渲染产物重新建视图。行内是
  /// Auto Layout 的时候只能这样——列宽写在约束里，改宽度就得拆约束重建。
  ///
  /// 改手动 frame 后列宽只是 ``InkTableRowView`` 的一个数组，同步它是 O(行数) 的纯赋值。
  /// 流式表每吐几行就可能扩列，这个差别在长表上就是"卡住"与"无感"的区别。
  ///
  /// **必须同步全部行**，不能只改新行：所有行共用一组列宽才能对齐
  private func syncColumnWidths(_ widths: [CGFloat]) {
    guard !widths.isEmpty else { return }
    rowViews.forEach { $0.updateColumnWidths(widths) }
    // 容器宽 = 各列宽之和。原先靠行内各格的约束链撑出来，现在行内手动摆 frame、
    // 不报固有宽度，必须显式钉
    scrollContentWidthConstraint?.constant = widths.reduce(0, +)
  }

  private func rebuildAllRows(from snapshot: InkTableLayoutSnapshot) {
    contentStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
    contentStack.addArrangedSubview(makeHeaderRow(from: snapshot))
    for row in snapshot.renderedRows {
      appendRowView(rendered: row, layoutWidths: snapshot.layoutWidths)
    }
    scrollContentWidthConstraint?.constant = snapshot.layoutWidths.reduce(0, +)
  }

  // MARK: - 长按复制

  @objc private func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
    guard gesture.state == .began else { return }
    let headers = lastSnapshot?.originalHeaders ?? presentation.headers.map(\.original)
    let rows = lastSnapshot?.originalRows ?? presentation.rows.map { $0.map(\.original) }
    UIPasteboard.general.string = InkTableRenderHelper.buildPlainText(headers: headers, rows: rows)
    InkTableRenderHelper.showCopyFeedback(on: self, config: config)
  }
}
