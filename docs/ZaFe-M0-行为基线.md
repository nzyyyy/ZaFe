# M0 行为基线与原生测试清单

旧控制器与测试的路径均以历史提交为准。当前覆盖及实机检查见 [M6 交付记录](ZaFe-M6-交付记录.md)。

行为基准为 `99bc4bb45ac0e4f197a76a6f51762ec479bc55d0`。以正式产品为准，历史设计稿仅辅助视觉核对。清单依据 [AppDelegate](../Sources/ZaFeKit/App/AppDelegate.swift)、[AppController](../Sources/ZaFeKit/App/AppController.swift)、Web 控制器（历史路径 `Sources/ZaFeKit/Web/`）、翻译控制器（历史路径 `Sources/ZaFeKit/Translation/WebTranslationPanelController.swift`）、[页面动作](archive/web/scripts/app.js) 和 [测试](../Tests/ZaFeKitTests/) 整理。动作名用于追踪旧入口。末列是迁移后应验证的行为，未表示已经实现。

所有记录命令按来源窗口和 UUID 重新查找，失效时不得转作用于下一条。异步操作还须匹配查询、版本和选中项。菜单取消无副作用。跨窗口切换前先提交输入法和便签草稿，保存失败保留原窗口与重试入口。

## 系统入口

| 入口与触发条件 | 目标与实现归属 | 失败反馈与原生验证 |
|---|---|---|
| 菜单栏左键、quickPanel、浮球列表按钮 | M1 AppController → QuickPanel | 重复按键只切换一窗；从其他应用呼出，Esc 恢复焦点。记录原窗口和置顶状态 |
| 菜单栏右键、应用菜单 ⌘0、⌘N、⌘O、新建桌面便签 | M2 AppDelegate → WindowCoordinator、DesktopNotes | 取消文件面板不新增记录；菜单收起再前置，编辑冲突保留副本。LibraryActionTests、DesktopNoteTests |
| 菜单设置、九主题、Dock、悬浮球开关 | M3 AppDelegate → AppSettings | 设置在菜单收起后打开；重启检查选中、可见性、主题同步。SettingsPreferenceTests |
| 截图、贴剪贴板、恢复最近贴图、按住显示全部贴图 | M5 HotKeyAction 的 screenshot、pinClipboard、restorePin、peekPins → CaptureTools | 注册失败显示通知；录制中禁止再次截图，菜单跟踪期间只响应一次，松键终止临时显示。CaptureSelectionTests、PinManagementTests |
| 画中画、平铺、恢复排列、全部显示或隐藏、解除穿透 | M5 CaptureTools → 窗口选择器与 PinShelf | 无历史禁用恢复；来源消失可关闭，取消选择不新建。WindowPinTests、PinDockTests 和实机跨 Space |
| 输入、剪贴板、划词翻译的菜单或 translateInput、translateClipboard、translateSelection | M4 AppController → TranslationController | 空输入、权限拒绝、取词失败可恢复；实机检查源应用焦点。TranslationTests |
| 编辑菜单撤销、重做、剪切、复制、粘贴、全选及 ⌘Q | AppDelegate → 当前响应者、退出保存流程 | 非编辑状态不误改记录；退出保存失败不得丢稿。LibraryNoteEditorTests 与实机输入法 |

## 快捷面板 M1 与内容库 M2

快捷面板以 WebQuickPanelTests、LibraryQuickPanelTests 为回归来源，内容库以 WebLibraryIntegrationTests、WebLibrarySnapshotTests 为来源。共享行在两个窗口分别执行以下命令，核对另一个窗口的查询、选择、滚动不变。

| 入口与触发条件 | 目标与实现归属 | 失败反馈与原生验证 |
|---|---|---|
| panelDragRegion、togglePin、toggleAppearance、showThemeMenu、closeQuickPanel | QuickPanel 标题栏、AppController | 控件不可拖窗，菜单不越屏，置顶和便签自动置顶分别验证，尺寸异常回到可见屏幕 |
| quickFilter、quickQuery、quickOpen、quickBack | 快捷列表与详情 → LibraryStore | 六类、计数、空态、连续改词和中文组字；返回清详情并恢复原位置，原行消失选相邻行 |
| quickCopy、悬停行 ⌘C、空格预览 | QuickPanel → RecordActionService | 仅时间区换图标，长标题不跳动，便签复制纯文本；编辑时键盘操作交给编辑器，失败不显示成功 |
| performNoticeAction、dismissNotice、resumeClipboard、openClipboardSettings | 面板通知、内容库或设置 → ClipboardMonitor | 按通知 ID 重试或关闭，旧通知不影响新通知；拒绝权限保留设置入口。ClipboardMonitorTests |
| setFilter、setQuery、selectRecord、showAppearance | 内容库 → LibrarySelectionModel、AppSettings | 覆盖两种布局、来源筛选、排序、Shift 范围和 Command 增减选；空态无过期详情 |
| recordMenu、copy、toggleFavorite、delete、restore、toggleTrashCheck、setTrashSelection | 行右键、详情、最近删除 → LibraryStore | 普通记录直接删除，受保护记录进入最近删除；恢复、批量、彻底删除确认与取消。删除引用不删源文件。LibraryPersistenceTests |
| chooseFiles、拖入、prepareDrag、openFile、revealFile、复制路径 | 列表与文件详情 → RecordActionService、系统文件服务 | 外部拖入、内部拖动、取消、失效书签和访问拒绝；提示引用不可用，不复制错误目标 |
| preview、closePreview、缩放、拖动 | 两窗 → 图片预览、Quick Look | 附件丢失给出错误，切换记录不串图，关闭恢复来源。WebPreviewTests、100% 与 120% 快照 |
| pinRecord、saveImage、convertToNote、desktopNote | 右键或详情 → CaptureTools、DesktopNotes、LibraryStore | 校验类型，保存取消不写文件，重复打开同一便签不重复创建。LibraryActionTests |
| indexImage、moveImageHit、viewImageText、copyImageLine、openOCRSettings | 图片命中和详情 → ImageOCRIndex、CaptureOCRWindow、设置 | 待处理、空结果、失败重试、前后命中；旧版本不得复制错行。ImageOCRTests |
| newNote、updateNoteTitle、updateNoteBody、editorFocus、openNativeNoteEditor、attach | 便签详情 → LibraryStore、原生编辑器 | 纯文本与带图便签，附件失败、并发编辑、切换、关闭及退出；检查冲突副本和附件仍可读。LibraryNoteEditorTests、DesktopNoteTests |
| openManager、openQuickPanel、openSettings、returnToLibrary | WindowCoordinator → 内容库、快捷面板、设置 | 重复导航复用窗口，失败保留来源状态，实机检查前置和键盘焦点 |

## 设置 M3 与翻译 M4

| 入口与触发条件 | 目标与实现归属 | 失败反馈与原生验证 |
|---|---|---|
| setSettingsTab、setLogin、openLoginSettings、revealLibrary | 设置 → AppSettings、LoginItems、Finder | 登录状态按系统回读，需授权时引导设置，目录不可用不崩溃。WebSettingsTests |
| recordingShortcut、setHotKey | 快捷键录制 → 全局热键服务 | 冲突、取消、非法组合保留原值，退出录制恢复快捷键。SettingsPreferenceTests |
| applyHistory、setAutomaticImageOCR、backfillImages、pauseImages、retryImages、clearImageIndex | 历史设置 → LibraryStore、ImageOCRIndex | 越界不提交，清理确认，暂停恢复与失败计数；收藏及附件保护。ImageOCRTests、LibraryPersistenceTests |
| setAutoPinNotes、setFloatingBall、setSmartSelection、setLayout、setTheme | 设置 → AppSettings 与各窗口 | 重启回读，旧布局回退，主题菜单同步。SettingsPreferenceTests |
| openAnnotationSettings、annotationChange、openAccessibilitySettings | 截图设置 → CaptureAnnotationSettings、系统设置 | 按工具核对字段、色板、无效值与权限拒绝，当前画布颜色隔离。CaptureAnnotationTests |
| openEngine、setEngineEnabled、moveEngine、addModel、editModel、deleteModel、setOfficialAPI、configureCredentials | 设置内引擎列表 → 模型编辑器与凭据面板 | 非法 ID、越界移动、空配置、取消删除和凭据写入失败；重开核对顺序，不记录密钥。WebEnginesTests |
| panelDragRegion、toggleTranslationPin、closeTranslation、manageTranslationEngines | 翻译标题栏 → TranslationController、设置 | 拖动排除工具按钮；失焦、置顶和返回检查。WebTranslationTests |
| switchTranslationMode、setTranslationText、translationComposition、chooseSourceLanguage、chooseTargetLanguage | 翻译输入区 → 翻译模型 | 切模式、组字回车、空输入和语言变更；过期响应丢弃。WebTranslationTests |
| translateFirst、translateEngine、retryTranslation、copyTranslation、pronounce、lookUp | 单引擎和多引擎结果 → 翻译服务、剪贴板与系统词典 | 模拟并发乱序、超时、取消、无结果、重试；仅成功项可复制。TranslationTests |

## 混合控件 M5

沿用 CaptureWebControlsTests 的事件和状态断言，逐项替换成原生按钮或拖放测试。实机另验无障碍标签、键盘、置前、缩放和命中区域。

| 入口与触发条件 | 目标与实现归属 | 失败反馈与原生验证 |
|---|---|---|
| drop 拖入菜单栏、离开、释放 | StatusDropPanel → AppDelegate | 装饰不拦截，取消不写入，失效文件通知 |
| ball 单击展开、双击截图、倒计时、取消、拖放与靠边 | DesktopFloatingBall → AppController | 拖入取消倒计时，多屏吸附不越界，不重复触发 |
| recording 的 start、cancel、pause、stop、systemAudio、microphone、showMouseClicks | CaptureRecording | 仅准备态改选项，权限拒绝可退出，暂停恢复、计时、停止只落盘一次 |
| playback 的 play、durationPosition、clipStart、clipEnd、format、export、favorite | CapturePlayback | 拖动限界、非法时长忽略，导出失败保留可重试状态。CaptureOutputTests |
| ocr 的 copySelection、copyAll、favorite | CaptureOCRWindow | 识别中、错误、空结果和无选区的禁用反馈。CaptureOCRTests |
| pin 的 controls、close、拖动、收纳、恢复 | PinShelf → 工具菜单与 PinDock | 关闭不误拖动，穿透可解除，仅收纳标签合并。PinDockTests、PinManagementTests |
