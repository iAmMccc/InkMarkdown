import UIKit

/// 可排序表格的表头行。
///
/// 点击区是**整个表头格**而非箭头本身：箭头只有 10pt 宽，手指按不准。
///
/// 命中按各列 cell 的实际 frame 判定，不按算出来的列宽累加——末列会被约束拉宽到行尾
/// （见 `InkTableRenderHelper.makeRow` 的 trailing 约束），按列宽原值判定的话拉宽出来
/// 的那段点不到。cell frame 是约束生效后的结果，天然和看到的一致。
final class InkTableHeaderRowView: UIView {

  private var sorting: InkTableSorting?
  private var cellViews: [UIView] = []
  private var tapGesture: UITapGestureRecognizer?

  /// 接纳排序配置与本行各列的 cell 容器。
  ///
  /// 每次重建行都会重新调用，故先清掉上一次的手势，避免同一行上叠多个。
  func configure(sorting: InkTableSorting?, cellViews: [UIView]) {
    self.sorting = sorting
    self.cellViews = cellViews

    if let tapGesture {
      removeGestureRecognizer(tapGesture)
      self.tapGesture = nil
    }

    // 不可交互（流式未结束）时不挂手势：箭头已置灰，点了也不该有反应
    guard let sorting, sorting.isInteractive, !sorting.sortableColumns.isEmpty else { return }
    let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
    addGestureRecognizer(tap)
    tapGesture = tap
  }

  /// 按点击位置反查列下标，再回调给调用方。
  @objc private func handleTap(_ gesture: UITapGestureRecognizer) {
    guard let sorting, sorting.isInteractive else { return }
    let point = gesture.location(in: self)
    guard let column = cellViews.firstIndex(where: { $0.frame.contains(point) }) else { return }
    guard sorting.sortableColumns.contains(column) else { return }
    sorting.onHeaderTap?(column)
  }
}
