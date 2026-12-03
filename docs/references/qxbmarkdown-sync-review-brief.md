# InkMarkdown 回迁改造 — 设计评审材料

> 用途：请评审者审查本轮改造的**设计选择**，并在薄弱处给出更好的方案。
> 不必复述已知事实，重点请放在第四节列出的待决问题上。

## 一、需求背景

两个仓库同源：

| | 路径 | 定位 |
|---|---|---|
| **InkMarkdown** | `/Users/mancong/Desktop/Github/InkMarkdown` | 标准库，对外提供通用 Markdown 渲染能力 |
| **QXBMarkdown** | `/Users/mancong/Desktop/QXBSpecs/QXBMarkdown` | 从 Ink 分叉出的业务 fork，在真实 App（启信宝 iOS）里被长文、流式 SSE、大表格反复打磨过 |

QXBMarkdown 在业务压力下积累了一批**通用**改进（性能、流式稳定性、排版正确性），但也混着大量**业务专属**内容（自定义 directive、Thought 块、特定设计稿数值）。

**需求**：把其中通用的那部分回迁到 InkMarkdown，业务专属的留在 fork；每一项都要判断"是通用缺陷修复，还是业务口径偏好"。

两边架构已有代差，Ink 在若干方面更先进（见第五节），所以**不是把 QXB 的代码搬过来，而是按 Ink 的架构重新实现同一个意图**。

## 二、硬约束

1. **Ink 是标准库**：公开 API 稳定性有价值；默认值变化会改变所有现有宿主的视觉。
2. **不迁业务口径**：设计稿数值、业务语法、业务专属缓存一律不进标准库。
3. **不留死代码**：拆分实施时，每个提交都必须自身成立——不允许"先搬一个暂时没人调用的工具类"。
4. **iOS 15 最低版本**，UIKit + TextKit 1，SPM 包。
5. **本轮只做静态检查**（`swiftc -parse`、`git diff --check`、调用点与边界人工核对），不跑编译与模拟器——这是项目既定的验证策略，模拟器验证由人工在终审时做。所以**所有运行时行为都是未经执行验证的**，评审时请把这一点当作已知风险。

## 三、改动清单

分支 `优化`，范围 `ba5f438..96fa130`（19 个后续提交：17 个代码提交 + 2 个文档提交，32 文件，+2429/-344）。
迁移计划与逐项结论：`docs/references/qxbmarkdown-sync-plan.md`。

优先级分档含义：P0 正确性缺陷 / P1 通用且有明确收益 / P2 需适配或门控 / P3 低价值按需。

### P0（正确性）

| 项 | 问题 | 做法 |
|---|---|---|
| P0-1 CJK 软换行 | 中文段落里的软换行被渲染成一个空格，断句处多一个空隙 | 软换行两侧吞空格 |
| P0-2 列表标记缩进 | 缩进按"当前最大序号"算，流式吐到第 10 项时整列表左移 | 新增 `InkListMarkerMetrics` 作标记度量 SSOT，缩进按**预留位数**算定；标记字体用 font feature 开等宽数字 |
| P0-3 递归深度 | 病态嵌套（深层引用/列表）递归渲染爆栈 | `InkTextContext` 带 `depth`，上界 64，触顶降级为扁平化文本 |

P0-2 的一个细节：右对齐补偿最初写成 `firstLineHeadIndent + padding`，违反了既有测试断言的"列表项左侧无缩进"契约，改为把补偿放在标记末字符的 `.kern` 上——契约保住，复制出去的文本也干净。

### P1（通用收益）

| 项 | 内容 |
|---|---|
| P1-5/P0-4 表头排序 | 配置 `InkTableSorting` + 双 chevron 箭头 + 点击命中 + 测宽为箭头预留 |
| P1-6 时间基吐字 | `InkStreamPacer`：吐字速度按 `charactersPerSecond` 与真实帧长计算，与帧率解耦 |
| P1-7 行内代码背景 | 背景按行切分并对齐基线（原先多行行内代码的圆角背景错位） |
| P1-8 默认色 | 引用竖线、分割线默认色改 `.separator`（原静态 `#666666` + 10% 透明在深色模式下几乎不可见） |
| P1-9 `isPlainText` | 纯文本模式，跳过解析直接走固定行高 |
| P1-10 基线度量 | `InkBaselineMetrics`：基线偏移按 PingFang 的 1.4 行高比算，不按 SF 自身度量 |

P1-10 有一处**自我否决**值得评审注意：我最初设计成"按段落内容是否含 CJK 选择度量口径"，随后意识到流式场景下同一段落从 `Hello` 长成 `Hello 世界` 会翻转口径、把已显示的文字抖动 1.74pt，于是改为恒定按 CJK 度量，并把这个论证写进了类型文档。

### P2

| 项 | 内容 |
|---|---|
| P2-11 | wrap 模式列宽下限（`minimumContentCharacters` + 水位填充），窄列不再一字一行 |
| P2-12 | 列宽测量改用与显示一致的 TextKit 配置（`lineFragmentPadding = 0`） |
| P2-13 | 逐字渐显 `InkTypewriterReveal`，**默认关闭**（`duration = 0` 退化为无操作）——标准库不该默认吐字渐显 |
| P2-14 | 图片地址改写闭包 `destinationTransform`，作 `baseURL` 的补充；产物仍过完整的 scheme 分类与安全策略 |
| P2-15 | Mermaid 矢量全屏查看器 |
| P2-16 | 表格流式扩列（本轮最大改动，见下） |

#### P2-15 Mermaid 全屏查看器（`d8e9be2`）

聊天流里的 Mermaid 是离屏栅格截图，放大就糊；全屏页用活 `WKWebView` 渲染 SVG。

- 新增 `InkMermaidViewer.html`（addon `Resources/`），与截图用的 `InkMermaidBridge.html` 共享 `mermaid.min.js` + `InkMermaidBridge.js`，只换样式与 viewport
- 控制器 `InkMermaidFullscreenController` 经 `InkGeneratedAddonRuntime.resourceBundle(owner:)` 取资源
- 源码经 `InkMermaidBridgeEncoding` 作 JS 字符串字面量注入；导航只放行本地 file URL 的 `.other`
- 顺带修了一个真 bug：主题名映射此前以三元表达式硬编码在离屏渲染器里。`InkMermaidTheme.rawValue` 是 `light/dark`（也是生成图缓存的 `styleIdentity`），而 mermaid 的浅色主题叫 `default`、没有 `light`。全屏页若直接传 rawValue，mermaid 收到不存在的主题名，图会和聊天流里那张不一样。提为 `bridgeThemeName` 共享映射

**已知妥协**：计划原定把控制器放进 addon 模块，初版放在核心 `Sources/InkMarkdown/Rendering/Mermaid/`。原因是注入必须用内部的 `InkMermaidBridgeEncoding`，跨模块不可见，而把它改成 public 只为给 addon 用不合算。html 仍在 addon `Resources/`。

> 评审后已落地（见 [qxbmarkdown-sync-review-reply.md](qxbmarkdown-sync-review-reply.md) 第 7 节）：控制器移入 addon `Sources/InkMarkdownMermaid/`；`InkMermaidBridgeEncoding` 与 `bridgeThemeName` 提成 `package`（对库外消费者仍不可见，不走 public）。

#### P2-16 表格流式扩列（`ac1eac0` + `1500fef`）

**原始问题**：Ink 的流式表格在"新行把某列撑宽"时走整表重建（摘掉全部行、重新建视图）。行内是 Auto Layout，列宽写在约束里，改宽度只能拆约束重建。流式表每吐几行就可能扩列，长表上表现为卡住。

拆成三步落地，每步自身成立：

**16a 渲染 SSOT**（`ac1eac0`）
此前测宽与建行各自调一次 `renderInline`：整表行内解析跑两遍，且两边各自构造属性，一旦漂移（段落样式、`baselineOffset` 少设一样）就是"按 A 量、用 B 排"，列宽差几 pt，表现为蹭字或多折一行。

- 新增 `InkRenderedCell { attributedText, contentWidth }`
- `InkTableRenderHelper.renderCell/renderRow` 一处定案属性与内容宽；`measureContentWidth` 降为 private，内容宽只能随产物产出
- `InkTablePresentation` 在"接纳"时渲染并缓存，snapshot 带上产物；测宽与建行都吃产物
- 扩列判断直接读 `rendered.contentWidth`，从"每列重渲染一次"降为 O(列数) 比较

**16b 手动 frame 行 + 16c 扩列只同步列宽**（`1500fef`，合并提交——`updateColumnWidths` 若没有调用者就是死代码）

新增 `InkTableRowView` 接管一行：
- 各格手动摆 frame。列宽在建行前已算定，是确定的数，不需要求解器参与。原先每列约 11 条约束，237 行 11 列的表要解两万多条，而 Auto Layout 求解是超线性的
- 行高自测（`intrinsicContentSize`）：内容宽装得下就是单行，直接取行高、不排版；只有折行的格子才真排一次
- 底边线与列间线合成一条 path 交给一个 `CAShapeLayer`。不用 `draw(_:)`：它按 bounds 分配 backing store，超长单元格折行后行高可达上万 pt
- 单元格 padding 改由 `InkTableCellTextView.textContainerInset` 吃掉，去掉每格一层只为加 padding 的父视图
- 排序箭头摆放与表头点击命中移入本视图，`InkTableHeaderRowView` 删除

配套：
- snapshot 的 `widthMode(.ratio/.fixed)` 换成绝对 `layoutWidths`（手动 frame 只认绝对数），折算口径未变
- scroll 模式给容器补一条 `width == 各列宽之和`、优先级 `.defaultHigh` 的约束，让既有的"不小于可视宽"在窄表时取胜。原先横向滚动范围是靠行内各格宽度约束链撑出来的
- 行间分隔线不再往栈里插独立视图。底边线算进行高，**整表高度因此比原先多一条线的厚度**（最后一行的底线与容器下边框重合，预期视觉无差别）

### P3

- **P3-17 部分落地**：标题字重开放配置（`h1FontWeight` / `fontWeight`，默认仍 `.bold`，视觉零变化）；订正文档口径（`forLevel:` 本就覆盖 H6，注释一直写作 H2~H5）。per-level 模型（h1…h6 各一份 `Level`）经决定**不做**：QXB 的 per-level 默认值与 Ink 现值完全一致，收益只是表达力，不值得破坏公开 API。
- **P3-18 四项全部不迁**，理由见第五节。

## 四、请重点评审的设计问题

以下是我自己认为最薄弱、或在两种方案间摇摆过的地方。**这是本材料的主要目的。**

### 1. 绝对列宽的折算放在哪一层？（最想要意见）

现状：`InkTablePresentation`（数据/测量层）算出绝对 `layoutWidths` 放进 snapshot，view 层直接下发给行视图。
QXB 的做法相反：presentation 只给内容宽，**view 层**用 `columnWidths(from:)` 按自身 `bounds` 折算。

我选 presentation 侧的理由是"snapshot 自洽、view 层只消费"，但副作用是 presentation 必须知道容器宽度，职责变重；而 wrap 模式下容器宽的真实来源其实是 view 的 bounds。两层都持有"宽度"概念，边界不干净。哪一种分层更好？有没有第三种（比如行视图自己按比例算宽，彻底不传绝对数）？

### 2. 扩列路径用"行数判等"检测视图与数据是否同步

`InkStreamTableView.appendRow` 在 `.fullRebuild` 分支里这样判断能否走增量：

```swift
guard rowViews.count == snapshot.renderedRows.count else {
  rebuildAllRows(from: snapshot); break
}
```

（`rowViews` 含表头，它占掉的那一个正好被"新行还没建"抵消，故对齐时两数相等。我第一版把这里写成差一位，review 时才抓到。）

这是**防御式**判断，不是结构性保证。更好的设计应该是让 presentation 明确告知"本次新增了哪些行 / 列宽是否变化"，而不是让 view 用计数去猜。`InkTableLayoutSnapshot.Update` 现在只有 `.none / .appendRow / .fullRebuild` 三态，是否该改成携带信息的枚举（如 `.appended(count:)` / `.widthsChanged`）？

### 3. 渲染 SSOT 里"先按左对齐量宽、再换显示对齐"

`renderCell` 里内容宽必须按左对齐测（`measureContentWidth` 用无限宽容器，居中/右对齐的行片段会把 used rect 推到容器中段，`usedRect` 偏大甚至发散），所以代码是：写入左对齐样式 → 测宽 → 若显示对齐非左则覆写段落样式。

能用，但"同一个值类型构造过程里两次写同一属性"读起来绕，且隐含一个不变量（测宽必须发生在覆写之前）没有类型层面的保护。有更干净的表达吗？

### 4. 行高缓存的失效口径

`InkTableRowView.cachedHeight` 只在 `updateColumnWidths` 里失效。推理：字体/行高变化来自 Dynamic Type，而那会导致 `InkConfiguration` 重建 → 整个表格视图重建 → 新行视图。**但我没有验证**"宿主只改 trait 而不重建配置"这条路径是否存在。若存在，缓存会过期。请帮我判断这个推理是否成立，以及是否该加 `traitCollectionDidChange` 失效。

### 5. 末列拉宽的口径在两处重复表达

手动 frame 下末列要吃掉"行宽 − 各列宽之和"的差额（scroll 模式窄表被拉宽时不补就露缝）。这个口径同时写在 `layoutSubviews`（摆 frame）和 `headerTapped`（点击命中反查列下标）两处：

```swift
let isLast = (index == columnWidths.count - 1)
let right = isLast ? max(left + width, bounds.maxX) : left + width
```

两处漂移就会出现"箭头点不到"。是否该把"第 i 列的 x 范围"提成单一方法，两处共用？（我倾向是，但没动手——想先听听是否有更结构化的做法。）

### 6. `isSelectable` 的取舍该不该做成配置

QXB 把单元格 `isSelectable` 设为 `false` 并自装链接点击手势，省掉 `UITextInteraction`（一整套选中/长按手势）的常驻开销——大表格上每格都装一套。我**没有迁**，理由是它让表格文字不可选中，属功能回退。

但"大表格性能"与"文字可选中"确实是真实对立。是否该做成 `InkAppearance.Table` 上的一个开关（如 `allowsCellTextSelection`），让宿主按场景选？还是标准库就该坚持可选中、把性能问题留给别的手段？

### 7. Mermaid 全屏控制器的模块归属

见 P2-15 的已知妥协。为了用内部的 `InkMermaidBridgeEncoding`，控制器放在了核心模块而非 addon，造成"html 在 addon、控制器在核心"的分裂。替代方案：把注入编码提升为 `@_spi` 对 addon 可见，控制器回归 addon。哪种分层更合理？

### 8. `measuringStorage` 共享与并发

`InkTableRenderHelper` 是 `@MainActor enum`，测高用一个共享的 `static let measuringStorage`（只换内容与容器宽，复用 layoutManager），理由是测高是热路径。但同文件里 `measureContentWidth` 每次新建三件套，其注释写的理由是"测量可能发生在后台解析队列上，共享 storage 要加锁"——**这条注释与 `@MainActor` 约束矛盾**（既然是 MainActor，就不会在后台队列调用）。是注释过时了，还是 MainActor 标注本身不该有？我按"注释过时"处理（共享 storage），但没有深究历史。

## 五、已判定不迁的项（请勿重复建议）

每项都有实质理由，若认为理由不成立请直接反驳：

- **基础机制**：解析/注册制/`BlockHandler` 多节点消费/语义复用判等、`InkIncrementalMarkdownRenderer` 增量解析 —— Ink 领先一代
- **Ink 块层**：`InkReusableBlock` / Dynamic Type / frame 测量 / a11y、完整图片子系统、行内删除线、链接 scheme 校验 —— Ink 更强
- **业务专属**：Thought 块、业务 directive、Mark 高亮、Mermaid 专用缓存（与 Ink 统一后端重复）
- **设计口径**：`blockInsets` / `paragraphSpacing` / CodeBlock `spacingToText`(4→8) / blockquote `spacingAfter`(12→16) 与 `leftPadding`(12→15)。Ink 的 blockquote `spacingAfter = 12` 已与自身 `paragraphSpacing = 12` 同口径，QXB 的 16 对应它自己的 16——两边各自自洽，单独搬一个数反而打破自洽
- **`streamingBufferProjector`**：Ink 的 `sourceFilter` 作用位置与它完全相同（解析前对整段 buffer 的纯函数变换）。再开一个扩展点只会语义重叠
- **`teardown()`**：QXB 需要它是因为 `CADisplayLink` 直接以 renderer 为 target、强持有形成引用环，丢引用不触发 `deinit`。Ink 用弱引用代理 `DisplayLinkTarget` 从根上避免了这个环，丢引用即 `deinit → invalidate`；显式提前释放已有 `unbindTextView()`
- **标题 `spacingBefore`**（总间距、渲染时扣掉前驱段后间距）：与 Ink 间距模型冲突，去重代价高

## 六、未验证事项

**所有改动都未经编译与运行**（第二节约束 5）。P2-16 改的是布局方式与刷新路径，静态检查覆盖不到视觉，以下几项尤其需要运行时确认：

1. 长表打开耗时（手动 frame 的预期收益是否真的兑现）
2. 流式扩列时表头与数据行是否仍严格对齐
3. scroll 模式窄表右侧是否露缝（末列补齐是否生效）
4. 表头排序箭头与文字墨迹的垂直对齐（`sortArrowTop` 按基线反推，未实测）
5. 底边线算进行高后整表多出的一条线厚度，视觉上是否真的与容器下边框重合
6. `InkTableRowView` 的 `intrinsicContentSize` 与 `UIStackView`（`alignment = .fill`）的配合——我把 hugging/compression 都提到了 `.required`，但没有实测行是否仍被拉高或压扁

测试侧：现有表格高度断言均为不等式，不受第 5 项的 1pt 影响；三处受 16a 签名变化影响的测试已同步改为"先 renderRow 再喂测宽与建行"，`sourceFilter` 计次断言不变。

## 七、评审入口

```
仓库      /Users/mancong/Desktop/Github/InkMarkdown   分支 优化
diff      git diff ba5f438..96fa130
计划文档   docs/references/qxbmarkdown-sync-plan.md
对照 fork  /Users/mancong/Desktop/QXBSpecs/QXBMarkdown
```

本轮核心文件：

```
Sources/InkMarkdown/Rendering/Components/InkTableRowView.swift          新增，手动 frame 行
Sources/InkMarkdown/Rendering/Components/InkRenderedCell.swift          新增，渲染 SSOT
Sources/InkMarkdown/Rendering/Components/InkTableRenderHelper.swift     渲染/测量/折算
Sources/InkMarkdown/Rendering/Components/InkTablePresentation.swift     接纳/测量/列宽失效
Sources/InkMarkdown/Rendering/Components/InkStreamTableView.swift       流式表格
Sources/InkMarkdown/Rendering/Components/InkTableBlockView.swift        静态表格
Sources/InkMarkdownMermaid/InkMermaidFullscreenController.swift             新增（评审后移入 addon）
```
