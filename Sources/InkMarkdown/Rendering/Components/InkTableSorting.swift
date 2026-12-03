import UIKit

// 表头排序的配置值类型：哪几列可排、当前排序状态、点击回调。
// 库只决定表头外观与点击通知，排序本身交给调用方；视图层据此渲染箭头并响应点击。

/// 表格的表头排序配置。
///
/// 不配置（``InkTableBlock/sorting`` 为 nil）时表头无箭头、不可点，行为与未支持排序时
/// 完全一致——Markdown 文档里的表格走的就是这条路。
///
/// ## 排序本身不由本库执行
///
/// 库只负责"表头长什么样、点了通知谁"，怎么比较、排完什么顺序由调用方决定：比较规则
/// 依赖调用方的数据（如宿主协议自带的排序值），库看不到那些。调用方收到
/// ``onHeaderTap`` 后自行排好数据、更新 ``current``，再用新的 block 重建表格。
public struct InkTableSorting {

  /// 排序方向。
  public enum Order: Equatable, Sendable {
    /// 升序。
    case ascending
    /// 降序。
    case descending
  }

  /// 可排序的列下标，从 0 起。不在其中的列无箭头、点击无反应。
  public var sortableColumns: Set<Int>

  /// 当前按哪一列、什么方向排。nil 表示尚未排序。
  public var current: (column: Int, order: Order)?

  /// 表头能否点击。
  ///
  /// false 时箭头置灰且不响应点击——流式输出未结束时用：那时数据还在追加，
  /// 让用户排序会排到一半又来新行。
  public var isInteractive: Bool

  /// 点击可排序表头时回调，参数是列下标。
  ///
  /// 库不改变自身状态，调用方据此决定新的 ``current`` 并重建表格。
  public var onHeaderTap: ((Int) -> Void)?

  /// - Parameters:
  ///   - sortableColumns: 可排序的列下标
  ///   - current: 当前排序状态，默认未排序
  ///   - isInteractive: 表头能否点击，默认可点
  ///   - onHeaderTap: 点击回调
  public init(
    sortableColumns: Set<Int>,
    current: (column: Int, order: Order)? = nil,
    isInteractive: Bool = true,
    onHeaderTap: ((Int) -> Void)? = nil
  ) {
    self.sortableColumns = sortableColumns
    self.current = current
    self.isInteractive = isInteractive
    self.onHeaderTap = onHeaderTap
  }

  /// 本列当前的排序方向；未按本列排序时为 nil。
  func order(forColumn column: Int) -> Order? {
    guard let current, current.column == column else { return nil }
    return current.order
  }
}

// MARK: - 复用判等

extension InkTableSorting {

  /// 两份配置是否产出相同的表头外观与命中行为。
  ///
  /// **不比较 ``onHeaderTap``**：闭包无法判等，而宿主每次重建 block 都会给出新闭包，
  /// 纳入比较就等于永不复用。闭包只决定点击通知谁、不影响任何可见结果，而视图持有的
  /// 始终是最近一次 apply 进来的那个，不会回调到旧闭包上。
  static func haveEquivalentPresentation(_ lhs: InkTableSorting?, _ rhs: InkTableSorting?) -> Bool {
    switch (lhs, rhs) {
    case (nil, nil):
      return true
    case (let lhs?, let rhs?):
      return lhs.sortableColumns == rhs.sortableColumns
        && lhs.current?.column == rhs.current?.column
        && lhs.current?.order == rhs.current?.order
        && lhs.isInteractive == rhs.isInteractive
    default:
      return false
    }
  }
}
