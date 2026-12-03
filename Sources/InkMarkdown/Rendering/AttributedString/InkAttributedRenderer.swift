import UIKit
import Markdown

// Markdown → NSAttributedString 的 UIKit 渲染通道，含公开入口与内部递归实现。
// 对外是 InkAttributedRenderer 的纯静态方法；实际渲染由私有 InkRenderer 沿 AST 下传上下文完成。

/// Markdown → NSAttributedString 渲染器（UIKit 通道）。
///
/// 核心设计原则：
/// 1. **固定行高**：所有段落通过 `minimumLineHeight = maximumLineHeight` 双向锁死行高，
///    保证无论行内嵌入何种字体/字号，行高恒定不变。
/// 2. **baselineOffset 居中**：对每个文本 run 计算 `(fixedLineHeight - font.lineHeight) / 2`，
///    使文字在固定行盒中垂直居中。
/// 3. **context 下传**：行内样式（字体/颜色/链接）通过 `InkTextContext` 随递归**向下传递**，
///    叶子节点一次性生成正确的 run，不再"先渲染子节点、父节点回头 enumerate 覆盖"。
///    后处理**仅**做两件事：施加段落级统一 `.paragraphStyle`、按 run 自身 font 派生 `.baselineOffset`——
///    二者都不改写任何 font/color/trait/自定义 attribute 的决定。
///
/// // 为什么 拆分 public struct 与 private InkRenderer：
/// // InkAttributedRenderer 作为公开命名空间，提供纯函数风格的静态方法，对外屏蔽状态；
/// // 内部的 InkRenderer 是实例类型，持有 configuration 及其解包的 appearance，
/// // 避免在整个递归调用链中反复传递配置对象。
public struct InkAttributedRenderer {

  /// 一把渲染完整文本（使用默认配置）。
  @MainActor
  public static func render(_ source: String) -> NSAttributedString {
    render(source, configuration: .standard)
  }

  /// 一把渲染完整文本。
  public static func render(
    _ source: String,
    configuration: InkConfiguration
  ) -> NSAttributedString {
    let effectiveConfiguration = configuration.withResolvedRenderEnvironmentIfNeeded()
    let preparedSource = effectiveConfiguration.sourcePreparedForParsing(source)
    return render(preparedSource: preparedSource, configuration: effectiveConfiguration)
  }

  /// 渲染已完成顶层预处理的内部源码，不再次执行 `sourceFilter`。
  static func render(
    preparedSource: InkPreparedMarkdownSource,
    configuration: InkConfiguration
  ) -> NSAttributedString {
    let effectiveConfiguration = configuration.withResolvedRenderEnvironmentIfNeeded()
    let renderer = InkRenderer(configuration: effectiveConfiguration)
    // 纯文本模式在解析之前分流：解析完就拿不回原文了（见 InkConfiguration.isPlainText）
    if effectiveConfiguration.isPlainText {
      return renderer.renderPlainText(preparedSource.value)
    }
    let document = InkParser.parse(preparedSource.value)
    return renderer.renderDocument(document)
  }

  /// 渲染已解析的 Document（使用默认配置）。
  @MainActor
  public static func render(document: Document) -> NSAttributedString {
    render(document: document, configuration: .standard)
  }

  /// 渲染已解析的 Document（避免重复解析）。
  public static func render(
    document: Document,
    configuration: InkConfiguration
  ) -> NSAttributedString {
    let effectiveConfiguration = configuration.withResolvedRenderEnvironmentIfNeeded()
    let renderer = InkRenderer(configuration: effectiveConfiguration)
    return renderer.renderDocument(document)
  }

  /// 渲染多个已解析的 Markup 节点（使用默认配置）。
  @MainActor
  public static func render(markups: [Markup]) -> NSAttributedString {
    render(markups: markups, configuration: .standard)
  }

  /// 渲染多个已解析的 Markup 节点（InkBlockRenderer 内部使用，消除 AST→String→AST 迂回）。
  public static func render(
    markups: [Markup],
    configuration: InkConfiguration
  ) -> NSAttributedString {
    let effectiveConfiguration = configuration.withResolvedRenderEnvironmentIfNeeded()
    let renderer = InkRenderer(configuration: effectiveConfiguration)
    let result = renderer.renderBlockSequence(markups, context: renderer.bodyContext)

    if !markups.isEmpty {
      // // 为什么 需要尾部哨兵段落：
      // 在块路由拼装场景中，相邻块之间通常只有换行，如果最后一块设置了 paragraphSpacing（段后距），
      // TextKit 需要有一个后续段落作为参照物才能把这段间距渲染出来。
      // 因此在结尾追加一个几乎不可见（高度 0.1pt）的占位段落，专门用来兑现最后一块的底部间距。
      let trailingPara = NSMutableParagraphStyle()
      trailingPara.baseWritingDirection = .natural
      trailingPara.minimumLineHeight = 0.1
      trailingPara.maximumLineHeight = 0.1
      trailingPara.lineSpacing = 0
      trailingPara.paragraphSpacing = 0
      trailingPara.paragraphSpacingBefore = 0
      result.append(NSAttributedString(string: "\n\u{200B}", attributes: [
        .paragraphStyle: trailingPara,
        .font: UIFont.systemFont(ofSize: 0.1),
      ]))
    }

    return result
  }

  /// 只渲染行内元素（使用默认配置）。
  @MainActor
  public static func renderInline(
    _ text: String,
    baseFont: UIFont,
    textColor: UIColor
  ) -> NSAttributedString {
    renderInline(text, configuration: .standard, baseFont: baseFont, textColor: textColor)
  }

  /// 只渲染行内元素（加粗、斜体、行内代码、链接、自定义语法等）。
  /// 不设置段落属性，由调用方自行控制行高/对齐/间距。
  public static func renderInline(
    _ text: String,
    configuration: InkConfiguration,
    baseFont: UIFont,
    textColor: UIColor
  ) -> NSAttributedString {
    let effectiveConfiguration = configuration.withResolvedRenderEnvironmentIfNeeded()
    let prepared = effectiveConfiguration.sourcePreparedForParsing(text)
    return renderInline(
      preparedSource: prepared,
      configuration: effectiveConfiguration,
      baseFont: baseFont,
      textColor: textColor,
      fallbackText: text
    )
  }

  /// 渲染已经完成顶层预处理的 cell/inline 源码。
  ///
  /// 表格由 `InkBlockRenderer` 从同一份 prepared AST 构造；该 overload 让测量与显示
  /// 都保留 prepared 边界，同时不改变公开 raw-string API 的 `sourceFilter` 语义。
  static func renderInline(
    preparedSource: InkPreparedMarkdownSource,
    configuration: InkConfiguration,
    baseFont: UIFont,
    textColor: UIColor,
    fallbackText: String = ""
  ) -> NSAttributedString {
    let effectiveConfiguration = configuration.withResolvedRenderEnvironmentIfNeeded()
    // 纯文本模式不认任何标记，直接按调用方给的字体与颜色出一段文字。
    // 段落属性仍由调用方控制，与本入口的既有契约一致
    if effectiveConfiguration.isPlainText {
      return NSAttributedString(string: preparedSource.value, attributes: [
        .font: baseFont,
        .foregroundColor: textColor,
      ])
    }
    let document = InkParser.parse(preparedSource.value)
    guard let paragraph = document.children.first(where: { $0 is Paragraph }) as? Paragraph else {
      return NSAttributedString(string: fallbackText.isEmpty ? preparedSource.value : fallbackText, attributes: [
        .font: baseFont,
        .foregroundColor: textColor,
      ])
    }
    let renderer = InkRenderer(configuration: effectiveConfiguration)
    let context = InkTextContext(
      font: baseFont,
      foregroundColor: textColor,
      appearance: effectiveConfiguration.appearance,
      renderEnvironment: effectiveConfiguration.renderEnvironment
    )
    let result = NSMutableAttributedString()
    for child in paragraph.children {
      result.append(renderer.renderInline(child, context: context))
    }
    return result
  }
}

// MARK: - 常量

/// 渲染过程共用的固定常量。
enum InkRenderConstants {
  static let blockSeparator = "\n"
}

// MARK: - Renderer（context 下传递归）

/// 实例化的递归渲染器：持有 configuration 及解包的 appearance，沿 AST 向下传递 InkTextContext 生成 run。
private struct InkRenderer {

  let configuration: InkConfiguration

  private var appearance: InkAppearance { configuration.appearance }

  private var scalingTraits: UITraitCollection {
    configuration.renderEnvironment.traitCollection
  }

  private func scaledFont(_ font: UIFont, textStyle: UIFont.TextStyle = .body) -> UIFont {
    appearance.scaledFont(font, textStyle: textStyle, compatibleWith: scalingTraits)
  }

  private func scaledValue(_ value: CGFloat, textStyle: UIFont.TextStyle = .body) -> CGFloat {
    appearance.scaledValue(value, textStyle: textStyle, compatibleWith: scalingTraits)
  }

  /// 正文基准上下文：正文字号系统字体 + 正文色。块级递归的起点。
  var bodyContext: InkTextContext {
    InkTextContext(
      font: scaledFont(UIFont.systemFont(ofSize: appearance.text.fontSize), textStyle: .body),
      foregroundColor: appearance.text.color,
      appearance: appearance,
      renderEnvironment: configuration.renderEnvironment
    )
  }

  // MARK: - Document

  /// 按源块顺序渲染，并在相邻块之间使用唯一的 block separator。
  /// Thought fallback、suffix 与普通 Document 都经过这里，避免各递归入口自行决定
  /// 是否补换行而产生粘连或顺序漂移。
  func renderBlockSequence(_ blocks: [Markup], context: InkTextContext) -> NSMutableAttributedString {
    let result = NSMutableAttributedString()
    for (index, block) in blocks.enumerated() {
      result.append(renderBlock(block, context: context))
      if index < blocks.count - 1 {
        result.append(NSAttributedString(string: InkRenderConstants.blockSeparator))
      }
    }
    return result
  }

  func renderDocument(_ document: Document) -> NSAttributedString {
    renderBlockSequence(Array(document.children), context: bodyContext)
  }

  /// 纯文本渲染：整段按正文样式出一个段落，不解析任何 Markdown 标记。
  ///
  /// 走 `bodyContext` + `applyFixedLineHeight` 而不另搭一套度量：行高、基线偏移、
  /// Dynamic Type 缩放、连字与字距的归一化因此与正文段落完全同口径——同一段文字在
  /// 纯文本与 Markdown 两种模式下占的高度一致。
  func renderPlainText(_ text: String) -> NSAttributedString {
    guard !text.isEmpty else { return NSAttributedString() }
    let context = bodyContext
    let mutable = NSMutableAttributedString(string: text, attributes: [
      .font: context.font,
      .foregroundColor: context.foregroundColor,
    ])
    applyFixedLineHeight(
      to: mutable,
      lineHeight: scaledValue(appearance.text.lineHeight, textStyle: .body),
      spacingAfter: scaledValue(appearance.text.paragraphSpacing, textStyle: .body)
    )
    return mutable
  }

  // MARK: - Block dispatch

  /// 块级渲染枢纽。嵌套引用 / 嵌套列表的递归都经由这里，故深度在此递增，
  /// 到上界即摊平（见 `InkTextContext.maxDepth`）。
  func renderBlock(_ markup: Markup, context incoming: InkTextContext) -> NSAttributedString {
    guard !incoming.isAtDepthLimit else {
      return flattenedText(of: markup, context: incoming)
    }
    let context = incoming.deepened()

    switch markup {
    case let h as Markdown.Heading:
      return renderHeading(h, context: context)
    case let p as Paragraph:
      return renderParagraph(p, context: context)
    case let q as BlockQuote:
      return renderBlockQuote(q, context: context)
    case let ol as OrderedList:
      return renderList(items: Array(ol.listItems), ordered: true, start: Int(ol.startIndex), context: context)
    case let ul as UnorderedList:
      return renderList(items: Array(ul.listItems), ordered: false, start: 1, context: context)
    case let cb as Markdown.CodeBlock:
      // // 为什么 不传 context：
      // 围栏代码块和分割线在本通道仅作为富文本 fallback，它们内部的排版完全自给自足（等宽字体/背景色或横线），
      // 不受外层容器（如引用、列表）的字号/颜色派生影响，因此不需要接收 context。
      return renderCodeBlock(cb)
    case is Markdown.ThematicBreak:
      return renderThematicBreak()
    case let t as Markdown.Table:
      return renderTable(t, context: context)
    case let html as Markdown.HTMLBlock:
      return renderHTMLBlock(html, context: context)
    default:
      // 未知块：退化为拼接子块，保持 context。
      let result = NSMutableAttributedString()
      for child in markup.children {
        result.append(renderBlock(child, context: context))
      }
      return result
    }
  }

  // MARK: - Inline dispatch

  func renderInline(_ markup: Markup, context: InkTextContext) -> NSAttributedString {
    switch markup {
    case let t as Markdown.Text:
      return renderText(t, context: context)
    case let c as Markdown.InlineCode:
      return renderInlineCode(c, context: context)
    case let e as Emphasis:
      return renderInlineChildren(of: e, context: context.addingTrait(.traitItalic))
    case let s as Strong:
      return renderInlineChildren(of: s, context: context.addingTrait(.traitBold))
    case let st as Strikethrough:
      return renderInlineChildren(of: st, context: context.striking())
    case let l as Markdown.Link:
      return renderLink(l, context: context)
    case let img as Markdown.Image:
      return renderImage(img, context: context)
    case let html as InlineHTML:
      return renderInlineHTML(html)
    case is LineBreak:
      return NSAttributedString(string: "\n")
    case is SoftBreak:
      return NSAttributedString(string: " ")
    default:
      return renderInlineChildren(of: markup, context: context)
    }
  }

  /// 渲染行内子节点。
  ///
  /// 软换行单独处理：`SoftBreak` 节点只看得到自己、判断不了两侧是不是 CJK，
  /// 所以把空格推迟到下一个子节点渲染完再决定要不要补（见 `InkTextScript`）。
  /// `renderInline` 里的 `case is SoftBreak` 保留作兜底：别处若直接渲染单个
  /// 软换行节点，仍按 CommonMark 补空格。
  private func renderInlineChildren(of markup: Markup, context incoming: InkTextContext) -> NSAttributedString {
    // 行内递归枢纽（强调 / 加粗 / 删除线 / 链接都经由这里回到 renderInline），
    // 深度在此递增，到上界即摊平（见 `InkTextContext.maxDepth`）。
    guard !incoming.isAtDepthLimit else {
      return flattenedText(of: markup, context: incoming)
    }
    let context = incoming.deepened()

    let result = NSMutableAttributedString()
    // 上一个子节点是软换行、空格尚未落下
    var pendingSoftBreak = false

    for child in markup.children {
      if child is SoftBreak {
        pendingSoftBreak = true
        continue
      }

      let rendered = renderInline(child, context: context)
      if pendingSoftBreak {
        pendingSoftBreak = false
        let drop = InkTextScript.shouldDropSoftBreakSpace(
          between: result.string as NSString,
          and: rendered.string as NSString
        )
        if !drop {
          appendSoftBreakSpace(to: result)
        }
      }
      result.append(rendered)
    }

    // 尾部的软换行没有右侧字符可判，按 CommonMark 补空格
    if pendingSoftBreak {
      appendSoftBreakSpace(to: result)
    }
    return result
  }

  /// 补软换行的空格，属性继承前文。
  ///
  /// 裸空格没有 font / paragraphStyle / baselineOffset，会让这一行的 baseline
  /// 随布局路径变化，故继承已渲染尾部字符的属性。
  private func appendSoftBreakSpace(to target: NSMutableAttributedString) {
    let attributes = target.length > 0
      ? target.attributes(at: target.length - 1, effectiveRange: nil)
      : [:]
    target.append(NSAttributedString(string: " ", attributes: attributes))
  }

  // MARK: - 深度降级

  /// 把整棵子树里的文字摊平成一串，按当前 context 的字体与颜色出属性串。
  ///
  /// **用显式栈迭代，不递归**——本方法正是递归太深时的退路，自己再递归一遍
  /// 就在同一个地方爆栈。
  ///
  /// 只取 `Text` 与 `InlineCode` 的字面内容：走到这里的子树是病态嵌套（连续强调
  /// 标记之类），标记本身没有展示意义，文字才是用户要看的。块级子节点之间补换行，
  /// 免得嵌套列表的几十项挤成一行——那比丢样式更难读。
  private func flattenedText(of markup: Markup, context: InkTextContext) -> NSAttributedString {
    var pieces: [String] = []
    // 后进先出，所以倒序压栈才能按原文顺序取出
    var stack: [Markup] = Array(markup.children).reversed()

    while let node = stack.popLast() {
      switch node {
      case let text as Markdown.Text:
        pieces.append(text.string)
      case let code as Markdown.InlineCode:
        pieces.append(code.code)
      case is SoftBreak, is LineBreak:
        pieces.append(" ")
      default:
        // 块级边界换行；首块之前不加，避免摊平结果以空行开头
        if node is BlockMarkup, !pieces.isEmpty {
          pieces.append("\n")
        }
        stack.append(contentsOf: Array(node.children).reversed())
      }
    }

    return NSAttributedString(
      string: pieces.joined(),
      attributes: [
        .font: context.font,
        .foregroundColor: context.foregroundColor,
      ]
    )
  }

  // MARK: - Heading

  private func renderHeading(_ h: Markdown.Heading, context: InkTextContext) -> NSAttributedString {
    let level = h.level
    let textStyle: UIFont.TextStyle = {
      switch level {
      case 1: return .title1
      case 2: return .title2
      case 3: return .title3
      default: return .body
      }
    }()
    let size = appearance.heading.fontSize(forLevel: level)
    let lh = scaledValue(appearance.heading.lineHeight(forLevel: level), textStyle: textStyle)
    let spacing = scaledValue(appearance.heading.spacingAfter(forLevel: level), textStyle: textStyle)

    let weight = appearance.heading.fontWeight(forLevel: level)

    // 标题派生：标题字重 + 标题字号 + 标题色。行内子节点在此基础上再派生
    // （inlineCode 会 monospaced() 重置回等宽、link 会 coloring() 改色），互不覆盖。
    var headingContext = InkTextContext(
      font: scaledFont(UIFont.systemFont(ofSize: size, weight: weight), textStyle: textStyle),
      foregroundColor: appearance.heading.color,
      appearance: appearance,
      renderEnvironment: configuration.renderEnvironment
    )
    // 这里是新构造而非派生，要把已累积的递归深度带过来，否则引用 / 列表里的标题
    // 会把计数清零、丢掉上界保护（见 `InkTextContext.depth`）。
    headingContext.depth = context.depth
    let mutable = NSMutableAttributedString(attributedString: renderInlineChildren(of: h, context: headingContext))
    applyFixedLineHeight(to: mutable, lineHeight: lh, spacingAfter: spacing)
    return mutable
  }

  // MARK: - Paragraph

  private func renderParagraph(_ paragraph: Paragraph, context: InkTextContext) -> NSAttributedString {
    let mutable = NSMutableAttributedString(attributedString: renderInlineChildren(of: paragraph, context: context))
    applyFixedLineHeight(
      to: mutable,
      lineHeight: scaledValue(appearance.text.lineHeight, textStyle: .body),
      spacingAfter: scaledValue(appearance.text.paragraphSpacing, textStyle: .body)
    )
    return mutable
  }

  // MARK: - BlockQuote

  private func renderBlockQuote(_ blockQuote: BlockQuote, context: InkTextContext) -> NSAttributedString {
    let result = NSMutableAttributedString()
    let children = Array(blockQuote.children)

    // 引用派生：引用字号 + 引用色。行内 link 仍会 coloring() 覆盖回链接色（两者共存），
    // inlineCode 仍 monospaced()——因为是 context 下传而非事后回写，样式不再互踩。
    let quoteFont = scaledFont(UIFont.systemFont(ofSize: appearance.blockquote.fontSize), textStyle: .body)
    let quoteContext = context.withFont(quoteFont).coloring(appearance.blockquote.color)
    // 列表项内的引用：缩进必须叠加列表内容起点，否则引用会脱离所属列表项的层级
    //（归属正确性由 AST 结构保证，缩进由这里兑现）。
    let indent = scaledValue(appearance.blockquote.barWidth + appearance.blockquote.leftPadding, textStyle: .body)
      + context.listIndent

    for (index, child) in children.enumerated() {
      let isLast = index == children.count - 1
      let spacingAfter: CGFloat = scaledValue(isLast ? appearance.blockquote.spacingAfter : appearance.blockquote.innerSpacing, textStyle: .body)

      let part: NSMutableAttributedString
      if let paragraph = child as? Paragraph {
        // 段落：施加引用块行高 + 缩进（引用块的标准排版）。
        part = NSMutableAttributedString(attributedString: renderInlineChildren(of: paragraph, context: quoteContext))
        applyFixedLineHeight(to: part, lineHeight: scaledValue(appearance.blockquote.lineHeight, textStyle: .body), spacingAfter: spacingAfter) { para in
          para.firstLineHeadIndent = indent
          para.headIndent = indent
        }
      } else {
        // 非段落（嵌套 list / 代码块）：renderBlock 已设好各自的段落样式
        // （list 悬挂缩进、代码块行高），不再用 applyFixedLineHeight 全 range 覆盖——
        // // 为什么 只叠缩进不盖段落样式：
        // 否则会把子节点（如嵌套列表）特有的悬挂缩进、段后距等抹平成引用块的标准规格。
        // 所以这里只在其既有缩进上叠加引用的左缩进，保持子节点原本的段落几何形态。
        part = NSMutableAttributedString(attributedString: renderBlock(child, context: quoteContext))
        let fullRange = NSRange(location: 0, length: part.length)
        part.enumerateAttribute(.paragraphStyle, in: fullRange, options: []) { value, range, _ in
          guard let existing = (value as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle else { return }
          existing.firstLineHeadIndent += indent
          existing.headIndent += indent
          part.addAttribute(.paragraphStyle, value: existing, range: range)
        }
      }

      result.append(part)
      if !isLast {
        result.append(NSAttributedString(string: "\n"))
      }
    }

    let barInfo = InkBlockquoteBarInfo(
      color: appearance.blockquote.barColor,
      width: appearance.blockquote.barWidth
    )
    result.addAttribute(.inkBlockquoteBar, value: barInfo, range: NSRange(location: 0, length: result.length))
    return result
  }

  // MARK: - List

  private func renderList(items: [ListItem], ordered: Bool, start: Int, context: InkTextContext) -> NSAttributedString {
    let result = NSMutableAttributedString()

    // Marker 继承当前 block context。引用或 Thought 中的列表因此不会跳回全局正文
    // 字体/颜色，测量与显示也使用同一份派生 context。
    // 有序列表在该字体上叠加等宽数字，让同位数编号宽度恒定。
    let markerFont = ordered
      ? InkListMarkerMetrics.orderedMarkerFont(basedOn: context.font)
      : context.font
    let markers = items.enumerated().map { index, item in
      if ordered {
        if let checkbox = item.checkbox {
          let box = checkbox == .checked
            ? InkListMarkerMetrics.checkedBox
            : InkListMarkerMetrics.uncheckedBox
          return "\(start + index). \(box)"
        }
        return "\(start + index). "
      }
      if let checkbox = item.checkbox {
        return checkbox == .checked
          ? InkListMarkerMetrics.checkedBox
          : InkListMarkerMetrics.uncheckedBox
      }
      return InkListMarkerMetrics.bullet
    }

    // 缩进基准不读实际 marker 宽度的最大值——那会随流式新到的项变化、
    // 追溯推动已渲染项的正文列。改按预留位数一次算定，见 InkListMarkerMetrics。
    let reservesCheckbox = items.contains { $0.checkbox != nil }
    let markerWidth = ordered
      ? InkListMarkerMetrics.orderedIndent(
          font: context.font,
          reservedDigits: appearance.list.reservedMarkerDigits,
          highestNumber: start + max(0, items.count - 1),
          reservesCheckbox: reservesCheckbox
        )
      : InkListMarkerMetrics.unorderedIndent(font: context.font, reservesCheckbox: reservesCheckbox)
    let listIndent = context.listIndent
    let nestedListContext = context.withListIndent(listIndent + markerWidth)

    for (index, item) in items.enumerated() {
      let marker = markers[index]
      let markerAttr = NSMutableAttributedString(
        string: marker,
        attributes: [
          .font: markerFont,
          .foregroundColor: context.foregroundColor,
        ]
      )
      // 实际 marker 窄于基准时（如两位预留下的 "1. "）把差额补到 marker 尾部，
      // 使首行正文与折行后的正文落在同一列——否则首行会比续行靠左一位数字。
      // 走 kern 而非往 marker 里补空格：后者会进到用户复制出的文本里。
      let markerPadding = markerWidth - InkListMarkerMetrics.markerWidth(of: marker, font: markerFont)
      if markerPadding > 0, markerAttr.length > 0 {
        markerAttr.addAttribute(
          .kern,
          value: markerPadding,
          range: NSRange(location: markerAttr.length - 1, length: 1)
        )
      }

      let children = Array(item.children)
      let firstChildParagraph = children.first as? Paragraph
      var nestedBlocks: [NSAttributedString] = []

      // 只有源序列中的第一个 Paragraph 与 marker 同行；其余 child 严格保持原序。
      for (childIndex, child) in children.enumerated() {
        if childIndex == 0, firstChildParagraph != nil {
          continue
        }

        if child is OrderedList || child is UnorderedList {
          nestedBlocks.append(renderBlock(child, context: nestedListContext))
        } else if let paragraph = child as? Paragraph {
          // loose list 的续段复用列表内容列起点，避免脱离所属列表项。
          let continuation = NSMutableAttributedString(
            attributedString: renderInlineChildren(of: paragraph, context: context)
          )
          applyFixedLineHeight(
            to: continuation,
            lineHeight: scaledValue(appearance.text.lineHeight, textStyle: .body),
            spacingAfter: 0
          ) { para in
            para.firstLineHeadIndent = listIndent + markerWidth
            para.headIndent = listIndent + markerWidth
          }
          nestedBlocks.append(continuation)
        } else {
          nestedBlocks.append(renderBlock(child, context: nestedListContext))
        }
      }

      let line = NSMutableAttributedString()
      line.append(markerAttr)
      if let firstChildParagraph {
        line.append(renderInlineChildren(of: firstChildParagraph, context: context))
      }

      let hasNested = !nestedBlocks.isEmpty
      let itemSpacing: CGFloat = scaledValue(
        hasNested
          ? 0
          : ((index < items.count - 1) ? appearance.list.itemSpacing : appearance.list.spacingAfter),
        textStyle: .body
      )
      applyFixedLineHeight(
        to: line,
        lineHeight: scaledValue(appearance.text.lineHeight, textStyle: .body),
        spacingAfter: itemSpacing
      ) { para in
        para.firstLineHeadIndent = listIndent
        para.headIndent = listIndent + markerWidth
      }
      result.append(line)

      for (blockIndex, block) in nestedBlocks.enumerated() {
        result.append(NSAttributedString(string: InkRenderConstants.blockSeparator))
        let nested = NSMutableAttributedString(attributedString: block)
        if blockIndex == nestedBlocks.count - 1 {
          let nestedSpacing: CGFloat = scaledValue(
            (index < items.count - 1) ? appearance.list.itemSpacing : appearance.list.spacingAfter,
            textStyle: .body
          )
          let fullRange = NSRange(location: 0, length: nested.length)
          nested.enumerateAttribute(.paragraphStyle, in: fullRange, options: [.reverse]) { value, range, stop in
            if let para = (value as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle {
              para.paragraphSpacing = nestedSpacing
              nested.addAttribute(.paragraphStyle, value: para, range: range)
              stop.pointee = true
            }
          }
        }
        result.append(nested)
      }

      if index < items.count - 1 {
        result.append(NSAttributedString(string: InkRenderConstants.blockSeparator))
      }
    }
    return result
  }

  // MARK: - ThematicBreak（保持现状：富文本通道的占位实现；view 版走 InkThematicBreakBlock）

  private func renderThematicBreak() -> NSAttributedString {
    let thickness = scaledValue(appearance.thematicBreak.lineThickness, textStyle: .body)
    let para = NSMutableParagraphStyle()
    para.baseWritingDirection = .natural
    para.minimumLineHeight = thickness
    para.maximumLineHeight = thickness
    para.lineSpacing = 0
    para.paragraphSpacingBefore = 0
    para.paragraphSpacing = 0

    return NSAttributedString(
      string: "\u{200B}",
      attributes: [
        .font: UIFont.systemFont(ofSize: 1),
        .foregroundColor: UIColor.clear,
        .paragraphStyle: para,
        .strikethroughStyle: NSUnderlineStyle.single.rawValue,
        .strikethroughColor: appearance.thematicBreak.color,
        .baselineOffset: 0,
      ]
    )
  }

  // MARK: - CodeBlock（富文本通道 fallback；view 版走 InkCodeBlock）

  private func renderCodeBlock(_ codeBlock: Markdown.CodeBlock) -> NSAttributedString {
    let codeAppearance = appearance.codeBlock
    let raw = codeBlock.code
    let trimmed = raw.hasSuffix("\n") ? String(raw.dropLast()) : raw

    let padded = trimmed
      .split(separator: "\n", omittingEmptySubsequences: false)
      .map { " \($0) " }
      .joined(separator: "\n")

    let font = scaledFont(UIFont.monospacedSystemFont(ofSize: codeAppearance.fontSize, weight: .regular), textStyle: .body)
    let lh = scaledValue(codeAppearance.lineHeight, textStyle: .body)
    let spacing = scaledValue(codeAppearance.spacingToText, textStyle: .body)

    let para = lockedParagraphStyle(
      lineHeight: lh,
      spacingBefore: spacing,
      spacingAfter: spacing
    )

    let offset = baselineOffset(for: font, in: lh)

    return NSAttributedString(
      string: padded,
      attributes: [
        .font: font,
        .foregroundColor: codeAppearance.textColor,
        .backgroundColor: codeAppearance.backgroundColor,
        .paragraphStyle: para,
        .baselineOffset: offset,
      ]
    )
  }

  // MARK: - Table（富文本与流式展示 fallback）

  private func renderTable(_ table: Markdown.Table, context: InkTextContext) -> NSAttributedString {
    let result = NSMutableAttributedString()
    let tableConfig = configuration.appearance.table
    let separatorColor = tableConfig.separatorColor
    let separatorFont = context.font

    // 富文本 fallback 用粗体保留表头层级，并用文本分隔符维持可读列边界。
    let head = table.head
    let headCells = Array(head.cells)
    if !headCells.isEmpty {
      let headerStr = NSMutableAttributedString()
      for (i, cell) in headCells.enumerated() {
        let cellText = renderInlineChildren(of: cell, context: context.addingTrait(.traitBold))
        headerStr.append(cellText)
        if i < headCells.count - 1 {
          headerStr.append(NSAttributedString(string: "  │  ", attributes: [
            .font: separatorFont,
            .foregroundColor: separatorColor,
          ]))
        }
      }
      result.append(headerStr)
      result.append(NSAttributedString(string: "\n"))
    }

    let rows = Array(table.body.rows)
    for (rowIndex, row) in rows.enumerated() {
      let rowCells = Array(row.cells)
      let rowStr = NSMutableAttributedString()
      for (cellIndex, cell) in rowCells.enumerated() {
        let cellText = renderInlineChildren(of: cell, context: context)
        rowStr.append(cellText)
        if cellIndex < rowCells.count - 1 {
          rowStr.append(NSAttributedString(string: "  │  ", attributes: [
            .font: separatorFont,
            .foregroundColor: separatorColor,
          ]))
        }
      }
      result.append(rowStr)
      if rowIndex < rows.count - 1 {
        result.append(NSAttributedString(string: "\n"))
      }
    }

    return result
  }

  // MARK: - Inline Elements

  private func renderInlineCode(_ inlineCode: Markdown.InlineCode, context: InkTextContext) -> NSAttributedString {
    // 代码身份：等宽 + 环境字号（monospaced() 重置字重/traits），颜色回落到环境色。
    let font = context.monospaced().font
    let color = appearance.inlineCode.textColor ?? context.foregroundColor
    let bgInfo = InkInlineCodeBackgroundInfo(
      color: appearance.inlineCode.backgroundColor,
      cornerRadius: appearance.inlineCode.cornerRadius,
      insets: appearance.inlineCode.insets,
      height: appearance.inlineCode.backgroundHeight
    )

    var codeAttrs: [NSAttributedString.Key: Any] = [
      .font: font,
      .foregroundColor: color,
      .backgroundColor: appearance.inlineCode.backgroundColor,
      .inkInlineCodeBackground: bgInfo,
    ]
    // 处于链接内（如 [`code`](url)）时叶子也挂 .link，保持可点击。
    if let url = context.linkURL {
      codeAttrs[.link] = url
    }

    var marginAttrs: [NSAttributedString.Key: Any] = [
      .font: font,
      .kern: appearance.inlineCode.margin,
    ]

    if context.isStrikethrough {
      codeAttrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
      marginAttrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
    }

    let codeStr = NSAttributedString(string: inlineCode.code, attributes: codeAttrs)
    let leftMargin = NSAttributedString(string: "\u{200B}", attributes: marginAttrs)
    let rightMargin = NSAttributedString(string: "\u{200B}", attributes: marginAttrs)

    let result = NSMutableAttributedString()
    result.append(leftMargin)
    result.append(codeStr)
    result.append(rightMargin)

    return result
  }

  private func renderText(_ textNode: Markdown.Text, context: InkTextContext) -> NSAttributedString {
    if !configuration.inlineSyntaxes.isEmpty || configuration.appearance.latexRendering.isEnabled {
      // // 为什么 inline-syntax 优先：
      // 赋予业务自定义扩展（如 $标签$、@提及）最高优先级去拦截并处理文本。
      // 若某个扩展决定处理该片段并返回结果，就可以直接 early-return，不再走默认属性回落。
      // 用当前 context 的字体/颜色构造行内扩展上下文，使自定义组件与所在容器风格一致。
      let inlineContext = InkInlineContext(
        baseFont: context.font,
        textColor: context.foregroundColor,
        resolvedTextColor: context.resolvedForegroundColor,
        appearance: appearance
      )
      for syntax in configuration.inlineSyntaxes {
        if let rendered = syntax.render(text: textNode.string, context: inlineContext) {
          return rendered
        }
      }
      // LaTeX 是由配置开启的内置语法，而非在 enable 时捕获的一份样式快照。
      // 放在业务自定义语法之后，保留既有扩展点的优先级约定。
      if configuration.appearance.latexRendering.isEnabled,
         let rendered = InkLaTeXInlineSyntax(rendering: configuration.appearance.latexRendering)
           .render(text: textNode.string, context: inlineContext) {
        return rendered
      }
    }
    var plainText = configuration.appearance.latexRendering.isEnabled
      ? InkLaTeXSourcePreservation.restoreBracketDelimiters(in: textNode.string)
      : textNode.string
    plainText = InkThoughtScanner.stripThoughtTags(from: plainText)
    var attrs: [NSAttributedString.Key: Any] = [
      .font: context.font,
      .foregroundColor: context.foregroundColor,
    ]
    if let url = context.linkURL {
      attrs[.link] = url
    }

    if context.isStrikethrough {
      attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
    }

    // 斜体兜底：字体无 italic 变体时以人工倾斜模拟（emphasis 内的普通字体）。
    let resolvedObliqueness = context.resolvedObliqueness(for: plainText)
    if resolvedObliqueness != 0 {
      attrs[.obliqueness] = resolvedObliqueness
    }
    return NSAttributedString(string: plainText, attributes: attrs)
  }

  private func renderLink(_ link: Markdown.Link, context: InkTextContext) -> NSAttributedString {
    if let destination = link.destination, let url = URL(string: destination) {
      // TODO: v0.0.2 或以后考虑在 InkConfiguration 中引入 LinkSecurityPolicy，与 ImageSecurityPolicy 保持设计一致性。
      // 当前采用最小实现，硬编码允许的协议白名单，过滤 javascript: 等危险协议以防范 XSS 风险。
      let allowedSchemes: Set<String> = ["http", "https", "mailto", "tel"]
      let isSafe: Bool
      if let scheme = url.scheme?.lowercased() {
        isSafe = allowedSchemes.contains(scheme)
      } else {
        isSafe = true // 相对路径无 scheme，视为安全
      }

      if isSafe {
        // 派生：改为链接色 + 置入链接目标，下传给所有子节点的叶子。
        let linkContext = context.coloring(appearance.link.color).linking(url)
        return renderInlineChildren(of: link, context: linkContext)
      }
    }

    // 不安全的协议或无法解析的 URL，作为纯文本渲染，不附加 .link 属性，不改变颜色。
    return renderInlineChildren(of: link, context: context)
  }

  private func renderImage(_ image: Markdown.Image, context: InkTextContext) -> NSAttributedString {
    let rendering = appearance.imageRendering

    // 统一 source 解析：相对 URL 提供 baseURL 时解析为绝对地址，未提供时按
    // no-base-URL 契约回落占位（库不猜测来源）。
    guard rendering.isEnabled,
          let urlString = image.source else {
      return renderImagePlaceholder(image, context: context)
    }

    let source: ImageSource
    switch InkImageSourceResolution.resolve(from: urlString, rendering: rendering) {
    case .resolved(let resolved):
      source = resolved
    case .rejected:
      return renderImagePlaceholder(image, context: context)
    }

    if rendering.securityPolicy.rejectionReason(
      for: source,
      maxDataURLBytes: rendering.maxDataURLBytes
    ) != nil {
      return renderImagePlaceholder(image, context: context)
    }

    let attachment = InkImageAttachment(source: source, rendering: rendering, store: nil)
    let result = NSMutableAttributedString(attachment: attachment)
    result.addAttribute(.baselineOffset, value: 0, range: NSRange(location: 0, length: result.length))

    if let linkURL = context.linkURL {
      result.addAttribute(.link, value: linkURL, range: NSRange(location: 0, length: result.length))
    }

    return result
  }

  private func renderImagePlaceholder(_ image: Markdown.Image, context: InkTextContext) -> NSAttributedString {
    let display = image.plainText.isEmpty ? (image.source ?? "image") : image.plainText
    var attributes: [NSAttributedString.Key: Any] = [
      // 占位符跟随外层 block 的字号；拒绝来源时仍保持既有 secondary 色策略。
      .font: context.font,
      .foregroundColor: appearance.text.secondaryColor,
    ]
    if let linkURL = context.linkURL {
      attributes[.link] = linkURL
    }
    return NSAttributedString(string: "[\u{1F5BC} \(display)]", attributes: attributes)
  }

  private func renderHTMLBlock(_ html: Markdown.HTMLBlock, context: InkTextContext) -> NSAttributedString {
    let raw = html.rawHTML
    guard let scanResult = InkThoughtScanner.scan(from: raw) else {
      return NSAttributedString()
    }

    let thoughtConfig = appearance.thought
    let result = NSMutableAttributedString()

    if !scanResult.thoughtBody.isEmpty || !scanResult.isComplete {
      let headerFont = scaledFont(UIFont.systemFont(ofSize: thoughtConfig.headerFontSize, weight: .medium), textStyle: .body)
      let titleText = scanResult.isComplete ? thoughtConfig.completedTitle : thoughtConfig.title
      let headerText = scanResult.thoughtBody.isEmpty ? "💭 \(titleText)..." : "💭 \(titleText)\n"
      let headerAttr = NSAttributedString(
        string: headerText,
        attributes: [
          .font: headerFont,
          .foregroundColor: thoughtConfig.headerColor,
        ]
      )
      result.append(headerAttr)

      if !scanResult.thoughtBody.isEmpty {
        let bodyFont = scaledFont(UIFont.systemFont(ofSize: thoughtConfig.fontSize), textStyle: .body)
        let thoughtContext = context.withFont(bodyFont).coloring(thoughtConfig.textColor)
        let innerDoc = InkParser.parse(scanResult.thoughtBody)
        result.append(renderBlockSequence(Array(innerDoc.children), context: thoughtContext))
      }

      applyFixedLineHeight(
        to: result,
        lineHeight: scaledValue(thoughtConfig.lineHeight, textStyle: .body),
        spacingAfter: scaledValue(thoughtConfig.spacingAfter, textStyle: .body)
      )

      applyBackgroundColorIfAbsent(thoughtConfig.backgroundColor, to: result)
    }

    // 尾随正文保全（Suffix Preservation）：将闭合标签后的正文以当前上下文续接渲染
    if let suffix = scanResult.suffixContent, !suffix.isEmpty {
      if result.length > 0 {
        result.append(NSAttributedString(string: InkRenderConstants.blockSeparator))
      }
      let suffixDoc = InkParser.parse(suffix)
      result.append(renderBlockSequence(Array(suffixDoc.children), context: context))
    }

    return result
  }

  private func applyBackgroundColorIfAbsent(
    _ color: UIColor,
    to attributedString: NSMutableAttributedString
  ) {
    guard attributedString.length > 0 else { return }

    // Thought 提供容器底色；inline code、代码块及自定义语法已决定的子级背景必须保留。
    var rangesWithoutBackground: [NSRange] = []
    let fullRange = NSRange(location: 0, length: attributedString.length)
    attributedString.enumerateAttribute(.backgroundColor, in: fullRange) { value, range, _ in
      if value == nil {
        rangesWithoutBackground.append(range)
      }
    }
    for range in rangesWithoutBackground {
      attributedString.addAttribute(.backgroundColor, value: color, range: range)
    }
  }

  private func renderInlineHTML(_ inlineHTML: InlineHTML) -> NSAttributedString {
    let html = inlineHTML.rawHTML
    if InkThoughtScanner.startsWithThoughtTag(html) || InkThoughtScanner.isClosingThoughtTag(html) {
      return NSAttributedString()
    }
    if Self.isCustomEmptyTag(html) {
      return NSAttributedString()
    }
    let lower = html.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
    if lower.hasPrefix("<br") {
      return NSAttributedString(string: "\n")
    }
    return NSAttributedString()
  }

  private static let customEmptyTagPattern = try! NSRegularExpression(
    pattern: #"^<[a-zA-Z]+\s[^>]*/>$"#
  )

  private static func isCustomEmptyTag(_ html: String) -> Bool {
    let range = NSRange(html.startIndex..., in: html)
    return customEmptyTagPattern.firstMatch(in: html, range: range) != nil
  }

  // MARK: - 段落度量后处理（唯一允许的后处理：统一段落样式 + 逐 run 派生 baselineOffset）

  /// 按字体自身度量算基线偏移。
  ///
  /// 只服务围栏代码块：它整块用等宽字体、行高自成一档，不参与正文的 CJK 基线口径
  /// （见 `InkBaselineMetrics`）。正文与其它块走 `applyFixedLineHeight` 里的那条路径。
  private func baselineOffset(for font: UIFont, in fixedLineHeight: CGFloat) -> CGFloat {
    let delta = fixedLineHeight - font.lineHeight
    guard delta > 0 else { return 0 }
    return delta / 2
  }

  /// 关掉连字与自动字距，让每个 glyph 的度量走单字符独立计算路径。
  ///
  /// Latin 引用对（`“”` 等）在 CJK 上下文里，仅一个符号出现时被当作孤立 punct 用 CJK
  /// 字体的 glyph 渲染；两个配对符号同时出现时，TextKit 的 smart punct / ligature 路径
  /// 可能切换 glyph 变体，导致 line fragment 的 ascent 变化、baseline 浮动 ±1pt。
  /// 流式吐字时这对符号往往一帧内才配上对，表现为"上一行位置轻微漂移"。
  ///
  /// `kern` 只刷到没有显式 kern 的位置：列表 marker 的补位靠 kern 实现
  /// （见 `InkListMarkerMetrics`），无条件刷 fullRange 会把它覆盖成 0。
  private func normalizeGlyphMetrics(in mutable: NSMutableAttributedString, range: NSRange) {
    mutable.addAttribute(.ligature, value: 0, range: range)

    var unkerned: [NSRange] = []
    mutable.enumerateAttribute(.kern, in: range, options: []) { value, subrange, _ in
      if value == nil { unkerned.append(subrange) }
    }
    for subrange in unkerned {
      mutable.addAttribute(.kern, value: 0, range: subrange)
    }
  }

  private func lockedParagraphStyle(
    lineHeight: CGFloat,
    spacingBefore: CGFloat = 0,
    spacingAfter: CGFloat = 0
  ) -> NSMutableParagraphStyle {
    let para = NSMutableParagraphStyle()
    para.baseWritingDirection = .natural
    para.minimumLineHeight = lineHeight
    para.maximumLineHeight = lineHeight
    para.lineSpacing = 0
    para.paragraphSpacingBefore = spacingBefore
    para.paragraphSpacing = spacingAfter
    return para
  }

  private func applyFixedLineHeight(
    to mutable: NSMutableAttributedString,
    lineHeight: CGFloat,
    spacingBefore: CGFloat = 0,
    spacingAfter: CGFloat = 0,
    extraParagraphConfig: ((NSMutableParagraphStyle) -> Void)? = nil
  ) {
    guard mutable.length > 0 else { return }
    let fullRange = NSRange(location: 0, length: mutable.length)

    let para = lockedParagraphStyle(
      lineHeight: lineHeight,
      spacingBefore: spacingBefore,
      spacingAfter: spacingAfter
    )
    extraParagraphConfig?(para)
    mutable.addAttribute(.paragraphStyle, value: para, range: fullRange)

    normalizeGlyphMetrics(in: mutable, range: fullRange)

    // 仅派生：baselineOffset 是 run 自身 font 的纯函数，不改写 font/color 决定。
    mutable.enumerateAttribute(.font, in: fullRange, options: []) { value, range, _ in
      // 图片 attachment 由 renderImage 固定 baselineOffset=0，跳过文本居中偏移。
      var skipForImageAttachment = false
      mutable.enumerateAttribute(.attachment, in: range, options: []) { att, _, stop in
        if att is InkImageAttachment {
          skipForImageAttachment = true
          stop.pointee = true
        }
      }
      if skipForImageAttachment { return }

      let font = (value as? UIFont) ?? scaledFont(UIFont.systemFont(ofSize: appearance.text.fontSize), textStyle: .body)
      // 偏移按 CJK 度量算，不用 run 字体（SF）自身的 lineHeight——SF 不含汉字，
      // 用它的度量会把中文抬离居中位置（见 InkBaselineMetrics）
      let offset = InkBaselineMetrics.offset(for: font, fixedLineHeight: lineHeight)
      mutable.addAttribute(.baselineOffset, value: offset, range: range)
    }

    mutable.enumerateAttribute(.attachment, in: fullRange, options: []) { value, range, _ in
      guard let imgAttachment = value as? InkImageAttachment else { return }
      mutable.addAttribute(.baselineOffset, value: CGFloat(0), range: range)
      if imgAttachment.bounds.height > lineHeight {
        let paraRange = (mutable.string as NSString).paragraphRange(for: range)
        let currentPara = mutable.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle
        let updatedPara = InkImageParagraphStyle.elevating(
          currentPara,
          toAtLeast: max(lineHeight, imgAttachment.bounds.height)
        )
        mutable.addAttribute(.paragraphStyle, value: updatedPara, range: paraRange)
      }
    }
  }
}

extension InkConfiguration {
  /// 主线程同步渲染时，若尚未注入 trait 快照则自动捕获当前环境。
  func withResolvedRenderEnvironmentIfNeeded() -> InkConfiguration {
    guard Thread.isMainThread else { return self }
    var env = renderEnvironment
    var changed = false
    if env.userInterfaceStyle == .unspecified {
      env.userInterfaceStyle = MainActor.assumeIsolated { UITraitCollection.current.userInterfaceStyle }
      changed = true
    }
    if env.contentSizeCategory == .unspecified {
      env.contentSizeCategory = MainActor.assumeIsolated { UITraitCollection.current.preferredContentSizeCategory }
      changed = true
    }
    guard changed else { return self }
    var copy = self
    copy.renderEnvironment = env
    return copy
  }

  /// 流式渲染在主线程调用，显式捕获 trait 快照供后台 parse 使用。
  ///
  /// 仅当 ``InkConfiguration/renderEnvironment`` 中对应字段为 `.unspecified` 时才补全；
  /// 已注入的 `userInterfaceStyle` / `contentSizeCategory` 必须原样保留。
  func capturingRenderEnvironmentForBackgroundParse() -> InkConfiguration {
    guard Thread.isMainThread else { return self }
    var env = renderEnvironment
    var changed = false
    if env.userInterfaceStyle == .unspecified {
      env.userInterfaceStyle = MainActor.assumeIsolated { UITraitCollection.current.userInterfaceStyle }
      changed = true
    }
    if env.contentSizeCategory == .unspecified {
      env.contentSizeCategory = MainActor.assumeIsolated { UITraitCollection.current.preferredContentSizeCategory }
      changed = true
    }
    guard changed else { return self }
    var copy = self
    copy.renderEnvironment = env
    return copy
  }
}
