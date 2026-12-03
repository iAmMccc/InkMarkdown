import UIKit

// 表格单元格的文本视图：只读、不可滚动的 UITextView，支持 .link 点击与图片附件绑定。
// 由 InkTableRowView 为每格建出，内边距经 textContainerInset 自吃，不再套父视图。

/// 表格单元格文本视图。
///
/// 用只读、不可滚动的 `UITextView` 替代 `UILabel`，以支持单元格内 `.link` 属性的点击
/// （`UILabel` 无法响应链接点击）。行内解析与正文共用同一套 `InkConfiguration`，
/// 因此加粗/斜体/行内代码/自定义 Directive 的标蓝、降级、隐藏三态表现与正文一致。
///
/// 点击命中 `.link` 时通过 `linkTapHandler` 交还业务方处理；返回 `true` 表示已处理。
final class InkTableCellTextView: UITextView, UITextViewDelegate {

  private let linkTapHandler: ((URL, UIView) -> Bool)?

  /// - Parameter contentInset: 单元格内边距。由本视图自己吃掉，不再套一层只为加
  ///   padding 的父视图——那层空壳每格要多 1 个节点 + 4 条约束，而 `textContainerInset`
  ///   本就是为这个用途设计的，文字区 = bounds 减去它，与套父视图的结果等价
  init(
    attributedText: NSAttributedString,
    linkColor: UIColor,
    linkTapHandler: ((URL, UIView) -> Bool)?,
    contentInset: UIEdgeInsets = .zero
  ) {
    self.linkTapHandler = linkTapHandler

    let container = NSTextContainer(size: CGSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
    container.lineFragmentPadding = 0
    let layoutManager = InkMarkdownLayoutManager()
    layoutManager.usesFontLeading = false
    layoutManager.addTextContainer(container)
    let storage = NSTextStorage(attributedString: attributedText)
    storage.addLayoutManager(layoutManager)

    super.init(frame: .zero, textContainer: container)

    isEditable = false
    isSelectable = true
    isScrollEnabled = false
    // 字体已按 InkRenderEnvironment 的显式 trait 快照缩放；若再开启 UIKit 自动缩放，
    // UITextView 会用自身当前 trait 重写 attributed runs，丢失注入的 Dynamic Type 档位。
    adjustsFontForContentSizeCategory = false
    backgroundColor = .clear
    textContainerInset = contentInset
    contentInsetAdjustmentBehavior = .never
    dataDetectorTypes = []
    linkTextAttributes = [.foregroundColor: linkColor]
    delegate = self
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    bindImageAttachmentsInHostContext()
  }

  override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
    super.traitCollectionDidChange(previousTraitCollection)
    bindImageAttachmentsInHostContext()
  }

  private func bindImageAttachmentsInHostContext() {
    InkImageAttachment.bindAttachments(in: self)
  }

  // MARK: - 禁用选择菜单（保留链接点击）

  override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
    // 表格单元格不提供复制/粘贴等编辑菜单，避免与整表长按复制冲突；链接点击不受影响。
    return false
  }

}

// MARK: - UITextViewDelegate

extension InkTableCellTextView {

  func textView(
    _ textView: UITextView,
    shouldInteractWith URL: URL,
    in characterRange: NSRange,
    interaction: UITextItemInteraction
  ) -> Bool {
    if let handler = linkTapHandler, handler(URL, self) {
      return false
    }
    return true
  }
}
