import Foundation

// 预处理后源码的内部标记类型：用类型区分"原始输入"与"已执行 sourceFilter 的派生片段"，
// 让内部递归渲染（Thought、suffix 等）不会再次触发非幂等的顶层预处理。

/// 已完成顶层预处理、可直接交给 Markdown parser 的内部源码值。
///
/// 该类型用于区分原始输入与已执行 `sourceFilter` 的派生片段，避免 Thought、
/// suffix 等内部递归渲染再次触发非幂等预处理。
struct InkPreparedMarkdownSource: Equatable, Sendable {
  let value: String

  init(preparedValue: String) {
    value = preparedValue
  }

  func trimmingCharacters(in characterSet: CharacterSet) -> InkPreparedMarkdownSource {
    InkPreparedMarkdownSource(
      preparedValue: value.trimmingCharacters(in: characterSet)
    )
  }
}
