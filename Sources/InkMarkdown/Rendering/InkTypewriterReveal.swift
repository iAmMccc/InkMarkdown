import UIKit

// 逐字渐显状态：跟踪尚未走完渐显的尾部字符，每帧按揭示时刻缩放其颜色 alpha。
// 由 InkStreamRenderer 在主线程按帧驱动；duration 为 0 时整体是空操作。

/// 逐字渐显：每个字从揭示时刻起，在 `duration` 内由半透明渐变为不透明。
///
/// - 只缩放 alpha，颜色取自终态渲染产物，加粗 / 链接 / 自定义语法的配色自动保留。
/// - 只跟踪尚未走完渐显的尾部字符，不触碰已定稿文本。
/// - 按组合字符序列着色，避免拆散代理对 / emoji。
///
/// `duration` 为 0 时整体退化为空操作，``InkStreamRenderer`` 默认即是这个状态——
/// 标准库不默认吐字渐显。
public struct InkTypewriterReveal {

  /// 单字渐显时长（秒）。0 等于关闭渐显。
  ///
  /// 可变：整段一次性显示时要把它临时放长——逐字那 0.14s 是为单个字调的，
  /// 一整屏文字用同样的时长会像闪一下。
  public var duration: CFTimeInterval

  /// 新字符的起始 alpha。
  ///
  /// 0 会让新字完全不可见、显得"迟滞"；取 0.15-0.3 能看出字形轮廓正在浮现。
  public let minimumAlpha: CGFloat

  /// 第一个仍在渐显中的位置（UTF-16），之前的字符均已是终态颜色。
  private var base: Int = 0

  /// 从 `base` 起每个 UTF-16 单元的揭示时刻。
  private var revealTimes: [CFTimeInterval] = []

  public init(duration: CFTimeInterval, minimumAlpha: CGFloat = 0.2) {
    self.duration = max(0, duration)
    self.minimumAlpha = min(max(minimumAlpha, 0), 1)
  }

  /// 是否所有已揭示字符都已走完渐显。
  public var isSettled: Bool { revealTimes.isEmpty }

  /// 把已揭示位置同步到 `index`：新增字符记为 `time` 时刻揭示；内容收缩时截掉越界部分。
  public mutating func sync(revealedIndex index: Int, at time: CFTimeInterval) {
    guard duration > 0 else { return }
    let index = max(0, index)
    guard index >= base else {
      reset(revealedIndex: index)
      return
    }
    let tracked = base + revealTimes.count
    if index > tracked {
      revealTimes.append(contentsOf: repeatElement(time, count: index - tracked))
    } else if index < tracked {
      revealTimes.removeLast(tracked - index)
    }
  }

  /// 丢弃渐显状态，`index` 之前全部视为已定稿。
  ///
  /// 用于 textStorage 被整体按终态颜色重置之后（重新绑定 / reset / 解绑快进 /
  /// 解析版本变化导致的整段重写）。
  public mutating func reset(revealedIndex index: Int) {
    base = max(0, index)
    revealTimes.removeAll()
  }

  /// 按 `time` 刷新渐显中字符的颜色；走完渐显的字符恢复终态颜色并移出跟踪。
  ///
  /// - Parameters:
  ///   - time: 当前帧时刻，与 `sync` 使用同一时间基准
  ///   - textStorage: 目标 textStorage
  ///   - source: 终态渲染产物（颜色真源）
  ///   - defaultColor: `source` 未声明颜色时的兜底色
  ///
  /// - Important: 必须在主线程调用（操作 TextKit）。调用方 ``InkStreamRenderer``
  ///   由 `CADisplayLink` 在主线程驱动，契约天然成立。
  public mutating func apply(
    at time: CFTimeInterval,
    to textStorage: NSTextStorage,
    source: NSAttributedString,
    defaultColor: UIColor
  ) {
    // textStorage / source 比跟踪范围短（被裁剪）时先截掉越界部分，
    // 否则越界字符永远走不完渐显，isSettled 恒为 false，流结束回调会被卡住
    let limit = min(textStorage.length, source.length)
    if base + revealTimes.count > limit {
      sync(revealedIndex: limit, at: time)
    }
    guard !revealTimes.isEmpty else { return }

    let upper = base + revealTimes.count
    let text = source.string as NSString
    var cursor = alignedStart(base, in: text)
    var settledEnd = base
    var isSettledPrefix = true

    textStorage.beginEditing()
    // 逐个组合字符序列推进：每个字形拿一档 alpha，避免拆散代理对 / 组合记号
    while cursor < upper {
      let composed = text.rangeOfComposedCharacterSequence(at: cursor)
      let end = min(NSMaxRange(composed), upper)
      guard end > cursor else { break }
      // 组合字符可能被拆在两帧揭示，以最后一个单元为准，保证整个字形同步变化
      let revealTime = revealTimes[max(0, end - 1 - base)]
      let progress = min(max((time - revealTime) / duration, 0), 1)
      let factor = minimumAlpha + (1 - minimumAlpha) * CGFloat(progress)
      Self.paint(
        NSRange(location: cursor, length: end - cursor),
        factor: factor,
        textStorage: textStorage,
        source: source,
        defaultColor: defaultColor
      )

      // 揭示时刻从前到后单调不减，已走完的字符总是连续出现在开头
      if isSettledPrefix && progress >= 1 {
        settledEnd = end
      } else {
        isSettledPrefix = false
      }
      cursor = end
    }
    textStorage.endEditing()

    let settledCount = min(max(settledEnd - base, 0), revealTimes.count)
    revealTimes.removeFirst(settledCount)
    base += settledCount
  }

  // MARK: - Private

  /// 颜色取自 `source` 对应区间的 `foregroundColor` 并仅缩放其 alpha 分量，
  /// 因此加粗 / 标题 / 链接的各自配色都保留。factor 为 1 时直接写回终态颜色。
  private static func paint(
    _ range: NSRange,
    factor: CGFloat,
    textStorage: NSTextStorage,
    source: NSAttributedString,
    defaultColor: UIColor
  ) {
    // 同一字形区间内可能跨多个颜色 run（如"**粗体**普通"的边界），逐 run 处理
    source.enumerateAttribute(.foregroundColor, in: range, options: []) { value, subRange, _ in
      let base = (value as? UIColor) ?? defaultColor
      let color = factor >= 1 ? base : base.withAlphaComponent(alphaComponent(of: base) * factor)
      textStorage.addAttribute(.foregroundColor, value: color, range: subRange)
    }
  }

  /// 把起点对齐到组合字符序列边界，避免拆散代理对 / 组合记号产生乱码。
  private func alignedStart(_ location: Int, in text: NSString) -> Int {
    guard location > 0, location < text.length else { return max(0, location) }
    let composed = text.rangeOfComposedCharacterSequence(at: location)
    return composed.location == NSNotFound ? location : composed.location
  }

  private static func alphaComponent(of color: UIColor) -> CGFloat {
    var alpha: CGFloat = 1
    color.getRed(nil, green: nil, blue: nil, alpha: &alpha)
    return alpha
  }
}
