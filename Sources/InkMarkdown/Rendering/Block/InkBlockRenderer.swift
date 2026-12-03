import UIKit
import Markdown

// Block 路由入口：把 Markdown 源码解析成 AST，按已注册 handler 的顺序切成自定义块，
// 命不中的节点累积进富文本兜底块。流式续接共用同一条预处理过的 source 路径。

/// Block 路由渲染器：把 Markup 树拆成若干 `InkRenderableBlock`。
///
/// 按 `InkConfiguration.blockHandlers` 注册顺序匹配 Markup 节点类型：
/// 命中则交由 handler 渲染为自定义 UIView，未命中则累积到富文本通道。
///
/// 核心库默认注册代码块和表格（`InkCodeBlockHandler` / `InkTableBlockHandler`）。
/// 业务方可覆盖或追加自定义 handler，实现 Open-Closed 扩展。
public enum InkBlockRenderer {

  @preconcurrency @MainActor
  public static func render(
    _ source: String,
    configuration: InkConfiguration = .standard
  ) -> [InkRenderableBlock] {
    let preparedSource = configuration.sourcePreparedForParsing(source)
    return renderPreparedSource(preparedSource, configuration: configuration)
  }

  /// 在同一次顶层渲染中续接片段，避免非幂等 ``InkConfiguration/sourceFilter`` 被重复应用。
  @preconcurrency @MainActor
  static func renderPreparedSource(
    _ source: InkPreparedMarkdownSource,
    configuration: InkConfiguration
  ) -> [InkRenderableBlock] {
    // 纯文本模式不分块：块路由的全部职责就是按 Markdown 语义截获节点，
    // 而这个模式的定义正是不认那些语义（见 InkConfiguration.isPlainText）
    if configuration.isPlainText {
      let attributed = InkAttributedRenderer.render(
        preparedSource: source,
        configuration: configuration
      )
      guard attributed.length > 0 else { return [] }
      return [InkAttributedTextBlock(
        attributedText: attributed,
        insets: configuration.appearance.text.blockInsets,
        linkTapHandler: configuration.linkTapHandler,
        linkTapSemanticIdentity: configuration.linkTapSemanticIdentityForBlockReuse
      )]
    }

    let document = InkParser.parse(source.value)
    var blocks: [InkRenderableBlock] = []
    var pendingMarkup: [Markup] = []

    func flushPendingAsAttributed() {
      guard !pendingMarkup.isEmpty else { return }
      let attributed = InkAttributedRenderer.render(markups: pendingMarkup, configuration: configuration)
      pendingMarkup.removeAll()
      if attributed.length > 0 {
        blocks.append(InkAttributedTextBlock(
          attributedText: attributed,
          insets: configuration.appearance.text.blockInsets,
          linkTapHandler: configuration.linkTapHandler,
          linkTapSemanticIdentity: configuration.linkTapSemanticIdentityForBlockReuse
        ))
      }
    }

    var handlers = configuration.blockHandlers
    if configuration.appearance.imageRendering.isEnabled
      && configuration.appearance.imageRendering.promotesToBlock {
      handlers.insert(InkImageBlockHandler(), at: 0)
    }
    if configuration.appearance.mermaidRendering.isEnabled {
      handlers.insert(InkMermaidBlockHandler(), at: 0)
    }
    if configuration.appearance.latexRendering.isEnabled {
      handlers.insert(InkLaTeXBlockHandler(), at: 0)
    }

    let children = Array(document.children)
    var index = 0
    while index < children.count {
      if let consumed = consumeMatchingBlocks(
        handlers: handlers,
        from: children,
        startingAt: index,
        configuration: configuration
      ) {
        flushPendingAsAttributed()
        blocks.append(contentsOf: consumed.blocks)
        index += consumed.consumedCount
      } else {
        pendingMarkup.append(children[index])
        index += 1
      }
    }
    flushPendingAsAttributed()
    return blocks
  }

  /// 仅 UIView block 的构造受 MainActor 约束；解析与 identity 不在此 helper 建立第二套状态。
  @MainActor
  private static func consumeMatchingBlocks(
    handlers: [InkBlockHandler],
    from children: [Markup],
    startingAt index: Int,
    configuration: InkConfiguration
  ) -> (blocks: [InkRenderableBlock], consumedCount: Int)? {
    handlers.lazy.compactMap {
      $0.consumeBlocks(from: children, startingAt: index, configuration: configuration)
    }.first
  }

}
