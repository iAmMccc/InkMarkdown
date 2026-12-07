# ExampleApp 演示用例目录（Demo Case Catalog）

参照 A2UI 测试台的导航形态（一级 Tab → 二级分段 → 分组 → 叶子）为 InkMarkdown
ExampleApp 设计的演示用例目录。本文件只定目录与粒度规则；每条 case 的最小输入与
期望，随骨架逐条填入。

## 验证分层（诚实边界）

- **确定性逻辑**（列宽 / 扫描器 / 分类器 / snapshot 决策）：由 `Tests/` 下 XCTest
  精确断言，是本目录每条 case 的"关联测试"。
- **视觉合成**：由本目录的 demo case 卡片 + 明示判据人眼逐条核（将来可加快照兜底）。
- **单一真相**：同一 fixture 既喂 XCTest 又喂 demo card，输入只写一份。

## 维度模型

一个 case = 以下各轴上的一个坐标点。

- **入口**（全局 toggle，非 Tab）：UIKit ⇄ SwiftUI。无孪生的 case 在对应模式下隐藏。
- **一级 Tab**：`组件 | 流式 | 配置 | 交互 | 错误 | 整页`
- 其余为正交叠加轴，不做笛卡尔全积，只取有意义的交点。

## 叶子粒度规则

一个 `DemoCase` = **一种处理方式**，不按 Markdown 元素个数切。

- 处理相近 → 合并为一个 case，内部用 variant 展示各成员。
- 处理独特 → 单列。
- 判据：**删掉某成员后该 case 还能否完整演示那条处理路径**——能则共用、该合并；
  不能则单列。

## 一级 Tab：组件

二级分段：`基础组件 | 扩展组件 | 组件关系`

### 基础组件（库内置）

行内组件
- `EmphasisStrongStrike` — 强调 · 加粗 · 删除线（同机制：run 上叠加字形/装饰属性，含叠加）
- `InlineCode` — 行内代码（等宽 + 背景底 + 内部不再解析）
- `Link` — 链接（含 Autolink 裸 URL；link 属性 + 点击分发 + 语义身份）
- `EscapeLineBreak` — 转义与换行（软/硬换行、反斜杠转义）

块状 · 文本
- `Heading` — 标题 H1–H6（同 handler，字号/间距分级）
- `Paragraph` — 段落
- `Blockquote` — 引用
- `ThematicBreak` — 分割线（内置 `InkBlockHandler`）

块状 · 列表
- `List` — 无序 · 任务列表（同列表布局，任务多 checkbox 装饰）
- `OrderedList` — 有序列表（序号右对齐，额外算 marker 宽度）

块状 · 富媒体（各自独立处理路径，全部单列）
- `CodeBlock` — 围栏代码块
- `Table` — 表格
- `Image` — 图片
- `LaTeX` — 公式
- `Mermaid` — 图表
- `Thought` — 思考块 `<think>`

### 扩展组件（宿主扩展点）

自定义块（`InkBlockHandler`，命中原本回落富文本的节点）
- `CustomCard` — 自定义卡片（H1ActionCard）
- `CustomFence` — 自定义围栏（info-string 触发）

重写内置（`InkBlockHandler`，命中内置节点，须压过默认 handler）
- `OverrideTable` — 重写表格
- `OverrideCodeBlock` — 重写代码块
- `OverrideHeading` — 重写标题

自定义行内（`inlineSyntaxes`，另一套扩展点）
- `CustomInline` — 自定义行内语法

### 组件关系（组合 / 嵌套 / 跨位）

嵌套
- `ListInQuote` — 引用套列表
- `TableInList` — 列表套表格
- `NestedQuote` — 多级引用

叠加
- `MixedInline` — 加粗 + 斜体 + 链接同段

跨位（同语义，行内 vs 块级）
- `ImageInlineVsBlock` — 图片 行内 / 块级
- `LaTeXInlineVsBlock` — 公式 行内 / 块级

## 其余一级 Tab（叶子占位，待填）

### 流式　二级：`文本流 | 组件流 | 终态收束`
- 文本流：`StreamText` 逐字吐字
- 组件流：`StreamUnclosedFence` 未闭合围栏半成品、`StreamTableRows` 表格逐行追加、
  `StreamThoughtFold` think 流式折叠
- 终态收束：`StreamPromotion` 流式→终态 promotion、`StreamWidthReconfig` 宽度变化重配

### 配置　二级：`排版 | 主题 | 布局`
- 排版：`FontScale` 字号缩放、`ParagraphSpacing` 段落间距、`LineSpacing` 行距
- 主题：`ThemeColor` 主题色、`DarkMode` 深色
- 布局：`Alignment` 对齐、`TableColumnMode` 列宽模式（wrap/scroll）

### 交互（无二级）
- `TapLink` 链接点击、`PreviewImage` 图片预览、`FullscreenDiagram` 图表全屏、
  `SortTable` 表格排序、`CopyTable` 表格复制、`FoldThought` think 折叠、`ScrollLongDoc` 长文滚动

### 错误 / 边界（无二级）
- `ImageFailFallback` 图片失败回退源码、`LaTeXFail` 公式失败、`MermaidFail` 图表失败、
  `AddonUnregistered` addon 未注册、`EmptyInput` 空输入、`OversizeInput` 超长超宽、
  `MalformedTable` 非法表格、`UnclosedTag` 未闭合标签

### 整页（综合 / 回归，收编现有大文档场景）
- `ComprehensiveReadme` 综合长文、`LocalFile` 本地 .md、`ServerJSON` 服务端 JSON、
  `RealSSEChat` 真实 SSE 对话、`PerfBaseline` 性能基线

## 与现有代码对应 / 迁移

- 现 `MainCategory(uikitEngine/swiftUIAdapter)` → 升为全局入口 toggle。
- 现扁平 `DemoScenario`（6 大场景）→ 并入 `整页` Tab 作回归层。
- 新增 `DemoCase`（骨架见 `ExampleApp/ExampleApp/Model/DemoCaseCatalog.swift`）：
  `id / title / tab / segment / group / assertion / expectation / input / linkedTest`。
  一级 Tab、二级分段、分组均为其字段。
