<p align="center">
  <img src="Resources/IconDesign/ZaFe-AppIcon.png" width="96" alt="ZaFe 应用图标">
</p>

<h1 align="center">ZaFe</h1>

<p align="center"><strong>从 Mac 菜单栏找回复制过的内容，把需要对照的资料留在眼前。</strong></p>
<p align="center">macOS 26+ · Swift 6 · AppKit &amp; SwiftUI · MIT</p>

<p align="center">
  <a href="#安装">安装</a> ·
  <a href="docs/guide.md">图文使用手册</a> ·
  <a href="docs/guide.md#快捷键">快捷键</a> ·
  <a href="docs/guide.md#常见问题">常见问题</a> ·
  <a href="https://github.com/nzyyyy/ZaFe/issues">反馈问题</a>
</p>

![ZaFe 内容库，左侧按类型浏览，中间选择历史记录，右侧预览快捷面板截图](docs/images/library.png)

刚复制的链接被下一次复制覆盖了？按 **⌃⌥空格** 搜索，点一下记录右侧的时间就能重新复制。要对着截图改代码，按 **⌥1** 框选画面，再按 **⌘T** 把它贴到桌面。需要看实时变化时，可以把整个窗口放进画中画。

## 用 ZaFe 做什么

| 场景 | 操作 |
| --- | --- |
| [找回剪贴板历史](docs/guide.md#剪贴板与文件) | 在快捷面板搜索文字、图片和文件，在内容库按来源筛选或批量收藏。 |
| [用报错信息找截图](docs/guide.md#图片文字搜索) | 开启本机文字识别，输入图片里的一行字，定位并复制匹配内容。 |
| [随手记下待办](docs/guide.md#便签) | 把文字转为图文便签，置顶在桌面，写完收进屏幕边缘。 |
| [对照多份资料](docs/guide.md#桌面贴图) | 把文字、图片和文件贴到桌面，按住 **⌥7** 一起查看，松开恢复。 |
| [盯住另一个窗口](docs/guide.md#窗口画中画) | 用小窗实时查看演示、构建进度或远程桌面，随时冻结为静态贴图。 |
| [截取并标注画面](docs/guide.md#截图与标注) | 选择窗口、控件或任意区域，画箭头、加序号、打码或提取文字。 |
| [录一段操作演示](docs/guide.md#录屏与导出) | 录制窗口、区域或整屏，裁掉首尾，导出 MP4、GIF 或 WebP。 |
| [对照不同译文](docs/guide.md#翻译) | 从选区或剪贴板带入原文，选择 Apple 翻译、在线服务或自定义模型。 |

## 安装

从源码构建需要 **macOS 26 或更高版本**及完整的 **Xcode 26 或更高版本**。项目在 Apple 芯片 Mac 上开发，Intel Mac 尚未验证。

在终端运行以下命令即可使用临时签名在本机启动，无需 Apple 开发证书。

```sh
git clone https://github.com/nzyyyy/ZaFe.git
cd ZaFe
ZAFE_SIGNING_IDENTITY=- bash scripts/build.sh
open dist/ZaFe.app
```

启动后在屏幕顶部菜单栏找到 ZaFe。**单击**打开快捷面板，**右键**打开管理窗口、设置或窗口画中画。需要登录时启动，请先把 `dist/ZaFe.app` 移到「应用程序」，从那里打开，再到「设置 → 通用」开启「登录时启动」。

## 第一次使用

1. 单击菜单栏图标，阅读剪贴板提示，确认当前剪贴板没有敏感内容后点击「开启记录」并允许访问。
2. 依次复制 `周五设计评审` 和 `会议纪要`。按 **⌃⌥空格**，搜索「评审」。
3. 右键结果选择「复制」，回到任意编辑器按 **⌘V**。看到「周五设计评审」就说明历史记录已生效。

> [!IMPORTANT]
> ZaFe 无需账号，资料库保存在本机。剪贴板记录不会自动排除密码和验证码，也没有应用密码保护。普通历史手动删除后无法恢复。使用在线翻译会把原文发送给所选服务。请先了解[数据保留与删除](docs/guide.md#数据保留与删除)和[系统权限](docs/guide.md#系统权限)。

## 开发与反馈

用 Xcode 打开 [Package.swift](Package.swift)。[应用入口](Sources/ZaFe/main.swift)负责启动，[ZaFeKit](Sources/ZaFeKit/) 包含原生界面和应用逻辑。[构建脚本](scripts/build.sh) 负责组装和签名。

<details>
<summary>运行测试与构建签名</summary>

在仓库根目录运行 [Swift Testing 测试](Tests/ZaFeKitTests/)。

```sh
CLANG_MODULE_CACHE_PATH="$PWD/.build/ModuleCache" \
SWIFTPM_MODULECACHE_OVERRIDE="$PWD/.build/ModuleCache" \
swift test --disable-sandbox --no-parallel --cache-path .build/cache
```

测试使用临时资料库和独立命名的剪贴板。系统授权、焦点返回、外观、文件预览和登录启动仍需在真实桌面会话中验证。

有 Apple Development 证书时可直接执行 `bash scripts/build.sh`。多个证书可用 `ZAFE_SIGNING_IDENTITY` 指定完整名称或指纹。保持签名身份一致有助于沿用系统授权。

构建脚本会覆盖 `dist/ZaFe.app` 和 `dist/ZaFe.app.dSYM`。请按版本另存配套的 dSYM，用于解析崩溃日志。

</details>

遇到问题或有功能建议，欢迎[提交 Issue](https://github.com/nzyyyy/ZaFe/issues)。报告问题时请附上 macOS 版本、芯片型号、ZaFe 版本或提交号、复现步骤和实际结果。请先遮住截图里的剪贴板内容、个人路径和密钥。

## 许可证

ZaFe 采用 [MIT 许可证](LICENSE)。随项目分发的 libwebp 遵循其[原始许可证](Sources/CWebP/COPYING)。
