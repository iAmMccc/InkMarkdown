import UIKit
import Markdown

// MARK: - 表格单元格来源（internal）

/// 单个单元格的输入来源：原文与 prepared 绑定在同一值内，无法与另一 cell 的 prepared 错位。
enum InkTableCellSource: Equatable, Sendable {
  /// 公开 raw 输入；接纳时执行一次 `sourcePreparedForParsing`。
  case raw(String)
  /// 已由顶层 renderer / Markup 派生的 prepared 片段；不再执行 sourceFilter。
  case prepared(original: String, source: InkPreparedMarkdownSource)

  /// 单元格原始文本，供分隔行判定与无副作用检查使用。
  var original: String {
    switch self {
    case .raw(let text):
      return text
    case .prepared(let original, _):
      return original
    }
  }
}

/// 已完成来源接纳、可供测量与建行反复消费的单元格值。
struct InkTablePreparedCell: Equatable, Sendable {
  /// 复制 / fallback 使用的原文（不被 filter 回写）。
  let original: String
  /// 可直接交给行内解析的 prepared 源码。
  let prepared: InkPreparedMarkdownSource
}

extension InkTableCellSource {
  /// 将来源接纳为可复用的 prepared cell。raw 恰好过滤一次；prepared 直接沿用。
  @MainActor
  func accepted(using configuration: InkConfiguration) -> InkTablePreparedCell {
    switch self {
    case .raw(let text):
      return InkTablePreparedCell(
        original: text,
        prepared: configuration.sourcePreparedForParsing(text)
      )
    case .prepared(let original, let source):
      return InkTablePreparedCell(original: original, prepared: source)
    }
  }
}

extension Array where Element == InkTableCellSource {
  @MainActor
  func accepted(using configuration: InkConfiguration) -> [InkTablePreparedCell] {
    map { $0.accepted(using: configuration) }
  }
}

extension Array where Element == [InkTableCellSource] {
  @MainActor
  func accepted(using configuration: InkConfiguration) -> [[InkTablePreparedCell]] {
    map { $0.accepted(using: configuration) }
  }
}

// MARK: - 布局快照与呈现状态

/// 一次一致的列宽模式与可呈现行；不暴露可变缓存容器给调用方改写。
struct InkTableLayoutSnapshot {
  enum Update: Equatable {
    case none
    case appendRow
    case fullRebuild
  }

  let update: Update
  let contentWidth: CGFloat
  let columnWidths: [CGFloat]
  let widthMode: InkTableRenderHelper.ColumnWidthMode
  let headers: [InkTablePreparedCell]
  let rows: [[InkTablePreparedCell]]
  /// 表头的渲染产物，与 ``headers`` 同序。建行直接消费，不再二次渲染。
  let renderedHeaders: [InkRenderedCell]
  /// 数据行的渲染产物，与 ``rows`` 同序。
  let renderedRows: [[InkRenderedCell]]
  let layoutMode: InkTableLayoutMode

  var rowCount: Int { rows.count }

  var originalHeaders: [String] { headers.map(\.original) }
  var originalRows: [[String]] { rows.map { $0.map(\.original) } }

  /// 已按已知内容宽算出列布局。未知宽接纳只带表头/行，此值为 `false`。
  var hasColumnLayout: Bool { contentWidth > 0 && !columnWidths.isEmpty }
}

/// 表格呈现状态：集中来源接纳、测量与列宽失效。静态/流式只选输入操作。
@MainActor
struct InkTablePresentation {
  private(set) var headers: [InkTablePreparedCell] = []
  private(set) var rows: [[InkTablePreparedCell]] = []
  private(set) var referenceRows: [[InkTablePreparedCell]] = []

  /// 渲染产物缓存，与上面三组 prepared 一一对应。
  ///
  /// 渲染只在接纳时发生一次：此后测宽、扩列判断与建行读的都是这里的值。
  /// 渲染结果不依赖列宽，也不随排序箭头变化（箭头占位是分配阶段的事），
  /// 故列宽失效时无需重渲染。
  private var renderedHeaders: [InkRenderedCell] = []
  private var renderedRows: [[InkRenderedCell]] = []
  private var renderedReferenceRows: [[InkRenderedCell]] = []

  private var alignments: [Table.ColumnAlignment?] = []
  private var layoutMode: InkTableLayoutMode
  private var config: InkAppearance.Table
  private var configuration: InkConfiguration
  private var lastContentWidth: CGFloat = 0
  private var cachedColumnWidths: [CGFloat] = []
  private var hasAcceptedHeaders = false

  /// 带排序箭头的列。只参与测宽（表头要为箭头留位），不参与接纳与命中。
  var sortableColumns: Set<Int> = [] {
    didSet {
      guard sortableColumns != oldValue else { return }
      // 箭头占位变了，已缓存的列宽随之失效
      cachedColumnWidths = []
    }
  }

  init(
    layoutMode: InkTableLayoutMode,
    config: InkAppearance.Table? = nil,
    configuration: InkConfiguration
  ) {
    self.layoutMode = layoutMode
    self.configuration = configuration
    self.config = config ?? configuration.appearance.table
  }

  /// 静态一次替换全部内容（新的接纳生命周期）。
  mutating func replace(
    headers headerSources: [InkTableCellSource],
    rows rowSources: [[InkTableCellSource]],
    alignments: [Table.ColumnAlignment?] = [],
    contentWidth: CGFloat
  ) -> InkTableLayoutSnapshot {
    self.headers = headerSources.accepted(using: configuration)
    self.rows = rowSources.accepted(using: configuration)
    self.referenceRows = []
    self.alignments = alignments
    renderedHeaders = render(self.headers, isHeader: true)
    renderedRows = self.rows.map { render($0, isHeader: false) }
    renderedReferenceRows = []
    hasAcceptedHeaders = !self.headers.isEmpty
    return layoutIfWidthKnown(contentWidth: contentWidth, update: .fullRebuild)
  }

  /// 流式首次接纳表头与测量参考行。已接纳后返回 `nil`（保持既有第二次 setHeaders 忽略契约）。
  mutating func setHeaders(
    _ headerSources: [InkTableCellSource],
    referenceRows referenceSources: [[InkTableCellSource]] = [],
    alignments: [Table.ColumnAlignment?] = [],
    contentWidth: CGFloat
  ) -> InkTableLayoutSnapshot? {
    guard !hasAcceptedHeaders else { return nil }
    headers = headerSources.accepted(using: configuration)
    referenceRows = referenceSources.accepted(using: configuration)
    rows = []
    self.alignments = alignments
    renderedHeaders = render(headers, isHeader: true)
    renderedReferenceRows = referenceRows.map { render($0, isHeader: false) }
    renderedRows = []
    hasAcceptedHeaders = true
    return layoutIfWidthKnown(contentWidth: contentWidth, update: .fullRebuild)
  }

  /// 追加一行。短行可仅标记 append；需扩列时要求全量重建。分隔行返回 `nil`。
  mutating func appendRow(
    _ cellSources: [InkTableCellSource],
    contentWidth: CGFloat? = nil
  ) -> InkTableLayoutSnapshot? {
    guard hasAcceptedHeaders else { return nil }
    if cellSources.allSatisfy({ Self.isSeparatorCell($0.original) }) {
      return nil
    }
    let prepared = cellSources.accepted(using: configuration)
    let rendered = render(prepared, isHeader: false)
    rows.append(prepared)
    renderedRows.append(rendered)
    let width = contentWidth ?? lastContentWidth
    guard width > 0 else {
      return makeDeferredSnapshot()
    }
    let needsExpand = cachedColumnWidths.isEmpty || rowNeedsColumnExpand(rendered, contentWidth: width)
    if needsExpand || abs(width - lastContentWidth) > 0.5 {
      return recomputeLayout(contentWidth: width, update: .fullRebuild)
    }
    return makeSnapshot(update: .appendRow, contentWidth: lastContentWidth, columnWidths: cachedColumnWidths)
  }

  /// 宿主内容宽变化时重算。wrap 超容差才重建；scroll 保持自然列宽，仅刷新 snapshot。
  mutating func layout(contentWidth: CGFloat) -> InkTableLayoutSnapshot {
    guard hasAcceptedHeaders else {
      return makeSnapshot(update: .none, contentWidth: contentWidth, columnWidths: [])
    }
    guard contentWidth > 0 else {
      return makeDeferredSnapshot()
    }
    switch layoutMode {
    case .wrap:
      if !cachedColumnWidths.isEmpty, abs(contentWidth - lastContentWidth) <= 0.5 {
        return makeSnapshot(update: .none, contentWidth: lastContentWidth, columnWidths: cachedColumnWidths)
      }
      return recomputeLayout(contentWidth: contentWidth, update: .fullRebuild)
    case .scroll:
      // scroll：自然列宽不随 viewport 收缩；仍返回当前 widthMode 供 viewport 宿主使用。
      if cachedColumnWidths.isEmpty {
        return recomputeLayout(contentWidth: contentWidth, update: .fullRebuild)
      }
      lastContentWidth = contentWidth
      return makeSnapshot(update: .none, contentWidth: contentWidth, columnWidths: cachedColumnWidths)
    }
  }

  /// 未知宽只保留已接纳内容，不算列宽、不缓存假布局。
  private mutating func layoutIfWidthKnown(
    contentWidth: CGFloat,
    update: InkTableLayoutSnapshot.Update
  ) -> InkTableLayoutSnapshot {
    guard contentWidth > 0 else {
      lastContentWidth = 0
      cachedColumnWidths = []
      return makeDeferredSnapshot()
    }
    return recomputeLayout(contentWidth: contentWidth, update: update)
  }

  private mutating func recomputeLayout(
    contentWidth: CGFloat,
    update: InkTableLayoutSnapshot.Update
  ) -> InkTableLayoutSnapshot {
    guard contentWidth > 0 else {
      return makeDeferredSnapshot()
    }
    let measureRows = renderedReferenceRows + renderedRows
    let maximumColumnWidth: CGFloat? = layoutMode == .scroll ? .greatestFiniteMagnitude : nil
    let widths = InkTableRenderHelper.measureColumnContentWidths(
      headers: renderedHeaders,
      rows: measureRows,
      config: config,
      containerWidth: contentWidth,
      maximumColumnWidth: maximumColumnWidth,
      sortableColumns: sortableColumns
    )
    lastContentWidth = contentWidth
    cachedColumnWidths = widths
    return makeSnapshot(update: update, contentWidth: contentWidth, columnWidths: widths)
  }

  private func makeSnapshot(
    update: InkTableLayoutSnapshot.Update,
    contentWidth: CGFloat,
    columnWidths: [CGFloat]
  ) -> InkTableLayoutSnapshot {
    let widthMode: InkTableRenderHelper.ColumnWidthMode
    switch layoutMode {
    case .wrap:
      // 带上容器宽与配置，比例里才能算进列宽下限（见 widthsToRatios）
      widthMode = .ratio(InkTableRenderHelper.widthsToRatios(
        columnWidths,
        containerWidth: contentWidth > 0 ? contentWidth : nil,
        config: config
      ))
    case .scroll:
      widthMode = .fixed(columnWidths)
    }
    return InkTableLayoutSnapshot(
      update: update,
      contentWidth: contentWidth,
      columnWidths: columnWidths,
      widthMode: widthMode,
      headers: headers,
      rows: rows,
      renderedHeaders: renderedHeaders,
      renderedRows: renderedRows,
      layoutMode: layoutMode
    )
  }

  private func makeDeferredSnapshot() -> InkTableLayoutSnapshot {
    InkTableLayoutSnapshot(
      update: .none,
      contentWidth: 0,
      columnWidths: [],
      widthMode: layoutMode == .wrap ? .ratio([]) : .fixed([]),
      headers: headers,
      rows: rows,
      renderedHeaders: renderedHeaders,
      renderedRows: renderedRows,
      layoutMode: layoutMode
    )
  }

  /// 新行是否要求把某列撑宽。
  ///
  /// 只比新行与当前列宽，O(列数)。读的是 ``InkRenderedCell/contentWidth``——与
  /// `measureColumnContentWidths` 同一个来源，判断与分配不可能互相矛盾
  /// （两套口径会表现为该扩列时不扩、或每行都触发全表重建）。
  private func rowNeedsColumnExpand(
    _ rendered: [InkRenderedCell],
    contentWidth: CGFloat
  ) -> Bool {
    guard !cachedColumnWidths.isEmpty else { return true }
    let maxColumnWidth = layoutMode == .scroll
      ? CGFloat.greatestFiniteMagnitude
      : max(1, contentWidth) * config.columnMaxWidthRatio
    for (colIndex, cell) in rendered.enumerated() {
      guard colIndex < cachedColumnWidths.count else { break }
      let cellWidth = min(cell.contentWidth + config.horizontalPadding * 2, maxColumnWidth)
      if cellWidth > cachedColumnWidths[colIndex] + 0.5 {
        return true
      }
    }
    return false
  }

  /// 渲染一行/一组表头，交给 ``InkTableRenderHelper`` 定案属性与内容宽。
  private func render(_ cells: [InkTablePreparedCell], isHeader: Bool) -> [InkRenderedCell] {
    InkTableRenderHelper.renderRow(
      cells,
      isHeader: isHeader,
      alignments: alignments,
      config: config,
      configuration: configuration
    )
  }

  private static func isSeparatorCell(_ text: String) -> Bool {
    let s = text.trimmingCharacters(in: .whitespaces)
    guard !s.isEmpty else { return true }
    var i = s.startIndex
    if s[i] == ":" { i = s.index(after: i) }
    guard i < s.endIndex && s[i] == "-" else { return false }
    while i < s.endIndex && s[i] == "-" { i = s.index(after: i) }
    if i < s.endIndex && s[i] == ":" { i = s.index(after: i) }
    return i == s.endIndex
  }
}
