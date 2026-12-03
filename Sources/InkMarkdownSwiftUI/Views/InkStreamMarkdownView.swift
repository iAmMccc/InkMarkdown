import Combine
import SwiftUI
import InkMarkdown

// 流式 Markdown 的 SwiftUI 入口：绑定 render session，桥接到 UIKit 的 InkMarkdownRepresentable。
// 只订阅 session 的 isPromoted 来驱动换树，其余状态留在会话内。

/// 流式 Markdown 渲染视图。
///
/// 绑定 `InkMarkdownRenderSession` 流式会话，支持打字机式逐字渲染，并在显示完成后
/// 自动提升为原生块级组件。会话持有从流式到终态共享的唯一 `InkConfiguration` 快照
/// 与思考块折叠态 SSOT；promotion 后仍绑定同一会话，由 Coordinator 在内部切换布局。
///
/// - Important: 本视图始终通过 `.streaming(session:)` 驱动 Representable，不在 body 中
///   切换为无 session 写回的 `.blocks` 模式，以免丢失 `isCollapsed` 等交互状态。
/// - Important: 宿主勿 `@ObservedObject` 整份 session；仅 `isPromoted` 会驱动 SwiftUI 换树。
///
/// ### 使用示例
/// ```swift
/// struct StreamingContentView: View {
///   @StateObject private var session = InkMarkdownRenderSession(configuration: .standard)
///
///   var body: some View {
///     VStack {
///       InkStreamMarkdownView(session: session)
///         .preferredMeasurementWidth(bubbleContentWidth)
///
///       Button("追加分片") {
///         session.append("## 实时标题\n这是流式内容...")
///       }
///       Button("完成输入") {
///         session.finish()
///       }
///     }
///   }
/// }
/// ```
public struct InkStreamMarkdownView: View {

  private let session: InkMarkdownRenderSession
  private let preferredMeasurementWidth: CGFloat
  @State private var isPromoted: Bool
  @Environment(\.inkPreferredMeasurementWidth) private var environmentPreferredMeasurementWidth

  /// 创建一个流式 Markdown 渲染视图。
  ///
  /// 配置由 `session` 在创建时确定，以保证流式阶段和终态 Block Promotion 使用同一份
  /// `InkConfiguration`。如需切换业务配置，请创建并绑定新的 render session。
  /// - Parameters:
  ///   - session: 驱动流式渲染的会话状态机对象。
  ///   - preferredMeasurementWidth: 宿主在首轮 layout 前提供的内容宽度（pt）；`<= 0` 时读取 ``preferredMeasurementWidth(_:)`` 环境值。
  public init(session: InkMarkdownRenderSession, preferredMeasurementWidth: CGFloat = 0) {
    self.session = session
    self.preferredMeasurementWidth = preferredMeasurementWidth
    _isPromoted = State(initialValue: session.isPromoted)
  }

  /// 创建一个流式 Markdown 渲染视图（省略参数名）。
  /// - Parameters:
  ///   - session: 驱动流式渲染的会话状态机对象。
  ///   - preferredMeasurementWidth: 宿主在首轮 layout 前提供的内容宽度（pt）；`<= 0` 时读取 ``preferredMeasurementWidth(_:)`` 环境值。
  public init(_ session: InkMarkdownRenderSession, preferredMeasurementWidth: CGFloat = 0) {
    self.session = session
    self.preferredMeasurementWidth = preferredMeasurementWidth
    _isPromoted = State(initialValue: session.isPromoted)
  }

  private var resolvedPreferredMeasurementWidth: CGFloat {
    preferredMeasurementWidth > 0 ? preferredMeasurementWidth : environmentPreferredMeasurementWidth
  }

  public var body: some View {
    InkMarkdownRepresentable(
      mode: .streaming(session: session),
      configuration: session.configuration,
      promotionGeneration: isPromoted,
      preferredMeasurementWidth: resolvedPreferredMeasurementWidth
    )
    .onReceive(session.$isPromoted) { isPromoted = $0 }
  }
}
