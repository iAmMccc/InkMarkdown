import UIKit

// 可排序表头格右侧的方向箭头视图：上下两个尖角分别着色标示当前排序方向。
// 由 InkTableRowView 建出并摆放，排序状态经 apply(order:) 注入。

/// 可排序表头右侧的方向箭头：上下两个尖角，各自独立着色。
///
/// ## 为什么叠两个 symbol 而不用 `chevron.up.chevron.down`
///
/// 那个复合 symbol 要上下两色得靠 palette 渲染，而 palette 要求 symbol 内部真有两个
/// 可着色图层——不同系统版本的图层拆分不保证一致，拿不到两色时会静默回落成单色。
/// 叠两个独立 symbol 则一定能上两色，将来换成自备图标也只是替掉这两个 image。
final class InkTableSortArrow: UIView {

  /// 规格。
  private enum Metric {
    /// 单个尖角的字号。比表头文字小一档，不抢视线。
    static let symbolSize: CGFloat = 8
    /// 两个尖角之间的垂直间隙。贴太近会糊成一团。
    static let gap: CGFloat = 1
    /// 整体宽度。两个尖角等宽，取其中较宽的那个。
    static let width: CGFloat = 10
  }

  /// 不可交互时的不透明度（流式未结束）。整体压暗，由调用方按 `isInteractive` 设。
  static let disabledAlpha: CGFloat = 0.4

  /// 整体占位宽度。列宽要为它留出这么多，测宽据此加码。
  static var reservedWidth: CGFloat { Metric.width }

  private let upView = UIImageView()
  private let downView = UIImageView()

  /// 高亮色：当前正按这个方向排序时用。
  private let activeColor: UIColor
  /// 常态色：另一个方向、或未按本列排序时用。
  private let inactiveColor: UIColor

  init(activeColor: UIColor, inactiveColor: UIColor) {
    self.activeColor = activeColor
    self.inactiveColor = inactiveColor
    super.init(frame: .zero)
    // 箭头只是指示，点击区是整个表头格
    isUserInteractionEnabled = false
    let config = UIImage.SymbolConfiguration(pointSize: Metric.symbolSize, weight: .semibold)
    upView.image = UIImage(systemName: "chevron.up", withConfiguration: config)
    downView.image = UIImage(systemName: "chevron.down", withConfiguration: config)
    for view in [upView, downView] {
      view.contentMode = .scaleAspectFit
      view.translatesAutoresizingMaskIntoConstraints = false
      addSubview(view)
    }
    NSLayoutConstraint.activate([
      upView.topAnchor.constraint(equalTo: topAnchor),
      upView.leadingAnchor.constraint(equalTo: leadingAnchor),
      upView.trailingAnchor.constraint(equalTo: trailingAnchor),
      downView.topAnchor.constraint(equalTo: upView.bottomAnchor, constant: Metric.gap),
      downView.leadingAnchor.constraint(equalTo: leadingAnchor),
      downView.trailingAnchor.constraint(equalTo: trailingAnchor),
      downView.bottomAnchor.constraint(equalTo: bottomAnchor),
      downView.heightAnchor.constraint(equalTo: upView.heightAnchor),
    ])
    apply(order: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  /// 按当前排序方向着色。
  ///
  /// - Parameter order: nil 表示未按本列排序，两个尖角都用常态色
  func apply(order: InkTableSorting.Order?) {
    switch order {
    case .ascending:
      upView.tintColor = activeColor
      downView.tintColor = inactiveColor
    case .descending:
      upView.tintColor = inactiveColor
      downView.tintColor = activeColor
    case nil:
      upView.tintColor = inactiveColor
      downView.tintColor = inactiveColor
    }
  }

  override var intrinsicContentSize: CGSize {
    CGSize(width: Metric.width, height: Metric.symbolSize * 2 + Metric.gap)
  }
}
