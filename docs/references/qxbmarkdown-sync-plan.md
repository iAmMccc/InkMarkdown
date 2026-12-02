# QXBMarkdown → InkMarkdown 同步迁移方案

> QXBMarkdown 是 InkMarkdown 的同源业务分叉。本文记录从 QXBMarkdown 回迁到 InkMarkdown 的
> **通用**增强项（已排除 QXB 业务特有件：`InkHighlightMark` 高亮 Mark、A2UI）。按 P 系列逐项落地、
> 逐项提交。两库注册制同源，迁移基本是加文件 / 加 handler / 适配接线，不动架构。

## 全局前提

- **Dynamic Type**：Ink 有 `scaledValue` / `scaledFont`，QXB 没有。从 QXB 搬来的数值 / 字体必须包一层缩放再用，不能直接搬。
- **两条渲染路径**：富文本 `InkAttributedRenderer` 改一处，块路径经 `render(markups:)` 两路同步；但表格 `InkTableRenderHelper`、代码块 `InkCodeBlockView` 是独立 view，需单独核对。
- **验证**：本会话无 iOS 构建工具，各项仅静态检查，Simulator 构建 / 测试由 owner 最终 review 时跑。

## P0 — 通用正确性 / 健壮性 / 流式稳定，独立低风险

- **P0-1 CJK 软换行吞空格**：搬 `InkTextScript`（纯函数 CJK 判定）；`InkAttributedRenderer.renderInlineChildren` 改挂起式软换行，两侧 CJK 才吞，补的空格继承前一 run 属性。来源 QXB `InkTextScript.swift` + `InkAttributedRenderer.swift:916-965`。（排版 + 行内双维共识）
- **P0-2 列表 marker 流式稳定**：新增 `InkListMarkerMetrics` + `InkAppearance.List.reservedMarkerDigits=2`，缩进按预留位数算、与项数解耦。**保留 Ink 的 `context.font` 上下文继承**（勿照搬 QXB 的 systemFont 退化），仅有序列表取 monospacedDigit 变体。改 `InkAttributedRenderer.swift:397-417`。（排版 + 流式 + 配置三维共识）
- **P0-3 富文本递归深度防护**：`maxInlineDepth=64` + 子树摊平降级，接到 Ink `InkRenderer` 递归入口。Ink 当前无界递归，病态嵌套（`**`×150、`>`×200）在流式小栈队列会崩。来源 QXB `InkAttributedRenderer.swift:219,887`。
- **P0-4 表格排序（文件拷入）**：`InkTableSorting` + `InkTableSortArrow` 零依赖，原样拷入 Ink。
  **与 P1-5 合并为一次落地**：只拷文件不接线，拷进来的就是死代码——这与"QXB `InkLineClassifier.image`
  未接线故不迁"用的是同一把尺子。

## P1 — 高价值，需在 Ink 架构上适配 / 接线

- **P1-5 表格排序接线**（已随 P0-4 一并落地）：Ink 无 `InkTableRowView`，在约束式表格上重写——箭头约束到表头 cell trailing、header 挂点击读实际 cell frame 命中、Reuse 判等纳入 sorting、流式未完置灰。牵动 `InkTableBlock`/`InkTableBlockView`/`InkTableRenderHelper`/`InkTablePresentation`/`InkStreamTableView`/`InkAppearance`。
- **P1-6 `InkStreamPacer` 时间基节奏**：纯 struct。把 `onDisplayFrame` 的整数 `charactersPerFrame` 换成按字/秒累积（60/120Hz 一致），`DisplayLinkTarget.onFrame` 取真实帧时长。**保留 `charactersPerFrame` 作关闭回退，不破坏 API**。（分歧已调和：流式维度实证 Ink 无等价，`Continuity/Session` 是块提升、与节奏正交）
- **P1-7 行内代码背景纵向对齐 + 多行切分**：`InkMarkdownLayoutManager` 读 `baselineOffset` + `splitByLines`。**排除** `<mark>` 高亮色带（业务）。与 P1-10 基线口径绑定。
- **P1-8 深色默认色 `.separator`**：blockquote 竖线 + 分割线，替 Ink 硬编码静态 rgba（深色几乎不可见）。仅默认值改动。
- **P1-9 `isPlainText` 纯文本模式**：跳过 Markdown 语义整段按正文渲染。纯增量开关，需进 `isSemanticallyEqualTo`。
- **P1-10 PingFang 基线 + 整段统一 offset + ligature/kern 归一化**（需专门设计，非照搬）：价值最高但 Ink 是逐 run、QXB 是整段后处理，机制不同。要适配 Ink 的 per-run context 结构，**连带同改 `InkTableRenderHelper`**（表格中文会顶出行外），`InkCodeBlockView` 保持不动。单独推进，别和 P0 混做。

## P2 — 通用但需适配 / 门控

- **P2-11 表格最小列宽** `minimumContentCharacters` + 水位填充（防窄列塌缩到一字一行）。
- **P2-12 表格精确 TextKit 测宽**（`lineFragmentPadding=0`，消除蹭字 / 多折行）。
- **P2-13 `InkTypewriterReveal` 逐字渐显** + `isRevealing` 事件 + resume 继续：**必须 opt-in、默认关**（`duration=0` 退化），标准库不默认吐字渐显。依赖 P1-6。
- **P2-14 图片地址改写闭包** `destinationTransform`：作 `baseURL` 的可选补充，产物仍过安全策略 / 规范化。
- **P2-15 Mermaid 矢量全屏查看器**：活 WKWebView 渲染 SVG（栅格放大会糊）。放进 `InkMarkdownMermaid` **addon 内部**，经 `InkImageBlock.tapAction=.callback` 触发；不内置、不加专用缓存。
  - 落地偏差：控制器实际放在核心 `Sources/InkMarkdown/Rendering/Mermaid/`，与 `InkMermaidImageRenderer` 并列。注入源码必须复用内部的 `InkMermaidBridgeEncoding`（跨模块不可见），把它改成 public 只为给 addon 用不合算。`InkMermaidViewer.html` 仍在 addon `Resources/`，控制器经 `InkGeneratedAddonRuntime.resourceBundle(owner: "mermaid")` 取——未 `register()` 则不加载，与离屏渲染同一条资源路径。

## P2 — 独立大工作项（单独立项）

- **P2-16 表格流式扩列**：QXB 手动 frame 行 + `syncColumnWidths`（O 行数纯赋值）+ `InkRenderedCell` SSOT，替 Ink 的"扩列全表重建"。牵连多文件且与排序耦合，需剥离"排序（功能）"与"扩列（流式稳定）"。大改造，单独评估。
  - 评估结论：拆三步落地，每步自身成立、不留半成品。
    - **16a 渲染 SSOT**：`InkRenderedCell` + `InkTablePresentation` 接纳时渲染一次，测宽 / 扩列判断 / 建行共用同一产物。自身收益是整表行内解析从两遍降到一遍，并消除"按 A 量、用 B 排"的属性漂移；也是 16b 测行高的前提。
    - **16b 手动 frame 行**：`InkTableRowView` 吸收列宽、行高、分隔线（CAShapeLayer 合成）与排序箭头摆放，替掉 `makeRow` 的每列约束链与独立分隔线视图。
    - **16c 扩列只同步列宽**：`syncColumnWidths` 把新列宽下发所有行，替掉 `.fullRebuild`（流式追加与宿主宽变化两条路径）。依赖 16b——约束布局下改列宽只能拆约束重建，手动 frame 下才是纯赋值。
  - 明确不随本项迁入：QXB 的 `isSelectable = false` + 自装链接点击手势。它省掉 `UITextInteraction` 的常驻开销，但代价是表格文字不可选中，属功能回退，与"扩列稳定"无关，另案评估。

## P3 — 低价值 / 按需

- **P3-17** Heading per-level 模型（字重 / h6 / spacingBefore）——API 破坏 + 间距模型冲突，慎。
  - 评估结论：拆三部分，两部分已落地，per-level 模型经决定**不做**。
    - **字重**（已落地）：此前硬编码 `.bold`，现由 `Heading.h1FontWeight` / `fontWeight` 配置。中文 Bold 与 Semibold 的观感差别比西文明显，整屏长文里标题用 Bold 偏重，宿主需要能换 `.semibold`。非破坏性新增，默认值不变。
    - **h6**（已落地，仅文档）：`fontSize/lineHeight/spacingAfter(forLevel:)` 的 `level == 1 ? ... : ...` 本就覆盖 H6，并非缺口；只是注释一直写作"H2~H5"，易被读成 H6 无样式，已订正为 H2~H6。
    - **per-level 模型**（不做）：QXB 的 per-level 默认值与 Ink 现值完全一致（19/30/16 与 17/28/8），收益不是视觉差异而是表达力——让宿主把 h2 与 h3 配成不同样式。而最常见的需求（只放大 H1）Ink 的 `h1XXX` + `XXX` 成对结构已覆盖。为这点表达力破坏公开 API、让下游改配置代码不划算。
    - **spacingBefore**（不做）：见"明确不迁"——与 Ink 的间距模型冲突，去重代价高。
- **P3-18** CodeBlock `spacingToText` 4→8、blockquote padding 对齐；`streamingBufferProjector`、`teardown()` 生命周期。
  - 评估结论：**四项均不迁**，理由逐项如下。
    - `spacingToText` 4→8：是设计口径而非缺陷，且本就是公开可配置项，宿主一行即可改。动默认值会改变所有现有宿主的视觉。
    - blockquote `spacingAfter` 12→16 / `leftPadding` 12→15：Ink 的 12 已与自身 `paragraphSpacing = 12` 同口径，QXB 的 16 对应它自己的 `paragraphSpacing = 16`——两边各自自洽，单独搬一个数过来反而打破 Ink 的自洽。`paragraphSpacing` 本身已在"明确不迁"里列为 Ink 设计口径。`leftPadding` 是纯数值差异，无口径论据。
    - `streamingBufferProjector`：Ink 已有 `sourceFilter`，作用位置与它完全相同——解析前对整段 buffer 做一次纯函数变换（见 `InkStreamRenderer.append` 的 filter 分支注释：filter 依赖完整源文本，故走全量解析 + 前缀 diff）。再加一个扩展点只会造成语义重叠，宿主不知该用哪个。
    - `teardown()`：QXB 需要它，是因为它的 `CADisplayLink` 直接以 renderer 为 target、强持有形成引用环，丢弃引用不会触发 `deinit`，被丢弃的实例留下永久运行的帧回调。Ink 用弱引用代理 `DisplayLinkTarget`（`weak var renderer`）从根上避免了这个环：丢引用即 `deinit` → `invalidate()`。需要显式提前释放时已有 `unbindTextView()`。属"Ink 更优"而非欠账。

## 明确不迁（Ink 更优或属特有）

- 基础机制（解析 / 注册制 / `BlockHandler` 多节点消费 / 语义复用判等）、`InkIncrementalMarkdownRenderer` 增量解析——Ink 领先一代。
- Ink 块层（`InkReusableBlock` / Dynamic Type / frame 测量 / a11y）、完整图片子系统、行内删除线 / 链接 scheme 校验 / 行内代码属性贯穿——Ink 更强。
- Thought（反向无源）、LaTeX（Ink 独有）、整个 SwiftUI 层（Ink 独有）。
- `InkLineClassifier.image`（QXB 死代码未接线）、Mermaid 专用缓存（与 Ink 统一后端重复）、Mermaid 内置集成（Ink addon 更优）。
- `blockInsets` / `paragraphSpacing`（Ink 设计口径）、`InlineCode.textColor`（Ink nil-跟随更好）、标题完整 `spacingBefore` 去重（代价高）、Mark 高亮（业务）。
