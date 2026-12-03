import CoreGraphics

// 吐字节奏器：以"字/秒"为参数，按真实帧间隔累积小数余额换算出每帧推进字符数，
// 使速度与帧率解耦、可降到每帧 1 字以下。由 InkStreamRenderer 的时间基路径驱动。

/// 吐字节奏控制器：把"每秒多少字"换算为"本帧推进多少字"。
///
/// ## 为什么需要它
///
/// ``InkStreamRenderer/charactersPerFrame`` 是整数步长，隐含两个问题：
///
/// 1. **降不到每帧 1 字以下**。整数步长下最慢就是 1 字/帧，60fps 即 60 字/秒。
///    要做到 30-40 字/秒必须允许小数步长并跨帧累积。
/// 2. **速度随实际帧率漂移**。renderer 给 displayLink 的
///    `preferredFrameRateRange` 是 30...60，系统降帧时同一个 `charactersPerFrame`
///    的实际吐字速度减半，观感不一致。
///
/// 本类型以"字/秒"为唯一参数，按真实帧间隔累积小数余额，使速度与帧率解耦。
///
/// ## 用法
///
/// ```swift
/// var pacer = InkStreamPacer(charactersPerSecond: 35)
/// // 每帧：
/// let step = pacer.advance(deltaTime: link.targetTimestamp - link.timestamp)
/// ```
///
/// 非线程安全，调用方需保证串行使用（当前由 `CADisplayLink` 在主线程驱动）。
public struct InkStreamPacer: Sendable {

  /// 每秒推进的字符数。
  ///
  /// 非正值按 1 处理，避免吐字停滞。
  public var charactersPerSecond: CGFloat {
    didSet {
      if charactersPerSecond <= 0 { charactersPerSecond = 1 }
    }
  }

  /// 不足一个字符的余额，跨帧累积。
  ///
  /// 35 字/秒、60fps 下每帧 0.583 字：第 1 帧余 0.583 不推进，第 2 帧累计 1.167
  /// 推进 1 字、留 0.167，如此循环。没有这个余额，小数步长会被整数截断为 0，吐字停死。
  private var remainder: CGFloat = 0

  /// 单帧最大推进量上限。
  ///
  /// 防御后台切回、断点暂停等造成的超长 deltaTime——否则一帧会把积压内容整段吐出，
  /// 表现为"一大段文字凭空出现"。
  private let maxStepPerFrame: Int

  /// - Parameters:
  ///   - charactersPerSecond: 每秒推进的字符数
  ///   - maxStepPerFrame: 单帧推进上限，防御超长帧间隔
  public init(charactersPerSecond: CGFloat = 35, maxStepPerFrame: Int = 12) {
    self.charactersPerSecond = charactersPerSecond > 0 ? charactersPerSecond : 1
    self.maxStepPerFrame = max(1, maxStepPerFrame)
  }

  /// 按帧间隔算出本帧应推进的字符数。
  ///
  /// - Parameter deltaTime: 本帧时长（秒）。应取 `CADisplayLink` 的
  ///   `targetTimestamp - timestamp`，而非假设 1/60。
  /// - Returns: 本帧推进的字符数，可能为 0（余额不足一个字符）。
  public mutating func advance(deltaTime: CFTimeInterval) -> Int {
    guard deltaTime > 0 else { return 0 }
    remainder += charactersPerSecond * CGFloat(deltaTime)
    guard remainder >= 1 else { return 0 }

    let step = Int(remainder.rounded(.down))
    remainder -= CGFloat(step)
    return min(step, maxStepPerFrame)
  }

  /// 清空累积余额。流重置时调用，避免上一轮余额渗入新内容。
  public mutating func reset() {
    remainder = 0
  }
}
