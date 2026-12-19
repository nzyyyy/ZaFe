# M6 移除运行时网页依赖与交付记录

2026-12-19 · 基于 `codex/native-quick-panel-spike` 的 `7111918`（M5 验收提交）。对应[全原生迁移方案](ZaFe-全原生迁移方案.md)。**产品源码与打包已移除运行时网页依赖，自动化测试、打包签名和依赖扫描通过；用户确认正式包通过实机验收，M6 阶段关闭。**

[运行与回退](#运行与回退) · [实现范围](#实现范围) · [测试迁移](#测试迁移) · [验证结果](#验证结果) · [实机验收](#实机验收)

## 运行与回退

> 验收后本地只保留 `dist/ZaFe.app`。历史签名包、阶段截图、日志、临时测试库及一次性验证脚本已清理。下文的本地路径记录验收时的产物位置。可运行 `bash scripts/m6-visual.sh` 和 `bash scripts/m6-performance.sh` 重新采集截图和性能数据，原始采样和签名无法原样恢复。

| 构建命令 | 产物 | 界面与控件 |
|---|---|---|
| `bash scripts/build.sh` | `dist/ZaFe.app` | 全部原生 SwiftUI / AppKit |

已清除 `ZAFE_NATIVE_M0` 至 `ZAFE_NATIVE_M5`、`ZAFE_NATIVE_DEMO` 构建分支和 Info.plist 中的 `ZaFeNative*` 开关。正式包不再包含 `web/`，也不再创建 `WKWebView` 或安装脚本消息处理器。如需重建 M5，请在独立目录导出提交 `7111918`，在该目录执行 `ZAFE_NATIVE_M5=1 bash scripts/build.sh` 并验签。本次未变更资料库格式，回退不覆盖用户资料库、不删除附件、不重置偏好。

## 实现范围

- **移除网页宿主与桥接**：删除 `Sources/ZaFeKit/Web/` 全部 19 个文件（Web 快捷面板/内容库/设置/预览控制器、快照、消息桥、资源 scheme、记录 payload/action/menu、`WebResources`、`WebSnapshotSupport`），删除 `CaptureWebControls`、`WebTranslationPanelController`、`WebTranslationSnapshot`。
- **迁出通用能力**：`WebRecordMenu` 迁为 [RecordMenu](../Sources/ZaFeKit/UI/RecordMenu.swift)，去掉网页 `show` 入口；`WebObservation` 迁为 [ViewObservation](../Sources/ZaFeKit/UI/ViewObservation.swift)；`TranslationAppleSessionHost` 迁入 [NativeTranslationPanel.swift](../Sources/ZaFeKit/Translation/NativeTranslationPanel.swift)；剪贴板设置入口直接调用 `ClipboardMonitor.openClipboardSettings()`；`WebActionError` 使用 `AppActionError`。
- **清理跨模块网页入口**：删除 `LibraryStore.applyWebNoteEdit`、`AppController.prepareDragURL` / `RecordActionService.prepareDragURL`、`imageOCRAction` 的 payload 重载和 `QuickPanel` 的网页标题栏拖动区域接口；`ImageOCRSearch` 与记录贴图等原生调用保留。
- **入口去开关**：[AppController](../Sources/ZaFeKit/App/AppController.swift)、[AppDelegate](../Sources/ZaFeKit/App/AppDelegate.swift)、[WindowCoordinator](../Sources/ZaFeKit/App/WindowCoordinator.swift) 不再按开关选择宿主；快捷面板、内容库、设置、翻译浮窗、附件预览、拖放面板、悬浮球、录屏、回放、OCR 底栏、贴图标题栏统一使用原生实现。
- **清除试用入口**：删除 `NativeQuickDemo.swift`、`NativeQuickSpike.swift`、`WebSnapshotHarness.swift` 和 `scripts/quick-spike.sh`；`main.swift` 固定使用 `AppDelegate`；模拟记录生成迁入测试支持。
- **打包与资源**：[build.sh](../scripts/build.sh) 只构建 `dist/ZaFe.app`，不复制 `web/`，不再写入 `ZaFeNative*` 键；打包前先移除旧 `.app`，避免 `ditto` 合并残留已删除的网页资源。保留应用图标、原生资源 bundle 和 `libwebp` 许可文件。
- **文档**：[README](../README.md) 更新开发说明与便签冲突文案；[Web 原型](archive/web/) 与 `ZaFe-交互设计稿.html` 仅作为历史原型和视觉参考保留在仓库，不参与构建。

## 测试迁移

已删除的网页专用测试包括 `WebBaselineTests`、`WebEnginesTests`、`WebLibraryIntegrationTests`、`WebLibrarySnapshotTests`、`WebPreviewTests`、`WebQuickPanelTests`、`WebSettingsTests`、`WebTranslationTests`、`CaptureWebControlsTests`、`NativeQuickSpike`、`WebSnapshotHarness`。

按 [M0 行为清单](ZaFe-M0-行为基线.md) 核对原生覆盖。原测试中仅适用于 DOM、脚本桥、网页快照序列化和资源 scheme 的断言随实现移除。

- `NativeLibraryTests`：记录菜单、无复制贴图、原生附件预览打开与主题、原有筛选/多选/删除/草稿/冲突/重试覆盖。
- `NativeQuickPanelTests`：便签自动置顶、原生便签编辑器窗口、快捷复制确认语义、图片 OCR 搜索与清除、原有搜索/组合输入/位置恢复覆盖。
- `NativeSettingsTests`：设置窗口内截图快捷键与菜单跟踪、菜单收起后窗口置前、原有偏好/引擎/标注/返回内容库覆盖。
- `NativeCaptureControlsTests`：贴图标题栏拖动阈值与工具区域、截图工具栏九主题背景；原有六处控件覆盖保留。
- `NativeBaselineTests`：设计稿基线哈希、修订号递增、相对时间格式和混合记录基线。
- `LibraryQuickPanelTests`、`DesktopNoteTests`、`CaptureOutputTests`、`LibraryNoteEditorTests`、`ImageOCRTests` 改为原生焦点、原生回放、原生预览和类型化 OCR 调用。
- 视觉/性能证据入口 `NativeLibraryEvidence`、`NativeSettingsEvidence`、`NativeTranslationEvidence`、`NativeCaptureEvidence` 改为纯原生快照与采样，M2 至 M5 的 BENCH 开关只接受 `native`，旧命令中的 `web` 不再产生伪装为 Web 的原生数据。M1 兼容 `1`。使用 `web` 作为五项参数的负对照全部跳过，见 `.build/m6-web-negative.log`。

## 验证结果

全量 Debug 测试：

```sh
CLANG_MODULE_CACHE_PATH="$PWD/.build/ModuleCache" \
SWIFTPM_MODULECACHE_OVERRIDE="$PWD/.build/ModuleCache" \
swift test --disable-sandbox --no-parallel --cache-path .build/cache
```

结果：**27 套共 227 项，执行 216 项，按配置跳过 11 项视觉与性能入口，0 项失败**，耗时 29.970 秒。日志见 `.build/m6-final-full.log`。

打包与签名：

```sh
bash scripts/build.sh
codesign --verify --deep --strict dist/ZaFe.app
```

结果：Release 构建成功，`dist/ZaFe.app` 验签通过；`dist/ZaFe.app/Contents/Resources/` 仅含 `AppIcon.icns`、`ZaFe_ZaFeKit.bundle` 和 `libwebp` 许可文件，无 `web/`。日志见 `.build/m6-final-build.log`。

M6 依赖扫描：

```sh
rg -n 'import WebKit|WKWebView|WKScriptMessageHandler|callAsyncJavaScript|evaluateJavaScript' Sources/ZaFeKit Sources/ZaFe
otool -L dist/ZaFe.app/Contents/MacOS/ZaFe | grep WebKit
test ! -e dist/ZaFe.app/Contents/Resources/web
```

结果：前两条无匹配，第三条成功；签名包 Info.plist 不含 `ZaFeNative*` 键。`DeepLWebTranslation` 与 `YoudaoWebTranslation` 是网络翻译服务适配器，按计划保留。

### 跨版本磁盘读写

本次在 `.build` 下导出 M5、复制当前源码，用三次独立测试进程依次执行 M5 写入、M6 打开并写入、M5 再次打开。临时 SwiftData 资料库和独立 UserDefaults 域中，收藏文本、图片字节、便签附件字节、文件书签读取、双栏布局、快捷键码与修饰键均通过。M5 回读到 M6 新增的文本和改为石墨的主题。一次性测试源码与日志在 `.build/M6RoundTrip.swift`、`.build/m6-round.log`。此演练覆盖存储层，签名应用的验证见[实机验收](#实机验收)。

## 行为核对与视觉重放

| 行为组 | 自动化核对 | 桌面验收范围 |
|---|---|---|
| 菜单、快捷键、便签、退出 | LibraryActionTests、DesktopNoteTests、LibraryNoteEditorTests 覆盖窗口路由、保存失败和冲突保护 | 焦点归还、系统快捷键、输入法 |
| 快捷列表与内容库 | NativeQuickPanelTests、NativeLibraryTests 覆盖检索、返回位置、多选、删除、菜单、复制和贴图 | 跨应用拖放、文件权限 |
| 图片、OCR、附件 | 固定 1110×594 内容库中点击下一处，检查图片标记变化及第二行复制结果。710×506 预览加载 1024 像素附件后点击放大，检查实际文档高度达到 125% | 真实文件、识别质量、不同显示比例 |
| 设置与引擎 | NativeSettingsTests、SettingsPreferenceTests 覆盖快捷键、保留策略、凭据编辑与偏好恢复 | 登录项、系统授权、真实凭据 |
| 翻译 | NativeTranslationTests、TranslationTests 覆盖切换、并发、过期响应和重试 | 划词取词、系统翻译和真实服务 |
| 六处混合控件 | NativeCaptureControlsTests 及各采集、回放、贴图专项覆盖交互、状态和窗口生命周期 | 多屏拖放、实际录屏与声音、画中画 |

在完整 Xcode 的 macOS 桌面会话执行。脚本将最后保留 Web 的 `7111918` 导出到独立目录，不切换分支。历史和当前测试均仅采集自身构造的视图。保留首次输出的 Reference 路径可跳过历史重建。

```sh
bash scripts/m6-visual.sh
```

输出在 `.build/m6/m1-compare` 至 `m5-compare`。原生截图依次为 14、24、63、30、55 张，共 186 张。历史 Web 可配对 14、24、29、30、7 张，共 104 组。维度不符、参考图数量不符或文件缺失会使测试失败。差异图以红色标出变化，另有 1 像素偏移负对照。时间、临时文件路径、系统材质可能变化，不能据差异像素数直接判断通过。

已检查九主题离屏总览，重点抽查 OCR 标记、预览缩放条、翻译空态和悬浮球。原生预览默认适应窗口，旧 Web 预览采用可滚动原图；标题、关闭与缩放控件位置不同。悬浮球的透明背景和图标风格不同。快捷面板 OCR 测试图片是 2×2 白色图，标记位置以内容库大图核对。未发现整窗空白或主要操作区缺失。交互态、日夜材质和辅助功能另见实机验收。离屏截图保留作视觉参考，未逐张确认像素基线。

## Release 采样

运行 `bash scripts/m6-performance.sh`，在 Apple M1 Pro、macOS 27.3、Swift 6.4.4、交流供电下使用 Release 测试程序。每个入口分别启动五次测试进程，计时从请求展示开始。热唤起 30 次，P95 取排序后的第 29 项。短数据使用文本与便签，混合数据每档含一组固定图片、文件和富文本附件，其余用短数据补齐。搜索和清空各 3 次，统计中位数。离屏列表计时到记录数量匹配且完成布局、显示请求，不能据此推断屏幕上首次可操作时间。

原始样本见 `.build/m6-perf-test.log`。以下时间单位为毫秒。冷样本的进程彼此独立，热样本为复用窗口，快捷面板通过快捷命令关闭再打开，内容库隐藏后再显示。多窗口在同一测试进程中按顺序采样，内存包含前序测试影响。

| 入口 | 首次中位数（范围） | 热中位数 | 热 P95 |
|---|---:|---:|---:|
| 快捷面板，8 条短记录 | 136.2（126.4–141.3） | 20.7 | 31.3 |
| 内容库，8 条短记录 | 180.7（179.4–184.5） | 8.9 | 15.8 |
| 设置 | 149.7（141.8–168.9） | 9.7 | 14.4 |
| 翻译，输入框获得焦点 | 171.5（164.6–173.9） | 35.0 | 42.6 |
| 拖放面板 | 43.6（41.3–44.6） | 1.3 | 4.9 |

| 数据 | 快捷面板搜索 / 清空 | 内容库搜索 / 清空 | 内容库滚动指令中位数 / P95 |
|---|---:|---:|---:|
| 短 8 | 13.2 / 22.1 | 6.8 / 10.7 | — |
| 短 1,000 | 13.3 / 15.9 | 7.7 / 20.3 | 5.5 / 8.8 |
| 短 10,000 | 21.5 / 86.3 | 28.5 / 167.9 | 5.4 / 8.1 |
| 混合 8 | 17.6 / 25.0 | 8.8 / 14.5 | — |
| 混合 1,000 | 12.4 / 21.0 | 7.6 / 20.0 | 5.7 / 8.6 |
| 混合 10,000 | 21.2 / 88.7 | 29.0 / 172.7 | 5.3 / 7.0 |

内容库 8 条短记录 / 混合记录的宿主 RSS 首开为 110.1 / 98.4 MiB，第 20 次为 128.9 / 113.4 MiB，30 次后切换分类再隐藏 300 ms 为 130.7 / 113.3 MiB。前 20 次循环的进程 CPU 为 553 / 507 ms，中断唤醒均为 1,561 次。万条滚动往返 40 步的 CPU 为 342 / 317 ms，中断唤醒为 67 / 66 次。窗口仍复用，需结合更长时间实机采样判断内存趋势。

与 M2 历史原生万条混合记录的 29.3 / 172.9 ms 相近。混合 8 条快捷面板首次搜索和清空分别出现 105.4 与 118.2 ms，短记录清空出现一次 413.0 ms。独立重复两轮，六次清空分别为 14.7、18.6、78.0、11.2、81.2、78.1 ms。未再次出现 413 ms，但仍有波动，如再次出现卡顿，跟踪输入到首帧的耗时。原始结果见 `.build/m6-quick-repeat-{1,2}.log`。

## 实机验收

**2026-12-19 用户确认以下五组验收通过，M6 关闭。** 本次确认覆盖正式包使用体验。未收到单独的 Instruments 轨迹或首帧计时数据，性能量化结果以上述 Release 采样为准。以下保留复验步骤。

**请在隔离的 macOS 测试账户中操作。** M5 与 M6 使用同一标识和当前账户的 `~/Library/Application Support/ZaFe/`。复制应用或把资料库放到任意临时目录不会切换数据源。仅用合成记录及测试文件，不替换日常资料库、保留仓库的 `docs/archive/web/`。每次换包前提交输入法和草稿、等待附件写完、结束录制后完全退出。保存失败则留在原窗口重试。

1. 在空白测试账户中将签名 M6 复制到仓库外并启动。确认菜单栏图标、快捷面板、内容库、设置和翻译浮窗正常，可创建记录、退出并重开。
2. 在另一干净测试账户或恢复到干净测试快照，先用 M5 建立收藏文本、图片、图文便签、文件引用，改主题、布局及快捷键。退出后用 M6 打开，逐项查看并修改便签、新建记录。退出后回到 M5，确认新旧内容、附件、文件、偏好和实际快捷键均可用。
3. 从其他应用呼出面板，用中文输入、搜索、进入详情再返回，按 Esc 检查焦点归还。实际验证剪贴板、拖放面板、悬浮球、录屏与回放导出、OCR 底栏、贴图标题栏、画中画和翻译权限。
4. 浅色、深色桌面及不同缩放屏幕检查九主题。核对键盘焦点、悬停复制、按下、禁用、加载、错误和空态，开启减少透明度、减少动态效果及 VoiceOver 检查可读性、标签、操作和遮挡。
5. 在真实桌面记录进程启动至首次可操作时间，用 Instruments 检查连续滚动、键盘移动、缩略图及详情返回时的慢帧和阻塞。离屏数据不涵盖合成器、整机能耗或实际输入延迟。
