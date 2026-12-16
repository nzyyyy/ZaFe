# ZaFe 工作说明

## 项目概览

- ZaFe 是本机使用的 macOS 菜单栏记录工具，集中保存纯文本、图片、文件引用和便签；没有云同步或导入导出。
- 使用 Swift 6、SwiftPM、AppKit、SwiftUI、SwiftData 和 Observation。要求完整 Xcode 26+、macOS 26+；主要在 Apple 芯片 Mac 上开发，其他平台和芯片未验证。
- `Sources/ZaFe/main.swift` 是极简可执行入口；应用逻辑和 UI 均在 `Sources/ZaFeKit/`。
- `Tests/ZaFeKitTests/` 使用 Swift Testing；`Resources/Info.plist` 是应用 bundle 配置；`scripts/build.sh` 负责 release 构建、图标、签名和 `.app` 组装。

## 常用命令

在仓库根目录执行：

```sh
# 构建并打包应用，产物为 dist/ZaFe.app
bash scripts/build.sh
open dist/ZaFe.app

# 测试（与 README 保持一致，使用项目内模块缓存）
CLANG_MODULE_CACHE_PATH="$PWD/.build/ModuleCache" \
SWIFTPM_MODULECACHE_OVERRIDE="$PWD/.build/ModuleCache" \
swift test --disable-sandbox --no-parallel --cache-path .build/cache
```

打包默认使用钥匙串中的 Apple Development 签名身份；多个身份可用 `ZAFE_SIGNING_IDENTITY` 指定完整证书名或指纹，临时签名使用 `ZAFE_SIGNING_IDENTITY=- bash scripts/build.sh`。

## 结构与修改边界

- `AppController.swift` 是 `@MainActor` 的应用协调层，管理快捷面板、管理窗口、快捷键、预览和菜单栏交互；窗口/面板行为优先在这里追踪。
- `LibraryStore.swift` 负责资料库、SwiftData 持久化、清理和附件；`Models.swift` 定义记录类型、筛选、设置与保留策略。修改数据生命周期时同时检查收藏、最近删除、重复内容和清理逻辑。
- `ClipboardMonitor.swift` 负责剪贴板轮询、访问授权状态和复制；`SystemServices.swift` 负责全局快捷键与登录启动。不要为了功能自行申请辅助功能、输入监控或完全磁盘访问权限。
- `Views.swift` 和 `StatusDropPanel.swift` 包含 SwiftUI/AppKit UI、拖放和面板外观。快捷面板与管理窗口共享 `AppController`/`LibraryStore` 状态，修改筛选或选择逻辑时检查两处行为。
- 文件记录保存安全书签和路径引用，不复制原文件；删除引用不能删除原文件。数据默认在 `~/Library/Application Support/ZaFe/`，不要在测试或调试中误操作用户资料库。
- 测试使用临时资料库和独立命名的剪贴板；不要读取或覆盖日常剪贴板。系统授权、焦点返回、外观、文件预览和登录启动仍需在真实桌面会话验收。

## 工作约束

- **不要私自新建分支**；除非用户明确要求，否则在当前分支工作。
- **打包只构建 `.app` 包，不构建 DMG**；使用 `scripts/build.sh`，不要添加 DMG 生成或打包步骤。
