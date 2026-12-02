import UIKit
import CoreText

/// 行内渲染的样式上下文，随行内递归**向下传递**（context 下传，取代旧的 render-then-rewrite）。
///
/// 设计要义：每个行内节点基于父级 context **派生**出新 context 交给子节点；叶子节点
/// （Text / InlineCode / Image）在生成 run 时**一次性**挂上正确的 font / color / link，
/// 不再存在"先渲染子节点、父节点回头 enumerate 覆盖"的过程——样式互踩的 bug 从根上消除
/// （如标题里的行内代码不再被标题字体抹掉、链接色与引用色不再互相覆盖）。
///
/// 纯值语义：所有派生方法返回新实例，不修改自身。
struct InkTextContext {
  /// 是否有删除线
  var isStrikethrough: Bool = false

  /// 当前列表内容起点的累计缩进。根列表为 0；嵌套列表在父级内容起点上
  /// 叠加父级 marker 宽度，使列表排版不依赖固定层级常量。
  var listIndent: CGFloat = 0

  /// 当前递归层数，块级与行内共用一个计数——爆栈看的是**总**深度，不分哪种递归。
  ///
  /// 由 `renderBlock` / `renderInlineChildren` 两个递归枢纽在入口递增，
  /// 达到 ``maxDepth`` 时该子树摊平成纯文本，见 ``isAtDepthLimit``。
  var depth: Int = 0

  /// 递归层数上界。超过这一层的子树退化成纯文本，不再往下递归。
  ///
  /// ## 为什么需要上界
  ///
  /// `renderInlineChildren` → `renderInline` → `renderInlineChildren` 这条递归
  /// 的深度完全由输入决定，而连续的强调标记会**一对一层**地嵌套：`**` 重复 150 次
  /// 解析出 152 层 AST，模型把标记写乱时就能产出这种输入。块级同理，`> ` 重复
  /// 200 次解析出 202 层嵌套引用。
  ///
  /// 流式解析跑在 `InkStreamRenderer` 的解析队列上，`DispatchQueue` 的栈是 512KB
  /// （主线程 8MB）。每层递归要建 `NSMutableAttributedString`、派生 context、做
  /// 软换行的 CJK 判断，单层占栈不小——同样的输入在主线程扛得住、在解析队列上爆栈。
  ///
  /// ## 为什么是 64
  ///
  /// 真实内容嵌套不过三五层：200 行各自加粗的列表、单行内 200 个加粗段，AST 深度
  /// 都是 3；表格里混星号是 12。64 留足余量，又远离爆栈区间。
  ///
  /// 超限后的降级是"这段文字照样显示，只是不再带样式"——病态输入本来也没有有意义
  /// 的样式可言，而崩溃用户不可接受。
  static let maxDepth = 64

  /// 是否已到递归上界，调用方据此改走摊平路径。
  var isAtDepthLimit: Bool { depth >= Self.maxDepth }

  /// 当前基准字体：字号 / 字重 / traits / family 全部编码在内。
  var font: UIFont
  /// 当前前景色。
  var foregroundColor: UIColor
  /// 已在 trait 快照下解析的前景色 RGBA。
  var resolvedForegroundColor: InkLaTeXColor
  /// 若非 nil，表示当前处于某个链接内，叶子应挂 `.link`。随 context 下传，
  /// 使 `[**加粗**](url)`、`[`代码`](url)` 里的子节点都能带上链接目标。
  var linkURL: URL?
  /// 斜体兜底：当字体本身无 italic 变体（`withSymbolicTraits` 求不到）时，
  /// 记录一个 `.obliqueness` 值，由叶子 emit 时挂上，人工倾斜模拟斜体。
  /// 系统字体有 italic 变体、走不到这里；仅无 italic 变体的自定义字体需要。
  var obliqueness: CGFloat
  /// 当前 run 是否来自 emphasis；用于字体级联到无 italic 变体时合成倾斜。
  var requestsItalic: Bool
  /// 完整样式配置，供叶子读取其它样式项（如 inlineCode / link 色）。
  let appearance: InkAppearance
  /// 解析动态色时使用的 trait 快照。
  let renderEnvironment: InkRenderEnvironment

  init(
    font: UIFont,
    foregroundColor: UIColor,
    linkURL: URL? = nil,
    obliqueness: CGFloat = 0,
    requestsItalic: Bool = false,
    appearance: InkAppearance,
    renderEnvironment: InkRenderEnvironment
  ) {
    self.font = font
    self.foregroundColor = foregroundColor
    self.resolvedForegroundColor = InkLaTeXColor(resolving: foregroundColor, environment: renderEnvironment)
    self.linkURL = linkURL
    self.obliqueness = obliqueness
    self.requestsItalic = requestsItalic
    self.appearance = appearance
    self.renderEnvironment = renderEnvironment
  }

  // MARK: - 派生

  /// **叠加** trait（emphasis→italic，strong→bold），保留字号 / family / 其它 trait。
  /// 与 `monospaced()` 语义相反：那是重置，这是叠加。
  /// 若字体无该变体（`withSymbolicTraits` 返回 nil）则保持原字体——系统字体不会走到这。
  func addingTrait(_ trait: UIFontDescriptor.SymbolicTraits) -> InkTextContext {
    var traits = font.fontDescriptor.symbolicTraits
    traits.insert(trait)
    var copy = self
    if trait.contains(.traitItalic) {
      copy.requestsItalic = true
    }
    if let desc = font.fontDescriptor.withSymbolicTraits(traits) {
      copy.font = UIFont(descriptor: desc, size: font.pointSize)
    } else if trait == .traitItalic {
      // 字体无 italic 变体：退回人工倾斜（与旧 applyTrait 的 obliqueness 兜底一致）。
      copy.obliqueness = 0.25
    }
    return copy
  }

  /// **重置**到"代码身份"：换等宽 family + regular 字重，丢弃继承来的 bold/italic，
  /// 仅保留当前环境**字号**（标题里的行内代码 = 标题字号的等宽字，正文里 = 正文字号）。
  ///
  /// 注意与 `addingTrait` 语义相反——因此调用顺序无关：`**加粗里的 `code`**` 中，
  /// strong 先派生出 bold，inlineCode 再 `monospaced()` 会把 bold 丢弃，代码不加粗。
  ///
  /// 颜色不在此处理——由 inlineCode 渲染按 `appearance.inlineCode` 决定，
  /// 因为"是否回落到环境色"是样式策略，不该埋进字体派生。
  func monospaced() -> InkTextContext {
    var copy = self
    copy.font = UIFont.monospacedSystemFont(ofSize: font.pointSize, weight: .regular)
    // 代码身份：即便处于 emphasis 内也不倾斜，清掉斜体兜底。
    copy.obliqueness = 0
    copy.requestsItalic = false
    return copy
  }

  /// 返回当前文本所需的合成倾斜值。
  ///
  /// UIKit/Core Text 会为基准字体不含的字符选择级联字体；例如系统 italic 字体中的
  /// CJK glyph 可能落到无 italic 变体的 PingFang。此时 font descriptor 仍不足以表达
  /// 最终 glyph 的 emphasis，使用 `.obliqueness` 保留同一语义与可见效果。
  func resolvedObliqueness(for text: String) -> CGFloat {
    guard requestsItalic else { return obliqueness }
    guard obliqueness == 0 else { return obliqueness }
    let characters = Array(text.utf16)
    guard !characters.isEmpty else { return 0 }
    var glyphs = Array(repeating: CGGlyph(), count: characters.count)
    let supportsAllCharacters = characters.withUnsafeBufferPointer { charactersBuffer in
      glyphs.withUnsafeMutableBufferPointer { glyphsBuffer in
        guard let charactersBase = charactersBuffer.baseAddress,
              let glyphsBase = glyphsBuffer.baseAddress else {
          return true
        }
        return CTFontGetGlyphsForCharacters(
          font as CTFont,
          charactersBase,
          glyphsBase,
          characters.count
        )
      }
    }
    return supportsAllCharacters ? 0 : 0.25
  }

  /// 派生新前景色（link 上色等）。
  func coloring(_ color: UIColor) -> InkTextContext {
    var copy = self
    copy.foregroundColor = color
    copy.resolvedForegroundColor = InkLaTeXColor(resolving: color, environment: renderEnvironment)
    return copy
  }

  /// 置入链接目标，下传给所有子节点的叶子。
  func linking(_ url: URL) -> InkTextContext {
    var copy = self
    copy.linkURL = url
    return copy
  }

  /// 替换基准字体（block 节点派生子上下文时用，如 heading → bold + 标题字号）。
  func withFont(_ newFont: UIFont) -> InkTextContext {
    var copy = self
    copy.font = newFont
    return copy
  }

  /// 派生嵌套列表的内容起点，保留其它行内渲染状态。
  func withListIndent(_ indent: CGFloat) -> InkTextContext {
    var copy = self
    copy.listIndent = indent
    return copy
  }

  func striking() -> InkTextContext {
    var copy = self
    copy.isStrikethrough = true
    return copy
  }

  /// 进入下一层递归，深度 +1。
  ///
  /// 深度随 context 下传、按值回退，故不需要调用方配对地递减。
  func deepened() -> InkTextContext {
    var copy = self
    copy.depth += 1
    return copy
  }
}
