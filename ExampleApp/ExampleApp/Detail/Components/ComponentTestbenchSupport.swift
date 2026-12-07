import UIKit
import Markdown
import InkMarkdown

// 组件用例台的渲染支撑：DemoConfigKind → InkConfiguration 的映射，以及扩展组件
// 所需的自定义/重写 InkBlockHandler、自定义行内语法 InkInlineSyntax 与配套视图。
// 重写 H1 直接复用既有的 H1ActionCardBlockHandler（见 RenderedListViewController.swift）。

/// 把一条 case 的 configKind 映射成实际渲染配置（含扩展点注册）。
enum DemoComponentConfig {

  static func make(
    for kind: DemoConfigKind,
    userInterfaceStyle: UIUserInterfaceStyle
  ) -> InkConfiguration {
    switch kind {
    case .plain:
      return DemoInkConfigurationBuilder.makeStaticConfiguration(userInterfaceStyle: userInterfaceStyle)

    case .richMedia:
      return DemoInkConfigurationBuilder.makeComponentsConfiguration(
        enableLaTeX: true, enableMermaid: true, enableImage: true,
        userInterfaceStyle: userInterfaceStyle
      )

    case .customCard:
      return withHandlers([DemoFencedBlockHandler(tag: "card", style: .card)], userInterfaceStyle)

    case .customFence:
      return withHandlers([DemoFencedBlockHandler(tag: "note", style: .note)], userInterfaceStyle)

    case .overrideTable:
      return withHandlers([DemoOverrideTableHandler()], userInterfaceStyle)

    case .overrideCodeBlock:
      return withHandlers([DemoOverrideCodeBlockHandler()], userInterfaceStyle)

    case .overrideHeading:
      return withHandlers([H1ActionCardBlockHandler()], userInterfaceStyle)

    case .customInline:
      var config = DemoInkConfigurationBuilder.makeStaticConfiguration(userInterfaceStyle: userInterfaceStyle)
      config.inlineSyntaxes = [DemoMentionInlineSyntax()]
      return config
    }
  }

  private static func withHandlers(
    _ handlers: [InkBlockHandler],
    _ userInterfaceStyle: UIUserInterfaceStyle
  ) -> InkConfiguration {
    var config = DemoInkConfigurationBuilder.makeStaticConfiguration(userInterfaceStyle: userInterfaceStyle)
    config.blockHandlers = handlers + InkConfiguration.defaultBlockHandlers
    return config
  }
}

/// 轻量 InkRenderableBlock：用一个视图工厂包成块。
struct DemoSimpleBlock: InkRenderableBlock {
  let make: () -> UIView
  func makeView() -> UIView { make() }
}

// MARK: - 自定义块：```card / ```note 围栏

/// 命中特定 info-string 的围栏代码块，渲染为自定义视图（原本会回落为代码块富文本）。
struct DemoFencedBlockHandler: InkBlockHandler {
  let tag: String
  let style: DemoFencedView.Style

  func canHandle(_ markup: Markup) -> Bool {
    (markup as? CodeBlock)?.language == tag
  }

  func makeBlock(from markup: Markup, configuration: InkConfiguration) -> InkRenderableBlock? {
    guard let code = markup as? CodeBlock, code.language == tag else { return nil }
    let text = code.code.trimmingCharacters(in: .whitespacesAndNewlines)
    return DemoSimpleBlock { DemoFencedView(text: text, style: style) }
  }
}

// MARK: - 重写内置：表格 / 代码块

/// 命中内置 Table，替换为宿主自定义视图（展示“已重写”而非内置表格样式）。
struct DemoOverrideTableHandler: InkBlockHandler {
  func canHandle(_ markup: Markup) -> Bool { markup is Markdown.Table }

  func makeBlock(from markup: Markup, configuration: InkConfiguration) -> InkRenderableBlock? {
    guard let table = markup as? Markdown.Table else { return nil }
    let dump = table.format()
    return DemoSimpleBlock { DemoOverrideTableView(dump: dump) }
  }
}

/// 命中内置 CodeBlock，替换为带语言条的卡片。
struct DemoOverrideCodeBlockHandler: InkBlockHandler {
  func canHandle(_ markup: Markup) -> Bool { markup is CodeBlock }

  func makeBlock(from markup: Markup, configuration: InkConfiguration) -> InkRenderableBlock? {
    guard let code = markup as? CodeBlock else { return nil }
    let language = code.language ?? "text"
    let body = code.code.trimmingCharacters(in: .newlines)
    return DemoSimpleBlock { DemoOverrideCodeView(language: language, code: body) }
  }
}

// MARK: - 自定义行内语法：@提及

/// 把文本里的 `@token` 渲染为蓝色加粗提及；无 `@` 时返回 nil 交还默认渲染。
struct DemoMentionInlineSyntax: InkInlineSyntax {
  func render(text: String, context: InkInlineContext) -> NSAttributedString? {
    guard text.contains("@") else { return nil }

    let result = NSMutableAttributedString()
    let base: [NSAttributedString.Key: Any] = [
      .font: context.baseFont,
      .foregroundColor: context.textColor,
    ]
    let mention: [NSAttributedString.Key: Any] = [
      .font: UIFont.systemFont(ofSize: context.baseFont.pointSize, weight: .semibold),
      .foregroundColor: context.appearance.link.color,
    ]

    var buffer = ""
    var index = text.startIndex
    func flushPlain() {
      if !buffer.isEmpty {
        result.append(NSAttributedString(string: buffer, attributes: base))
        buffer = ""
      }
    }
    while index < text.endIndex {
      let ch = text[index]
      if ch == "@" {
        flushPlain()
        var token = "@"
        var cursor = text.index(after: index)
        while cursor < text.endIndex, text[cursor].isLetter || text[cursor].isNumber {
          token.append(text[cursor])
          cursor = text.index(after: cursor)
        }
        if token.count > 1 {
          result.append(NSAttributedString(string: token, attributes: mention))
          index = cursor
          continue
        }
      }
      buffer.append(ch)
      index = text.index(after: index)
    }
    flushPlain()
    return result
  }
}

// MARK: - 配套视图

/// 自定义围栏视图：card = 紫色卡片；note = 带左色条的提示框。
final class DemoFencedView: UIView {
  enum Style { case card, note }

  init(text: String, style: Style) {
    super.init(frame: .zero)
    build(text: text, style: style)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private func build(text: String, style: Style) {
    let container = UIView()
    container.layer.cornerRadius = 10
    container.layer.cornerCurve = .continuous
    container.translatesAutoresizingMaskIntoConstraints = false
    addSubview(container)

    let label = UILabel()
    label.numberOfLines = 0
    label.text = text
    label.font = .systemFont(ofSize: 15)
    label.textColor = .label
    label.translatesAutoresizingMaskIntoConstraints = false
    container.addSubview(label)

    let bar = UIView()
    bar.translatesAutoresizingMaskIntoConstraints = false
    let leadingInset: CGFloat
    switch style {
    case .card:
      container.backgroundColor = UIColor(red: 0.93, green: 0.92, blue: 1.0, alpha: 1)
      leadingInset = 14
    case .note:
      container.backgroundColor = .secondarySystemBackground
      bar.backgroundColor = UIColor(red: 0.20, green: 0.55, blue: 0.95, alpha: 1)
      bar.layer.cornerRadius = 2
      container.addSubview(bar)
      leadingInset = 18
      NSLayoutConstraint.activate([
        bar.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 8),
        bar.topAnchor.constraint(equalTo: container.topAnchor, constant: 12),
        bar.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -12),
        bar.widthAnchor.constraint(equalToConstant: 4),
      ])
    }

    NSLayoutConstraint.activate([
      container.topAnchor.constraint(equalTo: topAnchor),
      container.bottomAnchor.constraint(equalTo: bottomAnchor),
      container.leadingAnchor.constraint(equalTo: leadingAnchor),
      container.trailingAnchor.constraint(equalTo: trailingAnchor),

      label.topAnchor.constraint(equalTo: container.topAnchor, constant: 12),
      label.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -12),
      label.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: leadingInset),
      label.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -14),
    ])
  }
}

/// 重写表格视图：用一个带边框的盒子 + 等宽转储，直观表明“内置表格已被替换”。
final class DemoOverrideTableView: UIView {
  init(dump: String) {
    super.init(frame: .zero)
    build(dump: dump)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private func build(dump: String) {
    layer.borderWidth = 1
    layer.borderColor = UIColor.separator.cgColor
    layer.cornerRadius = 10
    backgroundColor = .secondarySystemBackground

    let title = UILabel()
    title.text = "⟡ 自定义重写表格"
    title.font = .systemFont(ofSize: 13, weight: .semibold)
    title.textColor = .systemIndigo
    title.translatesAutoresizingMaskIntoConstraints = false
    addSubview(title)

    let body = UILabel()
    body.numberOfLines = 0
    body.text = dump
    body.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
    body.textColor = .label
    body.translatesAutoresizingMaskIntoConstraints = false
    addSubview(body)

    NSLayoutConstraint.activate([
      title.topAnchor.constraint(equalTo: topAnchor, constant: 10),
      title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
      title.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),

      body.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 8),
      body.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
      body.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
      body.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
    ])
  }
}

/// 重写代码块视图：顶部语言标签条 + 等宽代码体。
final class DemoOverrideCodeView: UIView {
  init(language: String, code: String) {
    super.init(frame: .zero)
    build(language: language, code: code)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private func build(language: String, code: String) {
    layer.cornerRadius = 10
    clipsToBounds = true
    backgroundColor = UIColor(white: 0.12, alpha: 1)

    let bar = UILabel()
    bar.text = "  \(language.uppercased())"
    bar.font = .systemFont(ofSize: 12, weight: .semibold)
    bar.textColor = .white
    bar.backgroundColor = UIColor(red: 0.20, green: 0.40, blue: 0.75, alpha: 1)
    bar.translatesAutoresizingMaskIntoConstraints = false
    addSubview(bar)

    let body = UILabel()
    body.numberOfLines = 0
    body.text = code
    body.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
    body.textColor = UIColor(white: 0.92, alpha: 1)
    body.translatesAutoresizingMaskIntoConstraints = false
    addSubview(body)

    NSLayoutConstraint.activate([
      bar.topAnchor.constraint(equalTo: topAnchor),
      bar.leadingAnchor.constraint(equalTo: leadingAnchor),
      bar.trailingAnchor.constraint(equalTo: trailingAnchor),
      bar.heightAnchor.constraint(equalToConstant: 26),

      body.topAnchor.constraint(equalTo: bar.bottomAnchor, constant: 10),
      body.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
      body.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
      body.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
    ])
  }
}

