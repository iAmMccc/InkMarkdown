import UIKit
import Markdown

// 表格的静态视图（内部实现）：一次性接纳全部数据、测列宽、建行并摆进 UIStackView。
// wrap 模式套圆角容器，scroll 模式外加横向 UIScrollView；每行是一个 InkTableRowView。

/// 静态表格视图：数据一次接纳，按容器宽测列宽后建行，支持 wrap/scroll 两种布局与长按复制。
final class InkTableBlockView: UIView {

  private var presentation: InkTablePresentation
  private var layoutMode: InkTableLayoutMode
  private var config: InkAppearance.Table
  private var configuration: InkConfiguration
  private var sorting: InkTableSorting?

  private var contentRoot: UIView?
  private var contentStack: UIStackView?
  private var copyGestureRecognizer: UILongPressGestureRecognizer?
  private var lastMeasuredContentWidth: CGFloat = 0
  private var layoutContentWidthOverride: CGFloat?
  private var isRebuildingForWidth = false
  private var lastSnapshot: InkTableLayoutSnapshot?

  /// scroll 模式下横向内容宽度的约束。列宽变化时跟着更新
  private var scrollContentWidthConstraint: NSLayoutConstraint?

  init(
    headerSources: [InkTableCellSource],
    rowSources: [[InkTableCellSource]],
    alignments: [Table.ColumnAlignment?],
    layoutMode: InkTableLayoutMode,
    config: InkAppearance.Table,
    configuration: InkConfiguration,
    sorting: InkTableSorting? = nil
  ) {
    self.layoutMode = layoutMode
    self.config = config
    self.configuration = configuration
    self.sorting = sorting
    self.presentation = InkTablePresentation(
      layoutMode: layoutMode,
      config: config,
      configuration: configuration
    )
    self.presentation.sortableColumns = sorting?.sortableColumns ?? []
    super.init(frame: .zero)
    accept(headerSources: headerSources, rowSources: rowSources, alignments: alignments)
    setup()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    guard !isRebuildingForWidth, bounds.width > 0 else { return }
    let contentWidth = InkTableColumnLayout.contentWidth(for: self, config: config)
    guard contentWidth > 0 else { return }
    let pendingLayout = lastSnapshot?.hasColumnLayout != true
    if layoutMode == .wrap {
      guard pendingLayout || abs(contentWidth - lastMeasuredContentWidth) > 0.5 else { return }
    } else if !pendingLayout {
      return
    }
    rebuildLayout(forContentWidth: contentWidth)
  }

  override func sizeThatFits(_ size: CGSize) -> CGSize {
    let targetWidth = InkDisplayMetrics.resolvedMeasurementWidth(
      proposal: size.width,
      bounds: bounds.width
    )
    guard targetWidth > 0 else {
      return CGSize(width: UIView.noIntrinsicMetric, height: UIView.noIntrinsicMetric)
    }
    let requestedContentWidth = max(1, targetWidth - config.horizontalInset * 2)
    let pendingLayout = lastSnapshot?.hasColumnLayout != true
    if pendingLayout || (layoutMode == .wrap && abs(requestedContentWidth - lastMeasuredContentWidth) > 0.5) {
      rebuildLayout(forContentWidth: requestedContentWidth)
    }
    let availableWidth = max(0, targetWidth - config.horizontalInset * 2)
    guard let stack = contentStack else {
      return CGSize(width: targetWidth, height: config.verticalInset)
    }

    let fitting: CGSize
    switch layoutMode {
    case .wrap:
      fitting = stack.systemLayoutSizeFitting(
        CGSize(width: availableWidth, height: UIView.layoutFittingCompressedSize.height),
        withHorizontalFittingPriority: .required,
        verticalFittingPriority: .fittingSizeLevel
      )
    case .scroll:
      fitting = stack.systemLayoutSizeFitting(
        CGSize(width: UIView.layoutFittingCompressedSize.width, height: UIView.layoutFittingCompressedSize.height),
        withHorizontalFittingPriority: .fittingSizeLevel,
        verticalFittingPriority: .fittingSizeLevel
      )
    }
    return CGSize(width: targetWidth, height: fitting.height + config.verticalInset)
  }

  override var intrinsicContentSize: CGSize {
    sizeThatFits(CGSize(width: bounds.width > 0 ? bounds.width : UIView.noIntrinsicMetric, height: .greatestFiniteMagnitude))
  }
}

// MARK: - 内容接纳与重建

extension InkTableBlockView {

  func apply(
    headerSources: [InkTableCellSource],
    rowSources: [[InkTableCellSource]],
    alignments: [Table.ColumnAlignment?],
    layoutMode: InkTableLayoutMode,
    config: InkAppearance.Table,
    configuration: InkConfiguration,
    sorting: InkTableSorting? = nil
  ) {
    self.layoutMode = layoutMode
    self.config = config
    self.configuration = configuration
    self.sorting = sorting
    presentation = InkTablePresentation(
      layoutMode: layoutMode,
      config: config,
      configuration: configuration
    )
    presentation.sortableColumns = sorting?.sortableColumns ?? []
    lastMeasuredContentWidth = 0
    contentRoot?.removeFromSuperview()
    contentRoot = nil
    contentStack = nil
    scrollContentWidthConstraint = nil
    if let copyGestureRecognizer {
      removeGestureRecognizer(copyGestureRecognizer)
      self.copyGestureRecognizer = nil
    }
    accept(headerSources: headerSources, rowSources: rowSources, alignments: alignments)
    setup()
    invalidateIntrinsicContentSize()
  }

  private func rebuildLayout(forContentWidth contentWidth: CGFloat) {
    guard contentWidth > 0, !isRebuildingForWidth else { return }
    isRebuildingForWidth = true
    defer { isRebuildingForWidth = false }

    let snapshot = presentation.layout(contentWidth: contentWidth)
    lastSnapshot = snapshot
    lastMeasuredContentWidth = snapshot.hasColumnLayout ? snapshot.contentWidth : 0
    guard snapshot.hasColumnLayout else { return }

    if let stack = contentStack {
      // 行已经建好，宿主宽变化只换一组列宽：行视图实例、渲染产物与手势全部原地保留，
      // 行高由各行自己重测（见 InkTableRowView.updateColumnWidths）
      if !rowViews.isEmpty {
        syncColumnWidths(snapshot.layoutWidths)
        stack.layoutIfNeeded()
        return
      }
      if let copyGestureRecognizer {
        removeGestureRecognizer(copyGestureRecognizer)
        self.copyGestureRecognizer = nil
      }
      stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
      populateStack(stack, snapshot: snapshot)
      stack.layoutIfNeeded()
      return
    }

    layoutContentWidthOverride = contentWidth
    defer { layoutContentWidthOverride = nil }
    setup(using: snapshot)
  }

  private func accept(
    headerSources: [InkTableCellSource],
    rowSources: [[InkTableCellSource]],
    alignments: [Table.ColumnAlignment?]
  ) {
    let contentWidth = layoutContentWidthOverride
      ?? InkTableColumnLayout.contentWidth(for: self, config: config)
    lastSnapshot = presentation.replace(
      headers: headerSources,
      rows: rowSources,
      alignments: alignments,
      contentWidth: contentWidth
    )
    lastMeasuredContentWidth = lastSnapshot?.hasColumnLayout == true
      ? (lastSnapshot?.contentWidth ?? 0)
      : 0
  }

  private func setup() {
    let contentWidth = layoutContentWidthOverride
      ?? InkTableColumnLayout.contentWidth(for: self, config: config)
    if lastSnapshot?.hasColumnLayout != true, contentWidth > 0 {
      lastSnapshot = presentation.layout(contentWidth: contentWidth)
    }
    let snapshot = lastSnapshot ?? presentation.layout(contentWidth: contentWidth)
    lastSnapshot = snapshot
    lastMeasuredContentWidth = snapshot.hasColumnLayout ? snapshot.contentWidth : 0
    setup(using: snapshot)
  }

  private func setup(using snapshot: InkTableLayoutSnapshot) {
    switch layoutMode {
    case .wrap:
      setupWrapMode(snapshot: snapshot)
    case .scroll:
      setupScrollMode(snapshot: snapshot)
    }
  }

}

// MARK: - Wrap 模式

extension InkTableBlockView {

  private func setupWrapMode(snapshot: InkTableLayoutSnapshot) {
    let container = InkTableViewSupport.makeContainer(config: config)
    addSubview(container)
    contentRoot = container
    container.translatesAutoresizingMaskIntoConstraints = false
    let bottomConstraint = container.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -config.verticalInset)
    bottomConstraint.priority = UILayoutPriority(999)
    NSLayoutConstraint.activate([
      container.topAnchor.constraint(equalTo: topAnchor),
      bottomConstraint,
      container.leadingAnchor.constraint(equalTo: leadingAnchor, constant: config.horizontalInset),
      container.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -config.horizontalInset),
    ])

    let stack = UIStackView()
    stack.axis = .vertical
    stack.spacing = 0
    stack.alignment = .fill
    container.addSubview(stack)
    stack.translatesAutoresizingMaskIntoConstraints = false
    NSLayoutConstraint.activate([
      stack.topAnchor.constraint(equalTo: container.topAnchor),
      stack.bottomAnchor.constraint(equalTo: container.bottomAnchor),
      stack.leadingAnchor.constraint(equalTo: container.leadingAnchor),
      stack.trailingAnchor.constraint(equalTo: container.trailingAnchor),
    ])

    contentStack = stack
    populateStack(stack, snapshot: snapshot)
  }

}

// MARK: - Scroll 模式

extension InkTableBlockView {

  private func setupScrollMode(snapshot: InkTableLayoutSnapshot) {
    let scrollView = UIScrollView()
    scrollView.showsHorizontalScrollIndicator = true
    scrollView.showsVerticalScrollIndicator = false
    scrollView.alwaysBounceHorizontal = true
    scrollView.alwaysBounceVertical = false
    scrollView.translatesAutoresizingMaskIntoConstraints = false
    addSubview(scrollView)
    contentRoot = scrollView
    let bottomConstraint = scrollView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -config.verticalInset)
    bottomConstraint.priority = UILayoutPriority(999)
    NSLayoutConstraint.activate([
      scrollView.topAnchor.constraint(equalTo: topAnchor),
      bottomConstraint,
      scrollView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: config.horizontalInset),
      scrollView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -config.horizontalInset),
    ])

    let container = InkTableViewSupport.makeContainer(config: config)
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

    // 容器宽 = 各列宽之和。行内手动摆 frame、不报固有宽度，横向滚动范围必须显式钉。
    // 优先级降一档，让上面"不小于可视宽"在窄表时取胜
    let widthConstraint = container.widthAnchor.constraint(
      equalToConstant: snapshot.layoutWidths.reduce(0, +)
    )
    widthConstraint.priority = .defaultHigh
    widthConstraint.isActive = true
    scrollContentWidthConstraint = widthConstraint

    let stack = UIStackView()
    stack.axis = .vertical
    stack.spacing = 0
    stack.alignment = .fill
    container.addSubview(stack)
    stack.translatesAutoresizingMaskIntoConstraints = false
    NSLayoutConstraint.activate([
      stack.topAnchor.constraint(equalTo: container.topAnchor),
      stack.bottomAnchor.constraint(equalTo: container.bottomAnchor),
      stack.leadingAnchor.constraint(equalTo: container.leadingAnchor),
      stack.trailingAnchor.constraint(equalTo: container.trailingAnchor),
    ])

    contentStack = stack
    populateStack(stack, snapshot: snapshot)
  }

}

// MARK: - 填充行

extension InkTableBlockView {

  /// 当前栈里的行视图（含表头），按显示顺序
  private var rowViews: [InkTableRowView] {
    contentStack?.arrangedSubviews.compactMap { $0 as? InkTableRowView } ?? []
  }

  private func makeRowView(
    rendered: [InkTableRenderedCell],
    isHeader: Bool,
    layoutWidths: [CGFloat]
  ) -> InkTableRowView {
    let rowView = InkTableRowView(
      rendered: rendered,
      isHeader: isHeader,
      config: config,
      configuration: configuration,
      sorting: isHeader ? sorting : nil
    )
    rowView.updateColumnWidths(layoutWidths)
    return rowView
  }

  /// 把新列宽同步给所有已建好的行。见 ``InkStreamTableView`` 里的同名方法
  private func syncColumnWidths(_ widths: [CGFloat]) {
    guard !widths.isEmpty else { return }
    rowViews.forEach { $0.updateColumnWidths(widths) }
    scrollContentWidthConstraint?.constant = widths.reduce(0, +)
  }

  private func populateStack(_ stack: UIStackView, snapshot: InkTableLayoutSnapshot) {
    guard snapshot.hasColumnLayout else { return }
    // 行间分隔线由各行自己的底边线提供（见 InkTableRowView）
    if !snapshot.renderedHeaders.isEmpty {
      stack.addArrangedSubview(makeRowView(
        rendered: snapshot.renderedHeaders,
        isHeader: true,
        layoutWidths: snapshot.layoutWidths
      ))
    }

    for row in snapshot.renderedRows {
      stack.addArrangedSubview(makeRowView(
        rendered: row,
        isHeader: false,
        layoutWidths: snapshot.layoutWidths
      ))
    }

    if config.enableLongPressCopy {
      let gesture = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
      addGestureRecognizer(gesture)
      copyGestureRecognizer = gesture
    }
  }

}

// MARK: - 长按复制

extension InkTableBlockView {

  @objc private func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
    guard gesture.state == .began else { return }
    let headers = lastSnapshot?.originalHeaders ?? presentation.headers.map(\.original)
    let rows = lastSnapshot?.originalRows ?? presentation.rows.map { $0.map(\.original) }
    UIPasteboard.general.string = InkTableViewSupport.buildPlainText(headers: headers, rows: rows)
    InkTableViewSupport.showCopyFeedback(on: self, config: config)
  }

}
