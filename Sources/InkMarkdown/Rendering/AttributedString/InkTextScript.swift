import Foundation

// 字符书写系统判定：按 Unicode 标量区分 CJK 与西文。
// 供软换行渲染决定该处的空格该补还是该吞（见 shouldDropSoftBreakSpace）。

/// 字符的书写系统判定。
///
/// 目前只服务软换行：Markdown 源码里的单个换行（`SoftBreak`）按 CommonMark
/// 要渲染成空格，这条规则是为西文定的——西文靠空格分词，换行处补空格才不会把
/// 两个单词粘成一个。
///
/// 中文不分词，补的空格会直接显示在句子中间。模型吐长句时经常在任意位置换行，
/// 结果就是正文里散落着莫名的空格。所以两侧都是 CJK 时吞掉这个空格。
enum InkTextScript {

  /// 判断是否属于 CJK（含中日韩文字、全角标点、假名）。
  ///
  /// 标点也算 CJK：`。` 后面换行同样不该补空格
  static func isCJK(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar.value {
    case 0x3000...0x303F,   // CJK 标点（、。「」等）
         0x3040...0x30FF,   // 平假名 / 片假名
         0x3400...0x4DBF,   // 扩展 A
         0x4E00...0x9FFF,   // 基本汉字
         0xF900...0xFAFF,   // 兼容汉字
         0xFF00...0xFF60,   // 全角字符
         0xFFE0...0xFFE6,   // 全角符号
         0x20000...0x2FA1F: // 扩展 B 及以后
      return true
    default:
      return false
    }
  }

  /// 软换行处是否该吞掉空格：两侧都是 CJK 才吞。
  ///
  /// 直接吃 NSString 而非 Swift String：调用点在逐段拼接的过程中，
  /// 转 Swift String 取 `last` 要做字素聚类、随文本变长是 O(n)，
  /// 这里按 UTF-16 下标 O(1) 取到就够判断
  static func shouldDropSoftBreakSpace(between left: NSString, and right: NSString) -> Bool {
    guard let tail = lastScalar(of: left), let head = firstScalar(of: right) else {
      // 任一侧为空（行首 / 行尾）时保留 CommonMark 的默认行为
      return false
    }
    return isCJK(tail) && isCJK(head)
  }

  /// 取末尾的 Unicode 标量，处理代理对
  private static func lastScalar(of s: NSString) -> Unicode.Scalar? {
    let len = s.length
    guard len > 0 else { return nil }
    let last = s.character(at: len - 1)
    // 低位代理：要和前一个高位代理合成才是完整标量
    if UTF16.isTrailSurrogate(last), len >= 2 {
      let prev = s.character(at: len - 2)
      if UTF16.isLeadSurrogate(prev) {
        return combine(lead: prev, trail: last)
      }
    }
    return Unicode.Scalar(last)
  }

  /// 取开头的 Unicode 标量，处理代理对
  private static func firstScalar(of s: NSString) -> Unicode.Scalar? {
    guard s.length > 0 else { return nil }
    let first = s.character(at: 0)
    if UTF16.isLeadSurrogate(first), s.length >= 2 {
      let next = s.character(at: 1)
      if UTF16.isTrailSurrogate(next) {
        return combine(lead: first, trail: next)
      }
    }
    return Unicode.Scalar(first)
  }

  private static func combine(lead: UTF16.CodeUnit, trail: UTF16.CodeUnit) -> Unicode.Scalar? {
    let value = (UInt32(lead) - 0xD800) * 0x400 + (UInt32(trail) - 0xDC00) + 0x10000
    return Unicode.Scalar(value)
  }
}
