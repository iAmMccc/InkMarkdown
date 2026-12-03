import UIKit
import Markdown

// 表格的数据模型 Block：由 Markdown Table 或调用方数据构造，负责产出/复用 InkTableBlockView。
// 持有表头、行、对齐、布局模式、排序与渲染配置，是表格视图的唯一数据来源。

/// 表格布局策略
public enum InkTableLayoutMode: Sendable, Equatable {
  /// 固定宽度，内容换行（适合列少、内容长的场景）
  case wrap
  /// 横向可滑动，单行不换行（适合列多、需要完整展示的场景）
  case scroll
}


/// 表格 Block：解析 Markdown Table 后渲染为原生 UIView 表格。
public struct InkTableBlock: InkRenderableBlock, InkReusableBlock {
  public let headers: [String]
  public let rows: [[String]]
  public let alignments: [Table.ColumnAlignment?]
  public let layoutMode: InkTableLayoutMode
  public var config: InkAppearance.Table
  /// 完整渲染配置：单元格行内内容据此复用 `inlineSyntaxes` / `linkTapHandler`。
  public var configuration: InkConfiguration

  /// 表头排序配置。nil（默认）时表头无箭头、不可点，与未支持排序时完全一致。
  ///
  /// 排序由调用方执行：收到 ``InkTableSorting/onHeaderTap`` 后自行排好 `rows`、
  /// 更新 ``InkTableSorting/current``，再用新的 block 更新视图。
  public var sorting: InkTableSorting?

  /// 内部单元格来源：原文与 prepared 绑定，供呈现层一次性接纳。
  let headerSources: [InkTableCellSource]
  let rowSources: [[InkTableCellSource]]

  @MainActor
  public init(
    headers: [String],
    rows: [[String]],
    alignments: [Table.ColumnAlignment?],
    layoutMode: InkTableLayoutMode = .wrap
  ) {
    self.init(headers: headers, rows: rows, alignments: alignments, layoutMode: layoutMode, configuration: .standard)
  }

  public init(
    headers: [String],
    rows: [[String]],
    alignments: [Table.ColumnAlignment?],
    layoutMode: InkTableLayoutMode = .wrap,
    configuration: InkConfiguration
  ) {
    self.headers = headers
    self.rows = rows
    self.alignments = alignments
    self.layoutMode = layoutMode
    self.config = configuration.appearance.table
    self.configuration = configuration
    self.headerSources = headers.map { .raw($0) }
    self.rowSources = rows.map { row in row.map { .raw($0) } }
  }

  init(
    headers: [String],
    rows: [[String]],
    headerSources: [InkTableCellSource],
    rowSources: [[InkTableCellSource]],
    alignments: [Table.ColumnAlignment?],
    layoutMode: InkTableLayoutMode,
    configuration: InkConfiguration
  ) {
    self.headers = headers
    self.rows = rows
    self.alignments = alignments
    self.layoutMode = layoutMode
    self.config = configuration.appearance.table
    self.configuration = configuration
    self.headerSources = headerSources
    self.rowSources = rowSources
  }
}

// MARK: - InkRenderableBlock / InkReusableBlock

extension InkTableBlock {

  @MainActor public func makeView() -> UIView {
    InkTableBlockView(
      headerSources: headerSources,
      rowSources: rowSources,
      alignments: alignments,
      layoutMode: layoutMode,
      config: config,
      configuration: configuration,
      sorting: sorting
    )
  }

  @MainActor
  public func updateExistingView(_ view: UIView) -> Bool {
    guard let tableView = view as? InkTableBlockView else { return false }
    tableView.apply(
      headerSources: headerSources,
      rowSources: rowSources,
      alignments: alignments,
      layoutMode: layoutMode,
      config: config,
      configuration: configuration,
      sorting: sorting
    )
    return true
  }

  @MainActor
  public func hasEquivalentContent(to previous: any InkRenderableBlock) -> Bool {
    guard let previous = previous as? InkTableBlock else { return false }
    return headers == previous.headers
      && rows == previous.rows
      && alignments == previous.alignments
      && layoutMode == previous.layoutMode
      && config == previous.config
      && headerSources == previous.headerSources
      && rowSources == previous.rowSources
      && InkTableSorting.haveEquivalentPresentation(sorting, previous.sorting)
      && configuration.isSemanticallyEqualTo(previous.configuration)
  }
}

// MARK: - 便捷工厂

public extension InkTableBlock {
  /// 从 swift-markdown 的 Table 节点构造。
  /// 保留单元格内的 Markdown 内联标记（如 `**加粗**`），渲染时解析。
  @MainActor
  static func from(
    _ table: Markdown.Table,
    layoutMode: InkTableLayoutMode = .scroll
  ) -> InkTableBlock {
    from(table, layoutMode: layoutMode, configuration: .standard)
  }

  static func from(
    _ table: Markdown.Table,
    layoutMode: InkTableLayoutMode = .scroll,
    configuration: InkConfiguration
  ) -> InkTableBlock {
    let headCells = Array(table.head.cells)
    let headers = headCells.map { Self.cellMarkdownText($0) }
    let headerSources: [InkTableCellSource] = headCells.map { cell in
      let text = Self.cellMarkdownText(cell)
      return .prepared(original: text, source: InkPreparedMarkdownSource(preparedValue: text))
    }

    let bodyRows = Array(table.body.rows)
    let rows = bodyRows.map { row in
      Array(row.cells).map { Self.cellMarkdownText($0) }
    }
    let rowSources: [[InkTableCellSource]] = bodyRows.map { row in
      Array(row.cells).map { cell in
        let text = Self.cellMarkdownText(cell)
        return .prepared(original: text, source: InkPreparedMarkdownSource(preparedValue: text))
      }
    }

    return InkTableBlock(
      headers: headers,
      rows: rows,
      headerSources: headerSources,
      rowSources: rowSources,
      alignments: table.columnAlignments,
      layoutMode: layoutMode,
      configuration: configuration
    )
  }

  /// 提取 Cell 内联子节点的 Markdown 文本（保留加粗等标记）
  private static func cellMarkdownText(_ cell: Table.Cell) -> String {
    cell.children.map { $0.format() }.joined().trimmingCharacters(in: .whitespacesAndNewlines)
  }
}
