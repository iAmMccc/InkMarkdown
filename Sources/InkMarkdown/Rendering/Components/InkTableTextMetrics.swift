import UIKit

// 表格文本度量工具（命名空间 enum）：字体解析、给定宽度下的文本高度、首行基线位置。
// 供单元格渲染、建行测高与排序箭头定位共用；不涉及列宽分配与单元格渲染本身。

/// 表格单元格的字体解析与 TextKit 文本度量，供渲染、建行与排序箭头定位共用。
///
/// 这里只负责"一段富文本在给定宽度下占多宽 / 多高 / 基线在哪"，不涉及列宽分配
/// （见 ``InkTableColumnLayout``）与单元格渲染（见 ``InkTableCellRenderer``）。
@MainActor enum InkTableTextMetrics {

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

  /// 测高共用的 TextKit 三件套：只换 `textStorage` 内容与容器宽度，复用同一个 layoutManager。
  ///
  /// 配置必须与 ``InkTableCellTextView`` 严格一致（`lineFragmentPadding = 0`、
  /// 不用 fontLeading），否则"按 A 量、用 B 排"会差一行。
  ///
  /// 测宽那边每次新建（见 ``InkTableCellRenderer`` 的 `measureContentWidth`），这边复用：
  /// 测高是热路径——表格每一个折行的格子都要问一次，长表上成百上千次。本类型是
  /// `@MainActor`，共享不需要加锁。
  private static let measuringStorage: NSTextStorage = {
    let storage = NSTextStorage()
    let container = NSTextContainer(
      size: CGSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
    )
    container.lineFragmentPadding = 0
    let manager = InkMarkdownLayoutManager()
    manager.usesFontLeading = false
    manager.addTextContainer(container)
    storage.addLayoutManager(manager)
    return storage
  }()

  /// 给定文字区宽度时，这段富文本占的高度。**不建视图。**
  static func textHeight(of attributedText: NSAttributedString, forWidth width: CGFloat) -> CGFloat {
    guard attributedText.length > 0 else { return 0 }
    let storage = measuringStorage
    guard let manager = storage.layoutManagers.first,
          let container = manager.textContainers.first else { return 0 }
    storage.setAttributedString(attributedText)
    container.size = CGSize(width: max(width, 1), height: .greatestFiniteMagnitude)
    manager.ensureLayout(for: container)
    return ceil(manager.usedRect(for: container).height)
  }

  /// 这段富文本首行基线距行盒顶端多远。
  ///
  /// 表头右侧的排序箭头按它定位。不自己按 `lineHeight + descender` 推算：那个关系只在
  /// `lineHeight` 不小于字体自然行高时成立，而大字号档位下行高可能反而偏小，此时
  /// TextKit 的分配规则不同，推算会偏。
  ///
  /// **不复用 `measuringStorage`**：那个 storage 空着建、用时才 `setAttributedString`，
  /// 这种用法在字体自然行高明显超过 `lineHeight` 时给出的基线与真实 `UITextView` 不一致，
  /// 而新建 storage 处处相同。只有可排序的表头格会走到这里，每表数格，这点开销换准确值。
  static func firstBaselineOffset(of attributedText: NSAttributedString) -> CGFloat? {
    guard attributedText.length > 0 else { return nil }
    let container = NSTextContainer(
      size: CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
    )
    container.lineFragmentPadding = 0
    let manager = InkMarkdownLayoutManager()
    manager.usesFontLeading = false
    manager.addTextContainer(container)
    let storage = NSTextStorage(attributedString: attributedText)
    storage.addLayoutManager(manager)
    manager.ensureLayout(for: container)
    guard manager.numberOfGlyphs > 0 else { return nil }
    return manager.location(forGlyphAt: 0).y
  }
}
