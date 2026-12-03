import UIKit

// 自定义 NSLayoutManager 及其配套：行内代码的圆角背景、引用块左侧竖线，都在绘制回调里画出。
// 顶部的 attribute key 与两个 *Info struct 承载这些标记的配置，随文字一起存在 textStorage。

/// 自定义 attribute key：标记行内代码区域，由 LayoutManager 绘制圆角背景。
public extension NSAttributedString.Key {
  static let inkInlineCodeBackground = NSAttributedString.Key("inkInlineCodeBackground")
  static let inkBlockquoteBar = NSAttributedString.Key("inkBlockquoteBar")
}

/// 行内代码背景配置（存储在 attribute value 中）
public struct InkInlineCodeBackgroundInfo {
  public let color: UIColor
  public let cornerRadius: CGFloat
  /// 内边距：背景向文字两侧扩展的距离
  public let insets: CGFloat
  /// 背景高度（nil 则使用行框高度）
  public let height: CGFloat?

  public init(color: UIColor, cornerRadius: CGFloat, insets: CGFloat, height: CGFloat? = nil) {
    self.color = color
    self.cornerRadius = cornerRadius
    self.insets = insets
    self.height = height
  }
}

/// 引用块竖线配置（存储在 attribute value 中）
public struct InkBlockquoteBarInfo {
  public let color: UIColor
  public let width: CGFloat
  public let cornerRadius: CGFloat

  public init(color: UIColor, width: CGFloat, cornerRadius: CGFloat = 1.5) {
    self.color = color
    self.width = width
    self.cornerRadius = cornerRadius
  }
}

/// 自定义 NSLayoutManager：
/// - 对标记了 `.inkInlineCodeBackground` 的文字绘制圆角背景
/// - 对标记了 `.inkBlockquoteBar` 的段落绘制左侧灰色竖线
public final class InkMarkdownLayoutManager: NSLayoutManager {

  /// 本次绘制的原点。
  ///
  /// `fillBackgroundRectArray` 收到的矩形在绘制坐标系里，而 `enumerateLineFragments`
  /// 给的是容器坐标系——两者差一个 origin。那个回调的签名里没有 origin，只能在这里记下来。
  ///
  /// 文档明确 `fillBackgroundRectArray` 由 `drawBackground` 调用，所以赋值先于使用。
  private var currentDrawOrigin: CGPoint = .zero

  public override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: CGPoint) {
    currentDrawOrigin = origin
    super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
    drawBlockquoteBars(forGlyphRange: glyphsToShow, at: origin)
  }

  public override func fillBackgroundRectArray(
    _ rectArray: UnsafePointer<CGRect>,
    count rectCount: Int,
    forCharacterRange charRange: NSRange,
    color: UIColor
  ) {
    guard let textStorage = textStorage else {
      super.fillBackgroundRectArray(rectArray, count: rectCount, forCharacterRange: charRange, color: color)
      return
    }

    var info: InkInlineCodeBackgroundInfo?
    textStorage.enumerateAttribute(.inkInlineCodeBackground, in: charRange, options: []) { value, _, _ in
      if let bg = value as? InkInlineCodeBackgroundInfo {
        info = bg
      }
    }

    guard let bgInfo = info, let context = UIGraphicsGetCurrentContext() else {
      super.fillBackgroundRectArray(rectArray, count: rectCount, forCharacterRange: charRange, color: color)
      return
    }

    // 文字自身的基线偏移。固定行高下字形不在行盒正中——它被抬了这么多
    // （见 InkAttributedRenderer 的段落度量后处理）。背景只按行盒居中的话会比文字
    // 高出同一个量，所以读出来一起抬，两者共用一个垂直口径。
    //
    // 不把它另存一份进 InkInlineCodeBackgroundInfo：那个值在渲染行内代码时还算不出来
    // （段落行高要等整块渲染完才锁定），而且多存一份就多一处要对齐。
    var baselineOffset: CGFloat = 0
    if charRange.length > 0, charRange.location < textStorage.length {
      let value = textStorage.attribute(.baselineOffset, at: charRange.location, effectiveRange: nil)
      baselineOffset = CGFloat((value as? NSNumber)?.doubleValue ?? 0)
    }

    // 这段文字实际占的那几行，由 TextKit 给出
    let lineBands = lineBands(forCharacterRange: charRange)

    context.saveGState()
    bgInfo.color.setFill()

    for i in 0..<rectCount {
      // 一个 rect 可能横跨多行，必须先按行切开，见 splitByLines
      for lineRect in Self.splitByLines(rectArray[i], lineBands: lineBands) {
        var rect = lineRect
        rect.origin.x -= bgInfo.insets
        rect.size.width += bgInfo.insets * 2
        if let h = bgInfo.height, h < rect.height {
          let delta = rect.height - h
          // 先居中于行盒，再补上文字自身的基线偏移。
          // 少了后半步背景就会比文字高出 baselineOffset（17pt 字体 / 行高 28 时是 2.1pt）
          rect.origin.y += delta / 2 + baselineOffset
          rect.size.height = h
        }
        let path = UIBezierPath(roundedRect: rect, cornerRadius: bgInfo.cornerRadius)
        path.fill()
      }
    }

    context.restoreGState()
  }
}

// MARK: - 行切分

extension InkMarkdownLayoutManager {

  /// 这段文字覆盖的那几行，每行的纵向范围（绘制坐标系）。
  ///
  /// 问 TextKit 要，不自己按行高推算：行高不一定处处相同（段落里混了别的字号、
  /// 带附件的行会更高），而 line fragment 是排版结果本身，没有前提条件。
  private func lineBands(forCharacterRange charRange: NSRange) -> [(minY: CGFloat, height: CGFloat)] {
    let glyphRange = self.glyphRange(forCharacterRange: charRange, actualCharacterRange: nil)
    var bands: [(minY: CGFloat, height: CGFloat)] = []
    enumerateLineFragments(forGlyphRange: glyphRange) { [weak self] rect, _, _, _, _ in
      guard let self else { return }
      bands.append((minY: self.currentDrawOrigin.y + rect.origin.y, height: rect.height))
    }
    return bands
  }

  /// 把一个可能横跨多行的 rect 按行切开。
  ///
  /// ## 为什么必须切
  ///
  /// `fillBackgroundRectArray` 给的是"覆盖背景区域的若干矩形"，**不保证一个矩形
  /// 对应一行**——相邻且左右边界相同的行会被合并成一个高矩形。一段跨 4 行的路径
  /// 可能只给 3 个矩形，中间那个高两行。
  ///
  /// 而背景要按 `height` 压矮（避免上下行的背景粘连），压的时候是"居中于矩形"。
  /// 对着一个两行高的矩形压，结果是在两行**之间**画出一条带子，两行各自都没有背景
  /// ——表现为"中间少一行"。
  ///
  /// 做法是用行的纵向范围去交这个矩形。不按行高整除反推行数：那要求段落里每行等高，
  /// 前提不成立时会静默退回原来的错误行为。
  ///
  /// - Parameter lineBands: 各行的纵向范围。为空（拿不到 line fragment）时原样返回
  ///   ——没有可靠依据时不猜
  private static func splitByLines(
    _ rect: CGRect,
    lineBands: [(minY: CGFloat, height: CGFloat)]
  ) -> [CGRect] {
    guard !lineBands.isEmpty else { return [rect] }
    // 容差 0.5pt：坐标是浮点算出来的，严格比较会把贴边的行判成不相交
    let pieces = lineBands.compactMap { band -> CGRect? in
      let top = max(rect.minY, band.minY)
      let bottom = min(rect.maxY, band.minY + band.height)
      guard bottom - top > 0.5 else { return nil }
      return CGRect(x: rect.origin.x, y: top, width: rect.width, height: bottom - top)
    }
    // 一行都没交上说明两边的坐标系对不上（理论上不会发生）。
    // 那种情况画原来的矩形，至少不会整段背景消失
    return pieces.isEmpty ? [rect] : pieces
  }
}

// MARK: - Blockquote Bar

extension InkMarkdownLayoutManager {

  private func drawBlockquoteBars(forGlyphRange glyphsToShow: NSRange, at origin: CGPoint) {
    guard let textStorage = textStorage, let textContainer = textContainers.first else { return }
    guard let context = UIGraphicsGetCurrentContext() else { return }

    let charRange = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)

    var barRanges: [(range: NSRange, info: InkBlockquoteBarInfo)] = []
    textStorage.enumerateAttribute(.inkBlockquoteBar, in: charRange, options: []) { value, range, _ in
      guard let info = value as? InkBlockquoteBarInfo else { return }
      barRanges.append((range, info))
    }

    guard !barRanges.isEmpty else { return }

    context.saveGState()

    for (range, info) in barRanges {
      let glyphRange = self.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
      var minY: CGFloat = .greatestFiniteMagnitude
      var maxY: CGFloat = 0

      enumerateLineFragments(forGlyphRange: glyphRange) { _, usedRect, _, _, _ in
        minY = min(minY, usedRect.origin.y)
        maxY = max(maxY, usedRect.origin.y + usedRect.size.height)
      }

      guard minY < maxY else { continue }

      let barRect = CGRect(
        x: origin.x + textContainer.lineFragmentPadding,
        y: origin.y + minY,
        width: info.width,
        height: maxY - minY
      )

      info.color.setFill()
      let path = UIBezierPath(roundedRect: barRect, cornerRadius: info.cornerRadius)
      path.fill()
    }

    context.restoreGState()
  }
}
