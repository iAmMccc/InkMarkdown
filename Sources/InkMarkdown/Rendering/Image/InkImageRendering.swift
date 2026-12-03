import UIKit

// 图片渲染的公开配置聚合：开关、后端、安全策略、尺寸、交互回调与地址解析规则，连同几个取值类型。
// 配置是值类型，闭包与后端以语义身份参与相等性比较（见底部 Equatable）。

/// 0.0.1 的图片回调没有 `@Sendable` / actor 约束；兼容存储不改变其调用线程契约。
private struct InkImageCallbackStorage: @unchecked Sendable {
  var imageTap: ((ImageSource, UIImage?) -> Void)?
  var failure: ((ImageSource, Error) -> Void)?
  var loadFinished: ((ImageSource, UIImage?) -> Void)?
  var destinationTransform: ((String) -> String)?
}

/// 图片地址改写规则。
///
/// ``InkImageRendering/baseURL`` 覆盖的是标准的 URL 相对解析，而宿主的拼法可能表达不了
/// ——比如把路径塞进 query 参数（`{域名}/f/{会话ID}?path=outputs%2F...`），
/// `URL(string:relativeTo:)` 做不到。
///
/// 所以另开一个纯函数口子：拼法是宿主的业务（会话 ID、域名、鉴权口径），本库不该知道。
/// 改写只决定"请求哪个地址"，产物仍要走完整的 scheme 分类、相对地址解析与安全策略，
/// 宿主改不出一条绕过检查的路径。
///
/// - Parameter destination: Markdown 里的原始地址（`Markdown.Image.source`）
/// - Returns: 改写后的地址。不需要改写时原样返回
public typealias InkImageDestinationTransform = (_ destination: String) -> String

// MARK: - ImageSizing

/// 块级与行内图片的尺寸约束。
public struct ImageSizing: Sendable {

  /// 块级图片最大宽度（pt）。`nil` 表示使用容器可用宽度。
  public var maxBlockImageWidth: CGFloat?

  /// 行内图片最大宽度（pt）。`nil` 表示使用行片段宽度。
  public var maxInlineImageWidth: CGFloat? = nil

  /// 原始宽度小于上限时是否放大至上限。
  public var upscalesSmallImages: Bool = false

  /// 可选的最大高度（pt），配合 ``HeightPolicy`` 使用。
  public var maxImageHeight: CGFloat? = 2000

  /// 超出 `maxImageHeight` 时的处理方式。
  public var heightPolicy: HeightPolicy = .scaleToFit

  /// 图片高度策略（v1.0 预留，当前未生效）
  public enum HeightPolicy: Sendable, Hashable {
    /// 等比缩放，高度随宽度同比变化。
    case scaleToFit
    /// 高度钳制在 `maxImageHeight`，超出部分由布局层裁剪。
    case clip
  }

  public init() {}
}

// MARK: - ImageTapAction

/// 图片点击行为。
///
/// 块级通道（``InkImageBlock``）在 `tapAction != .none` 时自动安装点击手势并分发。
/// 行内 ``InkImageAttachment`` 仍需宿主对 `UITextView` 做命中检测后自行调用回调或打开 URL。
public enum ImageTapAction: Sendable, Hashable {
  /// 不响应点击。
  case none
  /// 尝试用系统打开图片 URL（http / https / file）；若同时设置了 ``InkImageRendering/onImageTap`` 也会调用。
  case openURL
  /// 仅触发 ``InkImageRendering/onImageTap`` 回调。
  case callback
}

// MARK: - AnimatedImagePolicy

/// 动图策略（v1.0 预留，当前未生效）
public enum AnimatedImagePolicy: Sendable, Hashable {
  /// 仅显示第一帧，不播放动画。
  case staticFirstFrame
  /// 循环播放。
  case loop
  /// 播放一次后停止。
  case playOnce
}

// MARK: - InkImageFailureFallback

/// 块级图片加载失败时的可选备用展示（模块内 API）。
///
/// 采用值类型而非闭包，避免破坏 ``InkImageRendering`` 在配置层的值语义，
/// 也无需让公开配置承担 `@Sendable` 闭包约束；具体集成方（如 Mermaid handler）
/// 在创建 ``InkImageBlock`` 前注入即可。
enum InkImageFailureFallback: Hashable {
  /// 以围栏代码块样式展示原始源码，便于复制与审查。
  case sourceCode(String, language: String?)
}

// MARK: - InkImageRendering

/// 图片渲染的完整公开配置。
///
/// 聚合开关、后端、安全策略、尺寸与交互行为。
/// 后端按实例身份比较；生成器与闭包以语义身份补足值比较。
public struct InkImageRendering: Sendable {

  /// 是否启用图片渲染。默认 `false`，保持 v1 占位行为。
  public var isEnabled: Bool = false

  /// 完整图片管理后端。启用图片但为 nil 时报告 backendNotConfigured。
  public var backend: (any InkImageBackend)?
  var backendIdentity: InkSemanticIdentity? {
    backend.map { InkSemanticIdentity(String(describing: ObjectIdentifier($0))) }
  }

  /// 加载失败通知，在主 actor 调用；取消的过期请求不通知。
  public var onFailure: ((ImageSource, Error) -> Void)? {
    get { callbackStorage.failure }
    set {
      callbackStorage.failure = newValue
      failureIdentity = newValue == nil ? nil : .unique()
    }
  }
  private var failureIdentity: InkSemanticIdentity?

  private var storedGeneratedLoader: (any InkImageLoading)?
  private var generatedLoaderSemanticIdentity: InkSemanticIdentity?

  /// 本地生成型图片的 loader。仅当 ``ImageSource/generatedRequest`` 非空时使用。
  /// 生成结果交给 backend，核心不创建独立缓存。
  public var generatedLoader: (any InkImageLoading)? {
    get { storedGeneratedLoader }
    set {
      storedGeneratedLoader = newValue
      if let identity = newValue?.semanticIdentity {
        generatedLoaderSemanticIdentity = identity
      } else if newValue is (any InkConfigurationSemanticsProviding) {
        generatedLoaderSemanticIdentity = nil
      } else {
        generatedLoaderSemanticIdentity = newValue == nil ? nil : .unique()
      }
    }
  }

  /// Data URL 编码字节上限；缓存及并发预算由后端配置。
  public var maxDataURLBytes: Int = 2 * 1024 * 1024

  /// 加载安全策略（scheme / host 白名单、重定向限制等）。
  public var securityPolicy: ImageSecurityPolicy = .init()

  /// 独立成行的图片是否提升为块级视图（而非行内 attachment）。
  public var promotesToBlock: Bool = true

  /// 块级与行内图片的尺寸约束。
  public var sizing: ImageSizing = .init()

  /// 块级 ``InkImageBlock`` 处于 **加载中**（`.loading` / `.queued`）时的骨架高度（pt）。
  ///
  /// 不用于加载失败态（失败走紧凑 alt 标签或 ``failureFallback``），
  /// 也不用于行内 ``InkImageAttachment``（行内未就绪高度见 ``inlineUnresolvedAttachmentHeight()``）。
  public var placeholderHeight: CGFloat = 160

  /// 点击图片时的默认行为。块级 ``InkImageBlock`` 会自动分发；默认 `.none`。
  public var tapAction: ImageTapAction = .none

  private var callbackStorage = InkImageCallbackStorage()
  private var imageTapSemanticIdentity: InkSemanticIdentity?

  /// 图片点击回调（仅在 ``tapAction`` 为 `.callback` 或 `.openURL` 时触发）。
  public var onImageTap: ((ImageSource, UIImage?) -> Void)? {
    get { callbackStorage.imageTap }
    set {
      callbackStorage.imageTap = newValue
      imageTapSemanticIdentity = newValue == nil ? nil : .unique()
    }
  }

  private var loadFinishedSemanticIdentity: InkSemanticIdentity?

  /// 加载完成回调（成功返回图片，失败返回 nil）。
  /// 在块级图片等展示层收到 Store 结果并应用后触发。
  public var onLoadFinished: ((ImageSource, UIImage?) -> Void)? {
    get { callbackStorage.loadFinished }
    set {
      callbackStorage.loadFinished = newValue
      loadFinishedSemanticIdentity = newValue == nil ? nil : .unique()
    }
  }

  /// 动图播放策略。
  public var animatedImagePolicy: AnimatedImagePolicy = .staticFirstFrame

  /// 相对图片地址的解析基准（ADR-006 相对 URL 契约）。
  ///
  /// - 提供 `baseURL`：相对 source（无 scheme，如 `docs/img.png`）解析为**确定**的
  ///   绝对请求 URL，参与加载与缓存身份规范化。
  /// - 未提供（默认）：相对 source 返回明确的 unsupported/no-base-URL 结果
  ///   （行内/块级通道按既有占位契约呈现），库不猜测来源。
  /// - 带 scheme 的绝对地址不受本字段影响。
  public var baseURL: URL? = nil

  private var destinationTransformSemanticIdentity: InkSemanticIdentity?

  /// 图片地址改写规则，作 ``baseURL`` 的补充。见 ``InkImageDestinationTransform``。
  ///
  /// 直接赋值会保守地生成新语义身份。若 SwiftUI `body` 每次都重建行为等价的闭包，
  /// 请使用 ``setDestinationTransform(_:semanticIdentity:)`` 声明稳定身份。
  public var destinationTransform: InkImageDestinationTransform? {
    get { callbackStorage.destinationTransform }
    set {
      callbackStorage.destinationTransform = newValue
      destinationTransformSemanticIdentity = newValue == nil ? nil : .unique()
    }
  }

  /// 块级通道加载失败（含 Store rejected）时的备用展示；`nil` 时显示紧凑 alt 标签（约一行）。
  var failureFallback: InkImageFailureFallback?

  /// ``failureFallback`` 为源码代码块时使用的外观；Mermaid 等 handler 注入前应显式赋值。
  var failureCodeBlockStyle: InkAppearance.CodeBlock = .init()

  public init() {}

  /// 设置生成图 loader，并显式声明其加载语义身份。
  public mutating func setGeneratedLoader(
    _ loader: (any InkImageLoading)?,
    semanticIdentity: InkSemanticIdentity
  ) {
    storedGeneratedLoader = loader
    generatedLoaderSemanticIdentity = loader == nil ? nil : semanticIdentity
  }

  /// 设置地址改写规则，并显式声明其语义身份。
  ///
  /// 只有改写逻辑与所有捕获状态均等价时，才能复用同一 `semanticIdentity`——
  /// 改写结果参与加载与缓存身份，身份说等价而实际不等价会让图片停在旧地址上。
  public mutating func setDestinationTransform(
    _ transform: InkImageDestinationTransform?,
    semanticIdentity: InkSemanticIdentity
  ) {
    callbackStorage.destinationTransform = transform
    destinationTransformSemanticIdentity = transform == nil ? nil : semanticIdentity
  }

  /// 设置图片点击回调，并显式声明其交互语义身份。
  public mutating func setImageTapHandler(
    _ handler: ((ImageSource, UIImage?) -> Void)?,
    semanticIdentity: InkSemanticIdentity
  ) {
    callbackStorage.imageTap = handler
    imageTapSemanticIdentity = handler == nil ? nil : semanticIdentity
  }

  /// 设置加载完成回调，并显式声明其交互语义身份。
  public mutating func setLoadFinishedHandler(
    _ handler: ((ImageSource, UIImage?) -> Void)?,
    semanticIdentity: InkSemanticIdentity
  ) {
    callbackStorage.loadFinished = handler
    loadFinishedSemanticIdentity = handler == nil ? nil : semanticIdentity
  }

  /// 把配置层的 fallback identity 解析为 Store 实际使用的 loader identity。
  /// loader 自身声明的 identity 优先；否则使用直接赋值生成或 setter 显式提供的身份。
  func resolvedLoaderSemanticIdentity(
    for loader: any InkImageLoading,
    source: ImageSource?
  ) -> InkSemanticIdentity? {
    if let identity = loader.semanticIdentity {
      return identity
    }
    if source?.generatedRequest != nil {
      return generatedLoaderSemanticIdentity
    }
    return nil
  }
}

// MARK: - Equatable

extension ImageSizing: Equatable {}

extension InkImageRendering: Equatable {
  public static func == (lhs: InkImageRendering, rhs: InkImageRendering) -> Bool {
    lhs.isEnabled == rhs.isEnabled &&
    lhs.backendIdentity == rhs.backendIdentity &&
    lhs.failureIdentity == rhs.failureIdentity &&
    InkSemanticComparator.imageLoadersAreEquivalent(
      lhs.storedGeneratedLoader,
      rhs.storedGeneratedLoader,
      lhsFallbackIdentity: lhs.generatedLoaderSemanticIdentity,
      rhsFallbackIdentity: rhs.generatedLoaderSemanticIdentity
    ) &&
    lhs.maxDataURLBytes == rhs.maxDataURLBytes &&
    lhs.securityPolicy == rhs.securityPolicy &&
    lhs.promotesToBlock == rhs.promotesToBlock &&
    lhs.placeholderHeight == rhs.placeholderHeight &&
    lhs.tapAction == rhs.tapAction &&
    InkSemanticComparator.opaqueValuesAreEquivalent(
      lhsIsPresent: lhs.onImageTap != nil,
      rhsIsPresent: rhs.onImageTap != nil,
      lhsIdentity: lhs.imageTapSemanticIdentity,
      rhsIdentity: rhs.imageTapSemanticIdentity
    ) &&
    InkSemanticComparator.opaqueValuesAreEquivalent(
      lhsIsPresent: lhs.onLoadFinished != nil,
      rhsIsPresent: rhs.onLoadFinished != nil,
      lhsIdentity: lhs.loadFinishedSemanticIdentity,
      rhsIdentity: rhs.loadFinishedSemanticIdentity
    ) &&
    InkSemanticComparator.opaqueValuesAreEquivalent(
      lhsIsPresent: lhs.destinationTransform != nil,
      rhsIsPresent: rhs.destinationTransform != nil,
      lhsIdentity: lhs.destinationTransformSemanticIdentity,
      rhsIdentity: rhs.destinationTransformSemanticIdentity
    ) &&
    lhs.sizing == rhs.sizing &&
    lhs.animatedImagePolicy == rhs.animatedImagePolicy &&
    lhs.baseURL == rhs.baseURL &&
    lhs.failureFallback == rhs.failureFallback &&
    lhs.failureCodeBlockStyle == rhs.failureCodeBlockStyle
  }

}
