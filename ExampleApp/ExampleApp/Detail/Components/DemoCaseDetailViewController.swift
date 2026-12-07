import UIKit
import InkMarkdown

// 组件用例详情页：分段置顶切换「效果 / 源码」两个子页。
// 效果页按该 case 配置用 InkBlockRenderer 渲染真实 block；源码页展示最小 Markdown 输入。
//
// 关于高度：文本块 InkAttributedBlockTextView 的 intrinsicContentSize 依赖 bounds.width，
// 首次布局时宽度为 0、算出 0 高，且其后宽度就位时库不会自动重算。宿主须在宽度确定后
// 触发一次 invalidateIntrinsicContentSize，块才会按真实宽度自撑高（异步块后续靠自身回调）。

/// 渲染单条 `DemoCase`：效果 / 源码 双子页。
final class DemoCaseDetailViewController: UIViewController {

  private let demoCase: DemoCase

  private let segmentedControl = UISegmentedControl(items: ["效果", "源码"])

  private let effectScrollView = UIScrollView()
  private let effectContentView = UIView()
  private var blockViews: [UIView] = []
  private var lastEffectWidth: CGFloat = 0

  private let sourceTextView = UITextView()

  init(demoCase: DemoCase) {
    self.demoCase = demoCase
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    title = demoCase.title
    view.backgroundColor = .systemBackground
    setupLayout()
    renderEffect()
    sourceTextView.text = demoCase.markdown
    segmentedControl.selectedSegmentIndex = 0
    updateVisiblePage()
  }

  /// 宽度确定后，对各 block 触发一次 intrinsic 重算（解决首布局 0 高）。
  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    let width = effectContentView.bounds.width
    guard width > 0, abs(width - lastEffectWidth) > 0.5 else { return }
    lastEffectWidth = width
    for blockView in blockViews { blockView.invalidateIntrinsicContentSize() }
  }

  private func setupLayout() {
    segmentedControl.addTarget(self, action: #selector(segmentChanged), for: .valueChanged)
    segmentedControl.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(segmentedControl)

    effectScrollView.alwaysBounceVertical = true
    effectScrollView.translatesAutoresizingMaskIntoConstraints = false
    effectContentView.translatesAutoresizingMaskIntoConstraints = false
    effectScrollView.addSubview(effectContentView)
    view.addSubview(effectScrollView)

    sourceTextView.isEditable = false
    sourceTextView.isSelectable = true
    sourceTextView.font = .monospacedSystemFont(ofSize: 14, weight: .regular)
    sourceTextView.backgroundColor = .secondarySystemBackground
    sourceTextView.textContainerInset = UIEdgeInsets(top: 16, left: 14, bottom: 16, right: 14)
    sourceTextView.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(sourceTextView)

    let guide = view.safeAreaLayoutGuide
    NSLayoutConstraint.activate([
      segmentedControl.topAnchor.constraint(equalTo: guide.topAnchor, constant: 12),
      segmentedControl.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
      segmentedControl.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),

      effectScrollView.topAnchor.constraint(equalTo: segmentedControl.bottomAnchor, constant: 12),
      effectScrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      effectScrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      effectScrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

      effectContentView.topAnchor.constraint(equalTo: effectScrollView.topAnchor),
      effectContentView.leadingAnchor.constraint(equalTo: effectScrollView.leadingAnchor),
      effectContentView.trailingAnchor.constraint(equalTo: effectScrollView.trailingAnchor),
      effectContentView.bottomAnchor.constraint(equalTo: effectScrollView.bottomAnchor),
      effectContentView.widthAnchor.constraint(equalTo: effectScrollView.widthAnchor),

      sourceTextView.topAnchor.constraint(equalTo: segmentedControl.bottomAnchor, constant: 12),
      sourceTextView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      sourceTextView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      sourceTextView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
    ])
  }

  @objc private func segmentChanged() { updateVisiblePage() }

  private func updateVisiblePage() {
    let showEffect = segmentedControl.selectedSegmentIndex == 0
    effectScrollView.isHidden = !showEffect
    sourceTextView.isHidden = showEffect
  }

  private func renderEffect() {
    for v in blockViews { v.removeFromSuperview() }
    blockViews.removeAll()

    var config = DemoComponentConfig.make(
      for: demoCase.configKind,
      userInterfaceStyle: traitCollection.userInterfaceStyle
    )
    if demoCase.configKind == .richMedia {
      config.appearance.enableDemoBlockImageTap { [weak self] in self }
    }

    let blocks = InkBlockRenderer.render(demoCase.markdown, configuration: config)
    var previous: UIView?
    for block in blocks {
      let blockView = block.makeView()
      blockView.translatesAutoresizingMaskIntoConstraints = false
      effectContentView.addSubview(blockView)
      blockViews.append(blockView)
      NSLayoutConstraint.activate([
        blockView.leadingAnchor.constraint(equalTo: effectContentView.leadingAnchor, constant: 16),
        blockView.trailingAnchor.constraint(equalTo: effectContentView.trailingAnchor, constant: -16),
      ])
      if let previous {
        blockView.topAnchor.constraint(equalTo: previous.bottomAnchor, constant: 12).isActive = true
      } else {
        blockView.topAnchor.constraint(equalTo: effectContentView.topAnchor, constant: 16).isActive = true
      }
      previous = blockView
    }
    previous?.bottomAnchor.constraint(equalTo: effectContentView.bottomAnchor, constant: -24).isActive = true
  }
}
