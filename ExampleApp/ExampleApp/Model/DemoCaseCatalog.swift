import Foundation

// 演示用例目录：组件 Tab 的 UIKit 用例数据（「一种处理方式」一条）。
// 维度模型与叶子粒度规则见 docs/references/demo-case-catalog.md。
// 本文件是纯数据（仅 Foundation）；configKind → 实际配置/扩展点的映射在
// ComponentTestbenchSupport.swift，渲染在 DemoCaseDetailViewController。

/// 入口模式：UIKit 引擎直用 vs SwiftUI 适配。本轮只做 UIKit。
enum DemoEntryMode: CaseIterable {
  case uikit
  case swiftUI

  var title: String {
    switch self {
    case .uikit: return "UIKit"
    case .swiftUI: return "SwiftUI"
    }
  }
}

/// 一级 Tab。本轮只实现 `component`。
enum DemoTab: CaseIterable {
  case component
  case streaming
  case configuration
  case interaction
  case error
  case fullPage

  var title: String {
    switch self {
    case .component: return "组件"
    case .streaming: return "流式"
    case .configuration: return "配置"
    case .interaction: return "交互"
    case .error: return "错误"
    case .fullPage: return "整页"
    }
  }
}

/// 二级分段（组件 Tab 用前三个）。
enum DemoSegment: CaseIterable, Equatable {
  case componentBasic
  case componentExtension
  case componentRelation

  var title: String {
    switch self {
    case .componentBasic: return "基础组件"
    case .componentExtension: return "扩展组件"
    case .componentRelation: return "组件关系"
    }
  }
}

/// 该 case 用哪套渲染配置 / 扩展点。详情页按此选配置、注册 handler。
enum DemoConfigKind: Equatable {
  case plain              // 标准静态渲染
  case richMedia          // 表格 / 图片 / LaTeX / Mermaid / Thought 全开
  case customCard         // 自定义块：```card 围栏
  case customFence        // 自定义围栏：```note 围栏
  case overrideTable      // 重写内置表格
  case overrideCodeBlock  // 重写内置代码块
  case overrideHeading    // 重写内置 H1
  case customInline       // 自定义行内语法 @提及
}

/// 一条演示用例 = 一种处理方式。
struct DemoCase {
  let id: String
  /// 显示名（纯中文）。
  let title: String
  let tab: DemoTab
  let segment: DemoSegment?
  /// 分组名（grouped list 的 section header）。
  let group: String
  /// 一句话判据：这条验证什么。
  let assertion: String
  /// 期望渲染结果的文字描述。
  let expectation: String
  /// 最小输入（Markdown）。
  let markdown: String
  let configKind: DemoConfigKind
}

/// 用例目录。本轮：组件 Tab 全 28 条（UIKit）。
enum DemoCaseCatalog {

  static let componentCases: [DemoCase] = basicCases + extensionCases + relationCases

  private static func co(
    _ id: String, _ title: String, _ segment: DemoSegment, _ group: String,
    _ assertion: String, _ expectation: String, _ markdown: String, _ kind: DemoConfigKind
  ) -> DemoCase {
    DemoCase(
      id: id, title: title, tab: .component, segment: segment, group: group,
      assertion: assertion, expectation: expectation, markdown: markdown, configKind: kind
    )
  }

  // MARK: 基础组件

  static let basicCases: [DemoCase] = [
    co("component.inline-emphasis", "强调、加粗、删除线", .componentBasic, "行内元素",
       "三者同机制（run 上叠加字形/装饰属性），含叠加",
       "斜体、加粗、删除线各自生效；`***粗斜***` 同时加粗+斜体",
       "普通 *斜体* **加粗** ~~删除线~~，以及 ***粗斜体*** 叠加。", .plain),
    co("component.inline-code", "行内代码", .componentBasic, "行内元素",
       "等宽字体 + 背景底，且内部不再解析",
       "`**x**` 原样显示星号，不被当作加粗",
       "行内代码 `let x = **not bold**` 内部星号应原样保留。", .plain),
    co("component.inline-link", "链接与自动链接", .componentBasic, "行内元素",
       "link 属性 + 点击分发 + 配色；裸 URL 自动成链",
       "显式链接与裸 URL 均可点击、着色",
       "显式 [苹果官网](https://www.apple.com) 与自动链接 <https://www.swift.org>。", .plain),
    co("component.inline-escape", "转义与换行", .componentBasic, "行内元素",
       "反斜杠转义 + 软/硬换行归一",
       "`\\*` 显示为星号；行尾两空格产生硬换行",
       "转义星号 \\* 不触发强调。\n第一行末尾两空格硬换行  \n第二行。", .plain),
    co("component.block-heading", "标题（一到六级）", .componentBasic, "文本块",
       "默认主题只把 H1 单独加大加粗；H2–H6 同字号，不做逐级字号渐变",
       "H1 为 19pt 粗体；H2–H6 均为 17pt，层级靠字重与间距区分",
       "# H1\n## H2\n### H3\n#### H4\n##### H5\n###### H6", .plain),
    co("component.block-paragraph", "段落", .componentBasic, "文本块",
       "段落间距与自动换行",
       "两段之间有块间距，长段自动折行",
       "第一段，较长的一段文字用于观察自动折行与行距表现表现表现。\n\n第二段，与上段之间应有段落间距。", .plain),
    co("component.block-blockquote", "引用", .componentBasic, "文本块",
       "引用样式 + 内部仍走行内解析",
       "引用块有左边界/缩进，内部加粗生效",
       "> 引用里的 **加粗** 与 *斜体* 仍然生效。\n> 第二行引用。", .plain),
    co("component.block-thematic-break", "分割线", .componentBasic, "文本块",
       "内置 InkBlockHandler，独立成块",
       "上下两段之间出现一条水平分割线",
       "上面一段。\n\n---\n\n下面一段。", .plain),
    co("component.block-list", "无序与任务列表", .componentBasic, "列表",
       "无序与任务同列表布局，任务多一个 checkbox 装饰",
       "圆点项与可勾选项对齐一致",
       "- 无序项一\n- 无序项二\n- [ ] 未完成任务\n- [x] 已完成任务", .plain),
    co("component.block-ordered-list", "有序列表", .componentBasic, "列表",
       "序号右对齐，须额外算 marker 宽度",
       "个位与两位数序号右对齐，正文左边界齐平",
       "1. 第一项\n2. 第二项\n3. 第三项\n...\n10. 第十项（两位数序号对齐）", .plain),
    co("component.media-code-block", "代码块", .componentBasic, "富媒体",
       "围栏代码独立成块，等宽、保留缩进",
       "代码按原样等宽展示，不做 Markdown 解析",
       "```swift\nlet blocks = InkBlockRenderer.render(md, configuration: config)\n// **不会**被加粗\n```", .plain),
    co("component.media-table", "表格", .componentBasic, "富媒体",
       "列宽测量 + 对齐 + 长按复制",
       "三列按内容定宽、按分隔行对齐，可长按复制",
       "| 组件 | 渲染 | 交互 |\n|:---|:---:|---:|\n| Table | InkTableBlock | 横滑/复制 |\n| Image | InkImageBlock | 点击全屏 |", .richMedia),
    co("component.media-image", "图片", .componentBasic, "富媒体",
       "异步加载 + 块级独占 + 点击全屏",
       "图片占位后加载完成，点击可全屏",
       "![自然风光](https://picsum.photos/seed/ink-case/640/360)", .richMedia),
    co("component.media-latex", "数学公式", .componentBasic, "富媒体",
       "块级公式本地渲染、居中",
       "积分公式居中成图展示",
       "$$\n\\int_{-\\infty}^{+\\infty} e^{-x^2}\\,dx = \\sqrt{\\pi}\n$$", .richMedia),
    co("component.media-mermaid", "流程图", .componentBasic, "富媒体",
       "WebKit 本地生图位图",
       "流程图渲染为位图展示",
       "```mermaid\nflowchart LR\n  A[源码] --> B[解析] --> C[渲染]\n```", .richMedia),
    co("component.media-thought", "思考块", .componentBasic, "富媒体",
       "<think> 标签识别为可折叠思考块",
       "思考内容进入独立折叠卡片，不混入正文",
       "<think>这是模型的思考过程，应被收进思考块。</think>\n\n这是对用户可见的正文回答。", .richMedia),
  ]

  // MARK: 扩展组件

  static let extensionCases: [DemoCase] = [
    co("component.custom-card", "自定义卡片", .componentExtension, "自定义块",
       "InkBlockHandler 命中原本回落富文本的 ```card 围栏，新增块",
       "```card 围栏渲染为紫色卡片，而非代码块",
       "```card\n这是宿主自定义的卡片内容\n```", .customCard),
    co("component.custom-fence", "自定义提示框", .componentExtension, "自定义块",
       "```note 围栏触发自定义 callout",
       "note 围栏渲染为带左色条的提示框",
       "```note\n这是一条提示（callout），由自定义 handler 渲染。\n```", .customFence),
    co("component.override-table", "重写表格", .componentExtension, "重写内置块",
       "handler 命中内置 Table 节点、压过默认渲染",
       "表格不再是内置样式，而是宿主自定义视图",
       "| A | B |\n|---|---|\n| 1 | 2 |", .overrideTable),
    co("component.override-code-block", "重写代码块", .componentExtension, "重写内置块",
       "handler 命中内置 CodeBlock、替换为带语言条的卡片",
       "代码块顶部出现语言标签条",
       "```json\n{ \"overridden\": true }\n```", .overrideCodeBlock),
    co("component.override-heading", "重写标题", .componentExtension, "重写内置块",
       "handler 命中 H1、替换为业务卡片（复用 H1ActionCard）",
       "H1 变成浅紫卡片，其余标题走默认",
       "# 被重写的一级标题\n\n## 二级标题保持默认\n\n正文段落。", .overrideHeading),
    co("component.custom-inline", "自定义提及", .componentExtension, "自定义行内",
       "inlineSyntaxes 命中 @提及、着色加粗，与内置行内共存",
       "@name 高亮为蓝色，普通 **加粗** 仍生效",
       "你好 @mccc，欢迎来到 @InkMarkdown，这里 **加粗** 也正常。", .customInline),
  ]

  // MARK: 组件关系

  static let relationCases: [DemoCase] = [
    co("component.nest-list-in-quote", "引用内列表", .componentRelation, "嵌套",
       "引用块内的列表不提升为根级",
       "列表整体缩进在引用块内",
       "> 引用开头：\n>\n> - 项一\n> - 项二", .plain),
    co("component.nest-table-in-list", "列表内表格", .componentRelation, "嵌套",
       "列表项内的表格保持列表缩进",
       "表格作为列表项续内容，左缘与项文本对齐",
       "1. 第一项，后接表格：\n\n   | A | B |\n   |---|---|\n   | 1 | 2 |", .richMedia),
    co("component.nest-nested-quote", "多级引用", .componentRelation, "嵌套",
       "多级引用逐层缩进",
       "二级引用比一级再缩进一层",
       "> 一级引用\n>\n> > 二级引用\n> >\n> > > 三级引用", .plain),
    co("component.overlay-mixed-inline", "多种行内样式叠加", .componentRelation, "叠加",
       "同一段内多种行内样式叠加、互不破坏",
       "加粗+斜体+链接+行内代码在同段共存",
       "这段里有 **加粗**、*斜体*、[链接](https://apple.com)、`代码` 与 ***粗斜*** 同时出现。", .plain),
    co("component.span-image", "图片的行内与块级", .componentRelation, "跨位",
       "同语义图片：行内随文、块级独占",
       "行内图标随文字基线，独占行图片成块",
       "行内图标 ![i](https://placehold.co/18x18/2563eb/ffffff/png?text=i) 混排。\n\n![块级图](https://picsum.photos/seed/span/480/240)", .richMedia),
    co("component.span-latex", "公式的行内与块级", .componentRelation, "跨位",
       "同语义公式：行内随文、块级居中",
       "行内公式嵌在句中，块级公式独立居中",
       "行内 \\(a^2+b^2=c^2\\) 嵌在句子里。\n\n$$\ne^{i\\pi}+1=0\n$$", .richMedia),
  ]
}
