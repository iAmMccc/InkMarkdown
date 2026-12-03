import Markdown

// swift-markdown 解析入口的薄封装：把第三方 AST 的构造收敛到全项目唯一的一处。

/// 对 swift-markdown 解析入口的极简包装。
///
/// 刻意只包一行、不传解析选项：把第三方 AST 隔离在这个薄壳中，避免全项目到处引用 `Document(parsing:)`。
/// 目前不暴露底层解析选项，旨在收敛外部依赖；将来若需开启特定扩展（如 Strikethrough），
/// 统一在这里修改即可，无需改动使用侧代码。
public enum InkParser {
  public static func parse(_ source: String) -> Document {
    Document(parsing: source)
  }
}
