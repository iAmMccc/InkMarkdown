import UIKit

// 把 InkThoughtScanner 的扫描结果包装成 InkThoughtBlock：区分对外终态入口与内部路由入口。
// 语法 SSOT 仍在 InkThoughtScanner，本文件只负责构造。

/// Thought 块构造策略；语法 SSOT 仍在 ``InkThoughtScanner``。
@MainActor
enum InkThoughtPresentationPolicy {

  /// 由 scan 结果构造终态或 handler 路由用的 ``InkThoughtBlock``。
  public static func makeBlock(
    from parsed: InkThoughtScanner.Result,
    configuration: InkConfiguration,
    isCollapsed: Bool? = nil
  ) -> InkThoughtBlock {
    InkThoughtBlock(
      thought: parsed.thoughtBody,
      isComplete: parsed.isComplete,
      config: configuration.appearance.thought,
      renderConfiguration: configuration,
      isCollapsed: isCollapsed
    )
  }

  /// 由已经过顶层预处理的 scan 结果构造内部路由 Block。
  static func makePreparedBlock(
    from parsed: InkThoughtScanner.Result,
    configuration: InkConfiguration,
    isCollapsed: Bool? = nil
  ) -> InkThoughtBlock {
    InkThoughtBlock(
      preparedThought: InkPreparedMarkdownSource(preparedValue: parsed.thoughtBody),
      isComplete: parsed.isComplete,
      config: configuration.appearance.thought,
      renderConfiguration: configuration,
      isCollapsed: isCollapsed
    )
  }

}
