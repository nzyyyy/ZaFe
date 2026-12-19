# M5 六处混合控件交付记录

> 历史记录。以下开关和命令适用于本阶段提交。当前版本仅支持原生构建，重放方法见 [M6 交付记录](../ZaFe-M6-交付记录.md)。

2026-12-19 · 基于 `codex/native-quick-panel-spike` 的 `0edf2d7`（M4 验收提交）。对应[全原生迁移方案](../ZaFe-全原生迁移方案.md)和[M0 行为清单](../ZaFe-M0-行为基线.md)。**原生混合控件已完成审查整改、自动化回归和代表状态对照，用户已确认八组手工验收全部通过。**

[运行与回退](#运行与回退) · [实现范围](#实现范围) · [自动化验证](#自动化验证) · [离屏对照](#审查整改与离屏对照) · [性能采样](#release-性能采样) · [打包与签名](#打包与签名) · [复测方法](#复测方法) · [手工验收清单](#手工验收清单)

## 运行与回退

| 构建命令 | 产物 | 快捷面板 | 内容库 / 预览 | 设置 | 翻译浮窗 | 六处混合控件 |
|---|---|---|---|---|---|---|
| `bash scripts/build.sh` | `dist/ZaFe.app` | Web | Web | Web | Web | Web |
| `ZAFE_NATIVE_M1=1 bash scripts/build.sh` | `dist/ZaFe-M1.app` | 原生 | Web | Web | Web | Web |
| `ZAFE_NATIVE_M2=1 bash scripts/build.sh` | `dist/ZaFe-M2.app` | 原生 | 原生 | Web | Web | Web |
| `ZAFE_NATIVE_M3=1 bash scripts/build.sh` | `dist/ZaFe-M3.app` | 原生 | 原生 | 原生 | Web | Web |
| `ZAFE_NATIVE_M4=1 bash scripts/build.sh` | `dist/ZaFe-M4.app` | 原生 | 原生 | 原生 | 原生 | Web |
| `ZAFE_NATIVE_M5=1 bash scripts/build.sh` | `dist/ZaFe-M5.app` | 原生 | 原生 | 原生 | 原生 | 原生 |

M5 包与正式包共用 `dev.zafe.local` 与日常资料库，内部通过签名内 Info.plist 的 `ZaFeNativeQuick`、`ZaFeNativeLibrary`、`ZaFeNativeSettings`、`ZaFeNativeTranslation`、`ZaFeNativeCaptureControls` 布尔值选择宿主；不写入偏好。先正常退出已有实例，不要并行启动。回退为默认包或 M1–M4 包。M5 包仍复制 `web/` 供默认 Web 路径与 M6 移除前对照使用；M5 开关开启时六处控件均不创建 `WKWebView`。

## 实现范围

- **M5 开关**：`AppController` 新增 `nativeCaptureControls`，由 `AppDelegate` 读取 Info.plist 的 `ZaFeNativeCaptureControls`；`CaptureTools` 将其传给 `PinShelf`、`CaptureRecording`、`RecordingPlayback`、`CaptureOCRWindow`，`AppController` 传给 `DesktopFloatingBall`，`AppDelegate` 传给 `StatusDropPanel`。各入口保留原窗口、采集、录制、回放与事件分发逻辑，只在创建宿主时二选一；默认仍为 Web 路径。
- **StatusDropPanel · drop**：新增 `NonInteractiveHostingView` 承载原有 `StatusDropView`，命中测试返回 `nil`，装饰层不截获拖放/鼠标事件；原生路径直接显示（不再等待 Web 首帧）。补齐目标态文案「拖到这里添加文件 / 松开以添加引用」、组合无障碍标签、主题同步与 `setTargeted` 状态。
- **DesktopFloatingBall · ball**：原生模式不创建 `CaptureWebControls`，直接使用 `Surface` 上已有的原生手柄、工具按钮、倒计时与拖放标签；保留点击、双击截图、拖动吸附、延时截图取消、菜单和辅助功能名称。主题色继续由 `WorkspaceTheme` 写入 `surface` 与按钮 tint。
- **CaptureRecording · recording**：新增 AppKit `NativeRecordingBar`，覆盖准备/启动中/录制中/已暂停/保存中状态、系统声音/麦克风/显示点击选项、计时、暂停继续与停止；忙碌时禁用相关操作，消息显示为错误色。录制计时任务同时驱动原生条；按钮通过互斥闭包调用原 `CaptureRecording` 方法，单次点击只触发一次。
- **CapturePlayback · playback**：新增 AppKit `NativePlaybackBar`，覆盖播放/暂停、播放位置/裁剪起点/裁剪终点三个滑条及时间输出、MP4/GIF/WebP 导出格式、收藏导出文件、导出中/不可用状态与消息；拖动滑条时不被 0.25 秒刷新覆盖，更新仍沿用原 `RecordingPlayback` 的裁剪与 seek 逻辑。
- **CaptureOCRWindow · ocr**：新增 SwiftUI `CaptureOCRFooterView` 与 `CaptureOCRFooterModel`，底栏显示「识别结果 · N 行 / 识别未完成」、复制所选、复制全文、收藏；按钮启用状态跟随行数与选区，选择同步继续驱动图片高亮与文本选区。原识别中、空结果、错误与重试流程保留。
- **PinShelf · pin**：新增 AppKit `PinChromeView` 绘制主题标题栏、外框与分隔线，显示标题/画中画来源图标与应用名、贴图菜单与关闭按钮；鼠标穿透时显示「鼠标穿透已开启 · 从菜单栏解除」并隐藏操作。`PinBody.canDragWindow` 对原生标题栏按实际按钮矩形排除拖动区域，同时保留原标准关闭按钮留白；`PinPanel.present` 原生路径直接显示，不等待 Web 首帧。

## 自动化验证

[NativeCaptureControlsTests](../../Tests/ZaFeKitTests/NativeCaptureControlsTests.swift) 包含 11 项专项场景（悬浮球用例按两种主题执行）：

1. M5 开关贯通 `AppController`、`CaptureTools` 与 `PinShelf`。
2. 拖放面板使用原生宿主、显示立即可用、装饰层不命中、目标态与主题同步、再次打开时重置目标态。
3. 悬浮球原生控件布局、主题 tint、工具展开/收起、点击命中与倒计时取消、隐藏后重开复位（系统玻璃、漫画分镜）。
4. 原生录屏条选项写回 `CaptureRecording`、取消回调与窗口关闭。
5. 原生录屏条状态切换、忙碌禁用、消息错误色与单次动作触发。
6. 原生回放条最小窗口、播放定位、滑条裁剪范围与边界更新原生 `RecordingPlayback`、格式切换、消息同步及播放/暂停。
7. 原生 OCR 底栏状态、行数、选区、复制所选/全文、收藏与主题切换。
8. 原生贴图标题栏按钮、拖动区域排除、关闭窗口、画中画来源元数据转义与窄宽布局、九主题下的按钮前景和 305 pt 宽画中画穿透布局。
9. 435 pt 最小宽度同时显示收藏、格式选择和导出操作，检查导出忙碌状态及失败消息全文提示。
10. OCR 失败后重试、关闭后丢弃未完成的识别结果。
11. 新建和恢复图片贴图时，标题栏按钮不自动取得焦点；系统允许按钮获得焦点时，主动聚焦仍可用。

[停靠](../../Tests/ZaFeKitTests/PinDockTests.swift)、[堆叠与桌面便签](../../Tests/ZaFeKitTests/PinManagementTests.swift)、[画中画](../../Tests/ZaFeKitTests/WindowPinTests.swift) 的 8 项既有用例分别以关闭和开启 M5 开关执行。覆盖边缘停靠及编辑、锁定穿透、堆叠恢复、桌面便签收纳与保留、画中画聚焦及最小化、停止后的画面保留。桌面便签沿用原实现。

贴图焦点反馈前，启用 `ZAFE_M5_COMPARE=1` 复跑全量 Debug 测试，耗时 83.280 秒。**36 套共 271 项，执行 260 项、按配置跳过 11 项，0 项失败，3 条已知问题**（均为 `CaptureWebControlsTests` 录屏选项的既有 WebKit 1 色阶合成差异，与 M5 原生路径无关）。

焦点修正后复跑 NativeCaptureControlsTests、PinDockTests、PinManagementTests 和 WindowPinTests，4 套共 27 项全部通过，耗时 5.590 秒，见 `.build/m5-pin-focus.log`。

全量测试的跳过项为 M0–M4 的 10 个历史对照或性能入口，以及单独在 Release 运行的 M5 采样。录屏对照仍由原测试逐通道校验，超过 1 色阶即失败。日志见 `.build/m5-review-full.log` 和 `.build/m5-focus.log`。

未在自动化中覆盖：真实拖入/离开/释放与跨窗口取消、真实录屏与音频采集、真实回放拖动与窗口缩放手感、真实 OCR 识别耗时与空态、VoiceOver 朗读顺序、多显示器缩放、真实鼠标穿透与跨 Space 行为。这些按[手工验收清单](#手工验收清单)在实机核对；自动化测试未发起外部网络请求。

## 审查整改与离屏对照

- 贴图按钮按自身背景使用正文色，几何色块主题下两个图标均可见。穿透模式为来源预留空间，窄窗改用「穿透中 · 菜单栏解除」，辅助功能保留完整提示。来源图标复用已有图像视图。
- 回放仅在内容变化时重设按钮标题、图标和滑条值。计时刷新不再强制整条重绘，拖动期间保留滑条值。Web 与原生共用裁剪边界逻辑。悬停消息可看全文。
- 离屏检查发现贴图及录屏标题被省略，已加宽并重新截图确认。录屏无消息时控件行垂直居中。

[对照与采样入口](../../Tests/ZaFeKitTests/NativeCaptureEvidence.swift) 使用固定测试状态，输出到仓库根目录下的 `.build/m5-compare/`，不随 Git 提交。每组含 `-web.png`、`-native.png`、`-diff.png` 三份，共 21 张。两个渲染器对应尺寸相同，像素差异仅作定位。

| 文件名前缀 | 2× 图像尺寸 | 检查与可见差异 |
|---|---|---|
| drop-comic | 512 × 188 | 目标提示完整，原生图标与文字横排，Web 纵排 |
| ball-graphite | 372 × 84 | 4 个工具和手柄均可见，符号与底色不同，未采集桌面玻璃材质 |
| recording-native | 1200 × 164 | 准备态三个选项和两项操作完整，原生使用系统复选框 |
| playback-pixel | 870 × 338 | 最小宽度下三个滑条、失败消息、格式、收藏和导出均可见，滑条和时间布局有差异 |
| ocr-paper | 1120 × 80 | 有选区，三个按钮完整，复制按钮使用文字 |
| pin-geometry | 610 × 420 | 标题及两个深色图标完整，按钮形状不同 |
| pin-comic | 610 × 420 | 窄窗穿透提示与来源分开，使用测试图标，来源名称完整 |

贴图只渲染标题框，原生中间区域透明，Web 自带底色。未截取用户桌面或真实画中画内容。以上是代表状态核对，完整九主题视觉审查仍按迁移计划统一进行。

## Release 性能采样

[原始样本](ZaFe-M5-性能采样.csv) · macOS 27.3（26C62），Apple M1 Pro，外接电源。选用菜单栏拖放面板作为代表，系统主题、256 × 94 pt，使用固定屏外位置。Web 与原生顺序交替，各启动 5 个独立 Release 测试进程，各自第一个进程额外复用同一面板开关 30 次。

| 指标 | Web | M5 原生 |
|---|---:|---:|
| 首次创建到可显示，中位数（范围），ms | 368.79（360.30–389.79） | 47.44（43.71–53.63） |
| 复用打开，中位数 / P95，ms | 1.28 / 4.71 | 1.37 / 4.15 |
| 宿主 RSS 中位数，创建前 / 首次显示 / 隐藏后 300 ms，MiB | 57.11 / 93.19 / 93.17 | 57.13 / 74.64 / 75.80 |

首次用时从创建面板计到透明度恢复并调用 `displayIfNeeded()` 返回，Web 另确认未走备用视图。复用打开只计 `show` 到 `displayIfNeeded()` 返回，不含等待和截图。首次显示的等待明显缩短，热开中位数原生高约 0.09 ms，P95 低约 0.56 ms，单轮数据不足以判断稳定差异。原始表中每个进程的 RSS 记在首行，第一轮隐藏后读数包含额外 30 次开关。

未计应用进程启动、物理显示时间或用户可交互时间。面板隐藏时仍被持有，RSS 不含 WebKit 辅助进程，不据此判断内存泄漏、CPU 或整机能耗。其他五个入口没有独立性能结论。日志为 `.build/m5-{web,native}-{1..5}.log`。

## 打包与签名

默认包与 M5 包均已用项目开发签名构建并通过 `codesign --verify --deep --strict`。读取签名包内 Info.plist 确认默认包五项原生开关均未写入，M5 包五项均为 `true`。构建日志见 `.build/m5-review-build.log`、`.build/m5-review-default.log`。焦点修正后单独重建并验签 M5 包，见 `.build/m5-pin-build.log`。

## 复测方法

```sh
export CLANG_MODULE_CACHE_PATH="$PWD/.build/ModuleCache"
export SWIFTPM_MODULECACHE_OVERRIDE="$CLANG_MODULE_CACHE_PATH"
ZAFE_M5_COMPARE=1 swift test --disable-sandbox --no-parallel --cache-path .build/cache
for run in 1 2 3 4 5; do
  for renderer in web native; do
    ZAFE_M5_BENCH=$renderer ZAFE_M5_COLD=$((run > 1)) swift test -c release --disable-sandbox --no-parallel --cache-path .build/cache --filter measureCaptureDrop
  done
done
bash scripts/build.sh
ZAFE_NATIVE_M5=1 bash scripts/build.sh
codesign --verify --deep --strict dist/ZaFe.app
codesign --verify --deep --strict dist/ZaFe-M5.app
plutil -p dist/ZaFe-M5.app/Contents/Info.plist
```

## 手工验收清单

**验收通过**　2026-12-19 用户确认八组验收通过。首次验收仅发现第 6 组新建贴图时「…」按钮自动聚焦。修复后，原生贴图仅在首次置前时清除标题按钮的自动焦点，保留键盘主动导航和焦点提示。用户已确认新建图片贴图及关闭后恢复的焦点复验通过。

复测时请退出其他 ZaFe 实例，优先在隔离的 macOS 测试账户打开 `dist/ZaFe-M5.app`；涉及剪贴板、录屏和文件的检查请使用一次性测试数据，不要使用日常隐私内容。九主题全面视觉审查按计划留到迁移完成后统一进行。

| 编号 | 操作 | 通过标准 |
|---|---|---|
| 1 · StatusDropPanel · drop | 从 Finder 拖动文件到菜单栏图标附近，移入、移出、松开与取消。 | 面板出现且立即显示反馈；目标态切换文案与边框；装饰层不抢拖放事件；松开后文件引用加入资料库，取消不残留面板。 |
| 2 · DesktopFloatingBall · ball | 单击展开/收起，双击截图，拖动并靠近屏幕边缘吸附，展开后点各工具与延时截图取消，检查菜单栏开关与无障碍名称。 | 单击只切换一次；拖动跟手、边缘吸附正确；工具命中区域与图标一致；倒计时可取消；装饰层不截获鼠标；主题色跟随设置。 |
| 3 · CaptureRecording · recording | 框选区域后开始录屏，切换三个选项，开始、暂停、继续、停止，制造麦克风拒绝/启动失败并重试。 | 选项写回录制配置；忙碌时按钮禁用且文案正确；计时推进；暂停/继续状态准确；停止只触发一次并进入回放；失败消息可读。 |
| 4 · CapturePlayback · playback | 打开录屏回放，播放/暂停，拖动播放位置与裁剪起终点，切换 MP4/GIF/WebP 导出，收藏导出文件，缩放窗口。 | 控件状态跟随播放器；拖动滑条不被刷新拉回；裁剪范围与 seek 正确；导出中禁用并显示进度文案；窗口缩放时布局不遮挡。 |
| 5 · CaptureOCRWindow · ocr | 对含多行文字的截图执行识别，检查识别中/空结果/错误重试，点击图片选区与底栏复制所选、复制全文、收藏。 | 底栏显示识别状态与行数；选区同步高亮且按钮启用状态正确；复制内容与选区一致；错误可重试；主题切换同步底栏。 |
| 6 · PinShelf · pin | 创建图片/文字/文件/窗口画中画贴图，使用菜单按钮与关闭按钮，拖动标题栏与内容区，开启鼠标穿透、边缘停靠、堆叠与恢复。 | 标题栏主题正确、画中画来源信息完整且不截断溢出；菜单/关闭按钮命中准确；拖动区域排除按钮；穿透后按钮隐藏且可从菜单栏解除；关闭/重开/停靠与堆叠保持原行为。 |
| 7 · 截图标注 | 用无敏感信息的测试窗口截图，绘制箭头、文字及矩形，修改样式，撤销、重做，再贴到桌面，重新打开标注工具编辑并另存 PNG。 | 选区与标注位置一致，工具栏不遮挡标题按钮，撤销重做可用，导出与画布一致，取消后无残留浮层。 |
| 8 · 桌面便签 | 从测试资料库打开便签，编辑并切换焦点，拖至屏幕边缘，收纳、恢复、重启，再关闭桌面便签。 | 焦点与内容正常，重启后可恢复，关闭浮窗后资料库中的便签与修改仍保留。 |

**每组共同检查**　各入口单独打开、关闭、再打开至少两次，切换浅色、深色与几何色块主题。核对前台应用、窗口层级、按钮边界、键盘焦点和 VoiceOver 名称。用 Esc 取消待录制状态及关闭 OCR 窗口，在 OCR 中用 ⌘A、⌘C 核对复制。条件允许时跨显示器、切换空间并开启减少动态效果和减少透明度。通过标准为无重复动作、无残留状态、无意外抢焦点，控件清晰且可操作。

**重点复查**　回放窗口缩到最小宽度，导出成功后再次触发可控的导出失败，悬停消息可见全文。几何色块主题中检查贴图菜单和关闭图标。将画中画缩至约 305 pt 宽并开启鼠标穿透，确认来源、提示和图标互不遮挡，可从菜单栏解除穿透。
