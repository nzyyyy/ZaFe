# ZaFe HTML 逐像素复刻 · Swift + WKWebView 实施交接

## 给下一会话的任务

在当前 ZaFe 项目中实施用户已选定的 **Swift + WKWebView** 方案。第一阶段先完成 HTML 原型的逐像素复刻基线和真实产品中的网页承载方式。后续用同一套页面接入现有业务功能，然后扩展到原型涵盖的其他自有界面。用户批准的是在下一会话实施，本会话只交付这份文档。

上一版使用 SwiftUI/AppKit 原生控件套主题，已经加入主题、布局、持久化和部分自有绘制，但用户实机反馈与 HTML 差别很大。通过的 128 项测试证明了当时的功能回归，不能算视觉验收。此轮的技术方向是复用原型的 DOM、CSS 和素材，实际截图和参考截图做严格像素比对。Rust + Tauri 已讨论，其 macOS 渲染器同样是系统 WKWebView。当前确认采用 Swift，保留原有 macOS 能力。

## 起点与交接状态

| 项目 | 当前状态 |
| --- | --- |
| 工作目录 | `~/CodeProject/my-project/ZaFe`。在新会话首先确认实际 checkout 及该仓库的 `AGENTS.md`。 |
| 设计源 | 仓库根目录 `ZaFe-交互设计稿.html`。这是唯一视觉参考，单文件、可离线打开。 |
| 设计稿校验 | SHA-256 `d86fed1a50ddb13625c60789888ba41be8e272aedb91b175d5d15387b439322a`。如果实际值不同，先确认差异来自哪一次更新，再固定下一轮的基准。 |
| 导航和主题清单 | 以 HTML 中的 `groups`、`pages`、`views`、`layouts`、`themes` 为准。其中有 15 个页面、浮层或交互入口，3 种内容库布局、9 套主题。 |
| 现有代码 | 交接时 `main` 在 `6060e7a`，比远端领先 1 个提交。上一版原生主题实现及测试在当前工作区，涉及 `WorkspaceAppearance.swift`、`Views.swift`、多个 AppKit 窗口以及 `LibraryTests.swift`。未跟踪文件包含 `WorkspaceAppearance.swift` 和 HTML 设计稿。 |
| 已验证及未验证 | 上一轮 128 项测试通过，`dist/ZaFe.app` 完成 arm64 打包和严格签名验证。用户已指出该原生版本的视觉差距。当前没有 WKWebView 产品实现、对比基准图或零差异测试结果。 |
| 当前环境 | 仓库最低 macOS 26，Swift 6、SwiftPM、AppKit、SwiftUI 和 SwiftData。交接机器读取到 macOS 27.2.1（26B131），以接手时的实际环境为准。 |

先执行 `git status --short --branch`、`git diff --stat`、`git diff --check`、`shasum -a 256 'ZaFe-交互设计稿.html'`。同一个用户 checkout 才能看见上面的未提交实现。如果新会话开在空 checkout 或其他工作树，先定位这些文件。不要覆盖、回退或丢弃现有改动。按仓库规定在当前分支工作。交付 `.app`，打包沿用 `scripts/build.sh`。

## 需求与范围

1. **可量化的视觉要求。** 对 ZaFe 自己拥有的界面，以上述 HTML 的应用内容区域为准。在固定的 WebKit 环境和相同输入状态下，实际产品渲染的像素对照应为 0 差异。复用原型组件的结构、尺寸、排版、形状、颜色、纹理和状态样式。窗口边框、按钮、选择状态和作者绘制的阴影属于对照的一部分，只要它们落在划定的应用内容区域内。
2. **设计稿与产品的界线。** HTML 外层的设计稿导航、测试提示、模拟桌面与模拟菜单栏属于预览工具。产品复用对应窗口或浮层的内容和样式。系统授权提示、打开和保存面板、系统 Quick Look 及真实桌面属于 macOS 层。系统界面按真实行为验收。原型的应用内图片、文字预览如果迁入自有界面，则应按对应 HTML 内容比对。
3. **切换行为。** 九套主题和三种布局两个独立选项，主题影响自有页面，布局用于内容库。沿用现有 `AppSettings` 的持久化入口。切换后保留记录 ID、筛选、搜索词、选区和已有编辑，避免重载 WebView。暖纸横格随实际正文滚动，所有主题的便签可随正文增高，滑轨透明，滑块随主题变化。具体视觉见原型的 `.note-sheet` 和滚动条规则。
4. **保留现有功能与资料。** 资料库、剪贴板、便签格式、文件引用、截图/标注、贴图、OCR、录屏及翻译沿用现有原生服务。保留真实系统快捷键、拖入拖出、原生对话框、权限流程和出错反馈。实现时区分原型的样例按钮与实际产品行为。
5. **动态内容的验收。** 录屏、截图、壁纸、翻译返回和实时计时用可重复的同一份测试输入比较。正常运行时显示真实数据。透明浮窗分别验收可控背景下的像素结果和真实桌面上清晰可读、焦点正确的行为。

## 实施结构与依赖

| 层 | 需要增加或接入的内容 | 直接依赖 |
| --- | --- | --- |
| Web UI 资源 | 从仓库根目录原型提取应用内容，保留原有 CSS、图标、结构和事件语义。产品使用本地网页资源，原稿作为参考。优先复用原型已有的 CSS 规则和绘制函数，减少两处维护。 | 自包含 HTML/CSS/JS。当前设计稿没有外部运行资源，使用系统字体。 |
| Swift 宿主 | 由 `AppController` 在现有 NSWindow/NSPanel 中创建 WKWebView，管理实例、生命周期、尺寸、焦点和窗口级拖放。可以直接用 AppKit 承载，也可复用 SwiftUI 外层。 | macOS 系统 `WebKit` 和已有 AppKit/SwiftUI。 |
| 消息接口 | 本地网页发出固定格式的动作和参数，由 Swift 校验并转发给现有服务。Swift 向页面返回状态及错误，并推送资料库、主题、翻译等变化。 | `WKScriptMessageHandlerWithReply` 或等效的明确请求/响应接口，Swift 现有模型和服务。 |
| 附件、截图和预览资源 | Swift 按既有记录 ID 和权限读取内容。网页用资源标识符或受控的本地资源入口取图。 | 已有图片缓存、附件和安全书签实现。大文件需要时再接 `WKURLSchemeHandler` 或等效的有限资源入口。 |
| 打包 | 在 `scripts/build.sh` 签名前，把产品网页资源复制到 `ZaFe.app/Contents/Resources` 的专用目录。启动时从 app bundle 解析文件 URL。若采用 SwiftPM resource bundle，也要把该 bundle 复制到最终应用并检查生产路径。 | 现有 SwiftPM 与 `scripts/build.sh`。第三方运行依赖为 0，前端构建工具保持可选。 |
| 像素回归 | 小型 Swift/Swift Testing 快照测试。用同一种 WebKit 捕获方式生成参考与候选图，做精确像素比对。 | `WKWebView.takeSnapshot`、`WKSnapshotConfiguration`、CoreGraphics 和现有测试工具。 |

建议先以 `loadFileURL(_:allowingReadAccessTo:)` 加载打包资源，把读取范围限制在专用资源目录。Swift ↔ JS 通过结构化参数通信，例如网页发送 `copyRecord` 与记录 UUID，Swift 调用现有复制逻辑并返回成功或错误。记录数据和文件内容按既有权限边界处理，网页只拿界面所需的数据。生产方案无需引入 Rust、Tauri、Electron 或额外 Chromium 运行时。Chrome 的截图可以作人工观感参考，严格基准使用与产品相同的 macOS WebKit。

### 宿主与桥接约束

- 以 `LibraryStore` 和 `AppSettings` 为真实数据来源，避免继续用原型的本地模拟 `state`、`localStorage` 当持久层。网页可保留本次会话的滚动和焦点等界面状态。由 Swift 维护共享业务状态和操作来源 `OperationOrigin`。
- 消息最小字段可以是 `requestId`、`action`、`payload`。按路由/窗口校验来源、主框架、动作白名单、字段类型、长度、记录 ID 和操作状态。只允许受控的打包页面执行原生动作。外部参考链接由系统浏览器打开，外部网页不继承应用消息接口。释放窗口时清理消息处理器，防止宿主与 WebKit 相互持有。
- Swift 下发结构化数据，网页用文本节点或明确编码处理记录、标题和译文，保留剪贴板与 OCR 结果作为纯文本。界面显示的文件路径与文件访问能力分开，实际打开、拖出、预览继续由 Swift 解析既有安全书签。不要把 API Key 或其他敏感配置注入展示页、快照、日志或 URL。
- 切换主题布局时更新 class 或数据属性，保留 DOM 编辑节点和主选中项。便签保存继续走现有 `NoteDocument` 与附件模型。处理中文输入法的组合态、附件尺寸编辑和结束编辑时的 flush。异步刷新要识别过期的查询、OCR、翻译与记录状态，避免覆盖正在输入的内容。
- 截图画布与 Web 控件分离时，网页只发送标注命令。AppKit 仍负责真实截图坐标、像素密度、命中、撤销与录制。窗口上的鼠标拖动区、非激活面板与系统级拖放由宿主管理。

## 页面与原生入口对应关系

原型的布局及每个控件外观留在 HTML。下表给接手者的是真实业务接线入口。

| 原型入口 | 优先查看的源码 | 接入与验收重点 |
| --- | --- | --- |
| `library`、`quick` | `Views.swift` 的 `ManagerView`、`QuickPanelView`、`RecordDetailView`、`RichNoteEditor`。`AppController.swift` 的 `showManager`、`showQuickPanel`、复制和键盘处理。`LibraryStore.swift`。 | 同一份资料库、不同窗口自己的筛选和搜索。保留多选、最近删除、收藏、便签附件、原生拖放与框架恢复。快捷面板不抢焦点、固定和 Escape 行为需要独立核对。 |
| `preview`、`menu`、`drop` | `AppController.swift` 的预览、状态菜单、`showStatusDropPanel`、`draggingWriters`。`MediaViews.swift`、`StatusDropPanel.swift`。 | 应用自有预览内容与系统 Quick Look 的路由分开。Finder 拖入接收反馈，拖出由原生 pasteboard writers 交付。右键菜单若沿用 NSMenu，按系统行为验收；若要求应用自绘区域外观一致，则迁移相应弹出内容并验证鼠标、键盘及关闭语义。 |
| `capture`、`annotation` | `CaptureTools.swift`、`CaptureSelection.swift`、`CaptureToolbar.swift`、`CaptureOptions.swift`、`CaptureMarkup.swift`。 | 工具条和样式面板用原型状态，实际选区、坐标转换、像素信息、二次编辑与撤销由现有实现驱动。统一所有图标点击区域。 |
| `ball`、`pins` | `DesktopFloatingBall.swift`、`CapturePins.swift`。 | 悬浮球的折叠、倒计时、跨屏、贴边。贴图的图片/文字/文件、缩放、透明度、鼠标穿透、恢复上次及标注。交互级别和鼠标穿透由原生窗口掌握。 |
| `ocr` | `CaptureOCR.swift`、`CaptureOCRWindow.swift`。 | 识别结果和选择区对应，复制所选、复制全文、收藏及失败重试。快照用固定 OCR 结果，实际 OCR 仍走 Vision。 |
| `record`、`replay` | `CaptureRecording.swift`、`CapturePlayback.swift`。 | 实际权限、录音选项、暂停和恢复。裁剪、MP4/GIF/WebP 导出、收藏及关闭确认沿用现有状态。回放像素用固定帧做基准，真实视频按原数据展示。 |
| `translate`、`engines` | `TranslationPanel.swift`、`TranslationModel.swift`、`TranslationSettings.swift`。 | 所有实际引擎、翻译入口和排序保留，支持加载、成功、失败状态、复制和权限提示。失焦、置顶和已有附加对话框保持正确行为。 |
| `settings` | `Views.swift` 的 `SettingsView`、`Models.swift` 的 `AppSettings`、`SystemServices.swift`。 | 真实偏好、保留策略、全局快捷键、登录启动、截图与翻译设置。延用原数据格式和系统权限边界。 |

## 逐像素验收规程

1. **固定参考。** 记录 HTML 哈希、macOS/WebKit 构建、窗口内容区矩形（CSS 像素）、`devicePixelRatio`、页面缩放、字体环境、系统外观与减少透明度状态。用同一台机器或同一固定测试环境对照。原型参考从根目录原稿通过 WebKit 截得，候选图从实际产品所用的页面和宿主截得。
2. **固定输入。** 使用临时资料库和假数据，提供相同记录、排序、时间、正文、附件、预览图、翻译/OCR 结果和截图背景。固定滚动位置、焦点、悬停、选中和多选。PNG 比对选宽度与缩放一致，不对结果图做事后拉伸。对玻璃浮层用明确记录的背景样例。冻结动画、时钟和光标闪动对两边使用同一策略。
3. **等到内容稳定再捕获。** 加载完成后等待实际页面报告数据已渲染，等待字体与图片准备好。对同一基准连拍两张确认稳定。使用 `WKSnapshotConfiguration.rect` 和 `snapshotWidth` 设置一致的目标范围与尺寸，并让两边都等待屏幕更新。系统装饰排除要通过同一裁剪规则完成，不能遮盖产品控件的差异。
4. **逐像素比较。** 确认两张位图宽高相同，转成同一 sRGB 8-bit RGBA 表示，统一 alpha 表示方式，然后比较每个像素的颜色通道。默认通过条件是差异像素 **0**。失败输出参考、实际、差异图和差异边界。做一个负对照，把候选边框移动 1 个像素并确认测试失败，确保比对能检测回归。
5. **覆盖矩阵。** 第一批跑内容库的 9×3 个主题/布局组合。代表性状态至少覆盖空、搜索、多选、最近删除、长便签和附件。随后加快捷面板列表/详情、翻译单卡与多卡、截图标注、OCR、录屏控制和回放等页面。布局在其他页面意义不变时，按实际状态覆盖，避免只增加重复快照。
6. **报告实际结果。** 在交付记录写清通过的组合、未覆盖的真实状态及原生手验结果。零差异证明的是同一测试环境的受测应用区域。另行验收输入法、拖放、原生快捷键、失焦和不同显示缩放。功能测试、编译和源码对照各有价值，视觉验收以实际截图结果为准。

## 实施顺序与阶段产物

1. **建立 WebKit 基准。** 在仓库原稿外建立生产资源位置与最小 WKWebView 宿主。先让内容库用同一份确定性数据通过一个主题/布局，证明参考图、产品图和差异检测有效。再完成内容库 27 个基础组合。交付独立可重复的快照检查及结果。避免先在 SwiftUI 中重画一轮再调色。
2. **把内容库接到真实数据。** 保持用于快照的生产 DOM/CSS 入口，给它接真实查询、选择、复制、便签、收藏、最近删除和拖放。固定数据模式走同一生产界面，只有数据来源可替换。完成后确认已有资料文件能正常打开，未保存便签和已有附件保留。
3. **依赖同一宿主和接口向其他窗口推进。** 先快捷面板和设置，再预览、翻译及其引擎管理，再截图、OCR、录屏、悬浮球、贴图和拖放浮层。每个入口都要接回实际调用方，记录它使用的测试状态和系统绘制边界。生产切换落在本次真正覆盖的窗口，旧视图和回退入口在替代能力验证后再处理。
4. **整体验收与应用交付。** 跑现有 `swift test`、新增视觉和桥接回归，以及 `scripts/build.sh` 和严格签名验证。仓库具体命令见 `AGENTS.md`。按当前会话的 UI 验证限制操作，未获明确授权时使用代码内快照测试，避免主动用 Browser Use 或 Computer Use 控制应用。真实桌面授权和焦点体验须单独核对。打包只交付 `.app`，把视觉通过项和仍待验证项准确写在交付说明里。

## 建议调用的技能 · Suggested skills

- `karpathy-guidelines` 和 `ponytail`。按项目说明一起用于编码和回归，优先复用现有原生服务。
- `frontend-design` 或 `ui-ux-pro-max`。用于保留原型组件状态、辅助功能和视觉验收口径。以现有 HTML 为准。
- `codebase-design`。在需要明确 Web 宿主、消息接口和原生协调层之间的边界时使用。
- 仓库根目录已有 `.codegraph/`。追踪调用路径时按 `AGENTS.md` 先调用 `codegraph_explore`，再补充读取未覆盖的源码。

## 官方参考

- [Apple · WebKit for AppKit](https://developer.apple.com/documentation/webkit/webkit-for-appkit-and-uikit)
- [Apple · WKWebView 加载本地文件](https://developer.apple.com/documentation/webkit/wkwebview/loadfileurl(_:allowingreadaccessto:))
- [Apple · WKScriptMessageHandler 和有回复的消息接口](https://developer.apple.com/documentation/webkit/wkscriptmessagehandler?preferredLanguage=occ)
- [Apple · WKNavigationDelegate](https://developer.apple.com/documentation/webkit/wknavigationdelegate)
- [Apple · WKSnapshotConfiguration](https://developer.apple.com/documentation/webkit/wksnapshotconfiguration)
- [Apple · 系统文件选择窗口](https://developer.apple.com/documentation/AppKit/NSOpenPanel) · [Quick Look](https://developer.apple.com/documentation/QuickLookUI/QLPreviewPanel)

