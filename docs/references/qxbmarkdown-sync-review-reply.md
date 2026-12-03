# InkMarkdown 回迁改造 — 设计评审回复

> 对 [qxbmarkdown-sync-review-brief.md](qxbmarkdown-sync-review-brief.md) 第四节八个设计问题的逐项回复。
> 每项给结论、理由、以及是否落地。落地状态见文末。

## 1. 绝对列宽折算放在哪一层

**结论：保持 presentation 侧（Ink 现状），这是更干净的分层。**

前提先澄清：presentation 并不独立"知道"容器宽。`InkTableBlockView.layoutSubviews` 从自身 bounds 量出 `contentWidth(for:)`，再 `presentation.layout(contentWidth:)` 注入。容器宽始终由 view 从几何报上来，是入参不是 presentation 伸手拿的状态。

所以"两层都持有宽度"其实是：view 持有 **bounds**（它本就拥有的几何），presentation 持有**变换**，不是同一概念戴两顶帽子。QXB 的 `columnWidths(from:)` 在方法体里直接读 `bounds.width`，把折算耦合到活 view 状态，难测难推理。Ink 的 snapshot 是完备值类型，`InkTablePresentationTests` 能脱离 view 直接断言 `layoutWidths`——实打实的收益。

第三种（行视图按比例自算）否决：它把宽度逻辑撒进 N 个行视图，每行仍要同一组比例 + 同一容器宽，省不下传参，却丢掉 snapshot"所有行共用一组宽"的唯一保证点。16b 的全部意义就是让行变成无脑摆 frame 的东西。

唯一收紧点是命名/文档（已落地）：`columnWidths` = 内容需求（容器无关，SSOT）、`layoutWidths` = 折算结果（容器相关，行消费）。两者是"前容器 / 后容器"两个阶段，不是打架。

## 2. 扩列路径用"行数判等"

**结论：同意改成带信息的枚举（已落地），但盯住一个迁移风险。**

`rowViews.count == renderedRows.count` 是防御式再推导，presentation 本就知道答案。改为：

```swift
enum Update {
  case none
  case rows(appended: Int, widthsChanged: Bool)
  case fullRebuild   // 仅 replace / setHeaders 这种新接纳生命周期
}
```

view 端：`widthsChanged` 就 `syncColumnWidths(全部)`，再 append `appended` 个新行视图，不再数数猜对齐。

**风险**：原 guard 兜着"未知宽攒了多行、正宽到达时一个视图都没建"的场景。换枚举后这个 deferred → 正宽的首次转换必须显式映射成 `.fullRebuild`。`recomputeLayout` 在宽度转已知时本就发 fullRebuild，保持这条即可，并已在测试里钉"攒多行再给宽"的用例。

## 3. 渲染 SSOT 里"先按左对齐量宽、再换显示对齐"

**结论：把"测宽串"和"显示串"拆成两个独立构造（已落地），别复用同一 mutable 再改第二遍。**

绕的根源是一个 mutable 串先写测宽样式、测完再覆写显示对齐，中间藏着"测宽必须在覆写前"的时序不变量。拆开后各写一次、方向单一：

- 测宽串 = `inlineAttr + 左对齐`（`baselineOffset` 不影响水平步进，测宽不需要它）；
- 显示串 = `inlineAttr + paragraphStyle + baselineOffset`。

`renderInline`（唯一贵的一步）仍只跑一次，多出来的只是一遍 `addAttributes`，相对解析可忽略。类型层面的保护来自事实本身："测宽串从不参与显示、显示串从不参与测宽"，不再有时序依赖。

## 4. 行高缓存失效口径

**结论：不要加 `traitCollectionDidChange` 失效。推理成立，而且比设想更强（仅补文档，无需改代码）。**

整表对 trait 变化本就冻结，不只是行高缓存。`InkTableCellTextView` 的 `adjustsFontForContentSizeCategory = false`，字体与 `scaledLineHeight` 在 init 时从 `configuration.renderEnvironment.traitCollection` 捕获钉死。"宿主只改 trait 不重建配置"这条路径下文字根本不重排——此时单独失效行高反而制造不一致（按新 trait 算高、文字还是旧档位）。

不变量是：渲染锁定在捕获的 `InkRenderEnvironment` 快照上，trait 变更只能经 `InkConfiguration` 重建进入（那会整表重建）。已把这条写进 `InkTableRowView` 文档。唯一值得补的是引擎层一条"Dynamic Type 变化触发配置重建"的测试，但那是引擎契约、不是表格的事。

## 5. 末列拉宽口径在两处重复

**结论：比提共享方法更好的是让 `headerTapped` 直接命中已摆好的 frame（已落地）。**

`layoutSubviews` 已把真相（含末列拉宽）写进 `cells[index].frame`。`headerTapped` 不再平行重算 `isLast ? max(...) : ...`，改为对 `cells[i].frame` 做命中。tap 永远在 `layoutSubviews` 之后，`cells[].frame` 是权威值。漂移从根上消除：一处算列 x 范围，另一处读结果，比"提共享方法两处调用"更彻底。

## 6. `isSelectable` 配置化

**结论：现在别做。真实对立轴，但成本被低估，违反 YAGNI（未落地）。**

QXB 的省法不是设个 `false`：`isSelectable = false` 后系统不再回调 `shouldInteractWith`，链接点击要自装 `UITapGestureRecognizer` + TextKit 命中检测（QXB 那套 `characterIndexForGlyph`）。标准库现无这套。这不是一个 bool，是"不靠 UITextView 选中、自己做链接命中"的一整个特性。

硬约束 1 要求默认不变，开关须 opt-in、默认留 selectable。但在没有标准库宿主实际撞到大表性能墙前，为此端口一套并行链接命中机制是投机加特性。让 fork 先留着；真有场景再连完整链接路径一起加。

## 7. Mermaid 全屏控制器模块归属

**结论：控制器回 addon，`InkMermaidBridgeEncoding` 与 `bridgeThemeName` 提成 `package`（已落地）。**

三点理由：① 它是 WebKit 交互式查看器，不是 ADR-007 说的"生成 UIImage"，按职责归 addon；② 它加载的 `InkMermaidViewer.html` 本就在 addon bundle，代码与资源该同处；③ 编码器依赖是尾巴摇狗。

`package` 对库外消费者不可见，"只为 addon 用改 public 不合算"的顾虑消失。`InkMarkdownMermaid` 与核心在同一 Package.swift，`package` 跨 target 可见、对外隐藏——`InkMarkdownMermaid.swift` 已在用核心的 `package` 级 `InkGeneratedAddonRuntime`，证明路径通。`InkMermaidTheme` / `InkMermaidRenderError` 已是 public，无需动。

## 8. `measuringStorage` 共享与并发

**结论：按"注释过时"处理是对的，更准确是"注释从 QXB 抄来、在 Ink 的 `@MainActor` 下不成立"（已修注释）。**

git 定性：`@MainActor enum` 是 `3c2356e`(8/27) 加的；三件套版 `measureContentWidth` 连同"测量可能发生在后台解析队列上"的注释是本分支 `dd05471`(12/2) 才进的——注释诞生时类型早已是 `@MainActor`，是从 QXB 语境（parse 走后台队列）原样搬来的，在 Ink 不成立。共享 storage 无需加锁，正确。

两点：`@MainActor` 标注**应留**（碰 UIFont / NSLayoutManager / config.appearance，只被 view 调）；`measureContentWidth` 每次新建三件套现已无并发理由，但它是冷路径（只在列宽失效时付），不值得改，只把注释改成真实理由。**`firstBaselineOffset` 不共享要保留**——它有真实正确性理由（自然行高超过 lineHeight 时空建 storage 的基线与真实 UITextView 不符）。

---

## 落地状态

| 项 | 代码改动 | 文件 |
|---|---|---|
| 1 | 文档：澄清 columnWidths / layoutWidths 分工 | InkTablePresentation |
| 2 | `Update` → `.appendedRow(widthsChanged:)`，删行数判等 guard | InkTablePresentation / InkStreamTableView / 测试 |
| 3 | 测宽串与显示串拆分 | InkTableRenderHelper |
| 4 | 文档：trait 冻结不变量 | InkTableRowView |
| 5 | headerTapped 命中 cells[].frame | InkTableRowView |
| 6 | 不做 | — |
| 7 | 控制器移入 addon，编码器/主题名提 package | InkMarkdownMermaid / InkMermaidTypes |
| 8 | 修正 measureContentWidth 注释 | InkTableRenderHelper |

验证按项目策略为静态（`swiftc -parse`、调用点人工核对），运行时留终审。

