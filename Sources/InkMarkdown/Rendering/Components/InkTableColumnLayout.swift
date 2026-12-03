import UIKit

// 表格列宽的度量与分配（命名空间 enum）：由各单元格内容宽折算成各行实际用的绝对列宽。
// 只做数值分配，不碰 TextKit 测量与单元格渲染。

/// 表格列宽的度量与分配：从各单元格内容宽（``InkTableRenderedCell/contentWidth``）折算成
/// 各行实际使用的绝对列宽。
///
/// 只做数值分配，不碰 TextKit 测量（见 ``InkTableTextMetrics``）与单元格渲染
/// （见 ``InkTableCellRenderer``）。
@MainActor enum InkTableColumnLayout {

  /// 可排序表头里箭头与文字之间的间隙。
  static let sortArrowGap: CGFloat = 4

  /// 返回表格内容区宽度。列宽上限、测量和实际 row 约束必须使用同一输入，
  /// 因此这里扣除表格两侧 inset，而不是回退到全局 screen 宽度。
  /// 宿主宽未知时返回 0，禁止用假宽度重建列布局。
  static func contentWidth(for view: UIView, config: InkAppearance.Table) -> CGFloat {
    let available = InkDisplayMetrics.availableWidth(for: view)
    guard available > 0 else { return 0 }
    return max(1, available - config.horizontalInset * 2)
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

  /// 测量各列最大内容宽度（含 padding）。
  ///
  /// wrap 模式传入默认上限；scroll 模式可传入无穷上限，保留内容的自然宽度，
  /// 由外层 UIScrollView 提供 viewport。
  /// 使用渲染后的 attributed string 测量，自动适配所有内联样式。
  /// - Parameter sortableColumns: 带排序箭头的列。这些列的表头要额外容纳箭头，
  ///   否则列宽按纯文字算、箭头挤得表头文字换行
  static func measureColumnContentWidths(
    headers: [InkTableRenderedCell],
    rows: [[InkTableRenderedCell]],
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
