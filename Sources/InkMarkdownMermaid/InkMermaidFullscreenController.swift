import InkMarkdown
import UIKit
import WebKit

// Mermaid 全屏查看器控制器：用活的 WKWebView 显示矢量 SVG（可缩放），复用离屏渲染那套 bridge 资源。
// 本会话从核心移入本 addon，依赖 package 级的 InkMermaidBridgeEncoding 转义注入脚本。

/// Mermaid 全屏查看器：活 `WKWebView` 矢量渲染，支持双指缩放。
///
/// 与 ``InkMermaidImageRenderer`` 的离屏截图不同，这里显示的是活的 SVG——清晰、可无限
/// 缩放。聊天流里展示的是栅格截图，放大就糊；要看细节走这个全屏页。
///
/// ## 不内置触发
///
/// 库不替宿主决定"点一下图表要发生什么"。宿主在
/// ``InkImageRendering/onImageTap`` 里拿到被点图片的来源后，自行决定是否
/// `present` 本控制器——它要的 `source` 就是图表源码，宿主侧一直持有。
///
/// ## 资源
///
/// 加载 addon bundle 里的 `InkMermaidViewer.html`，复用与离屏渲染同一份
/// `InkMermaidBridge.js` 与 `mermaid.min.js`，只换样式与 viewport（允许缩放、内容居中）。
/// 宿主须先调用 `InkMarkdownMermaid.register()`，否则拿不到 bundle、页面不加载。
@MainActor
public final class InkMermaidFullscreenController: UIViewController {

  private static let navBarHeight: CGFloat = 44

  private let source: String
  private let theme: InkMermaidTheme
  private let viewerURL: URL?

  private lazy var webView: WKWebView = {
    let view = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
    view.navigationDelegate = self
    view.backgroundColor = .clear
    view.isOpaque = false
    return view
  }()

  /// 系统导航栏：半透明材质随系统走，关闭按钮用 SF Symbol `xmark` 作右侧栏项。
  private lazy var navBar: UINavigationBar = {
    let bar = UINavigationBar()
    let item = UINavigationItem()
    item.rightBarButtonItem = UIBarButtonItem(
      image: UIImage(systemName: "xmark"),
      style: .plain,
      target: self,
      action: #selector(dismissSelf)
    )
    bar.items = [item]
    return bar
  }()

  /// - Parameters:
  ///   - source: 图表源码（与渲染截图时用的是同一份）
  ///   - theme: 配色主题，与聊天流里那张图保持一致才不会看起来换了张图
  public init(source: String, theme: InkMermaidTheme) {
    self.source = source
    self.theme = theme
    self.viewerURL = InkGeneratedAddonRuntime
      .resourceBundle(owner: "mermaid")?
      .url(forResource: "InkMermaidViewer", withExtension: "html")
    super.init(nibName: nil, bundle: nil)
    modalPresentationStyle = .fullScreen
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  public override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .systemBackground
    view.addSubview(webView)
    view.addSubview(navBar)
    loadViewer()
  }

  public override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    navBar.frame = CGRect(x: 0, y: view.safeAreaInsets.top, width: view.bounds.width, height: Self.navBarHeight)
    // webView 让开导航栏，不叠在它下面：html 里的图是按视口垂直居中的，
    // webView 占满整屏会让高图的顶部被导航栏盖住。网页背景透明，
    // 让开的那块由 view 自身底色补上，看不出分界
    webView.frame = CGRect(
      x: 0,
      y: navBar.frame.maxY,
      width: view.bounds.width,
      height: max(0, view.bounds.height - navBar.frame.maxY)
    )
  }

}

// MARK: - 关闭与页面加载

extension InkMermaidFullscreenController {

  @objc private func dismissSelf() {
    dismiss(animated: true)
  }

  private func loadViewer() {
    guard let viewerURL else { return }
    webView.loadFileURL(viewerURL, allowingReadAccessTo: viewerURL.deletingLastPathComponent())
  }
}

// MARK: - WKNavigationDelegate

extension InkMermaidFullscreenController: WKNavigationDelegate {

  public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    // 页面（含 mermaid.min.js + InkMermaidBridge.js）就绪，复用 bridge 的 render 注入源码：
    // 把 {id, source, theme} JSON 作为 JS 字符串字面量传入，杜绝源码直接拼接进脚本
    let payload: [String: String] = [
      "id": "viewer",
      "source": source,
      "theme": theme.bridgeThemeName,
    ]
    guard let data = try? JSONSerialization.data(withJSONObject: payload),
          let json = String(data: data, encoding: .utf8),
          let escaped = try? InkMermaidBridgeEncoding.javaScriptStringLiteral(json) else {
      return
    }
    // `render` 返回 Promise：catch 掉避免 unhandled rejection，收尾 `null` 让
    // evaluateJavaScript 拿到可序列化的返回值。这里不做失败兜底——能走到全屏，
    // 说明同一份源码在聊天流里已经成功渲染过一次
    webView.evaluateJavaScript("window.inkMermaid.render(\(escaped)).catch(function(){}); null;")
  }

  public func webView(
    _ webView: WKWebView,
    decidePolicyFor navigationAction: WKNavigationAction,
    decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
  ) {
    // 只放行本地 bridge 的加载，拦截图内 click 指令等其它一切导航（与离屏渲染器一致）
    if navigationAction.navigationType == .other,
       navigationAction.request.url?.isFileURL == true {
      decisionHandler(.allow)
    } else {
      decisionHandler(.cancel)
    }
  }
}
