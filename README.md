# 活码台 · LiveQR

[简体中文](#简体中文) · [English](#english) · [下载 macOS 和 Windows 版 / Downloads](https://github.com/Lim3277777/LiveQR/releases/latest)

## 简体中文

活码台是一款适用于 macOS 和 Windows 的固定二维码管理工具。比如活动报名网址变了，在 App 里换一张二维码截图。访客扫描原来的固定二维码，就能在网页上看到新的报名二维码。

### 安装与设置

**Windows x64** · 下载以 `Windows-x64.zip` 结尾的压缩包，解压后打开 `LiveQR.exe`。已包含运行时，程序未签名。按 **Ctrl+N** 新建草稿。用「连接已有服务」登录自己的 LiveQR 服务，即可管理已发布的二维码。详见 [Windows 使用与构建指南](Windows/README.md)。

**macOS** · 需要 Apple Silicon Mac 和 macOS 14 或更新版本。从 [GitHub Releases](https://github.com/Lim3277777/LiveQR/releases/latest) 下载以 `macOS-arm64.zip` 结尾的压缩包，解压后把 App 拖到「应用程序」。安装包包含发布工具，采用本机临时签名。

两端都支持七种界面语言、跟随系统、浅色和深色。Windows 在右上角直接选择。以下外观设置适用于 Mac。

点窗口右上角的半黑半白圆、太阳或月亮图标。在这里可以选择「跟随系统」「浅色」或「深色」，也可以切换简体中文、英语、日语、韩语、西班牙语、法语和德语。设置会自动保存。macOS 26 及以上使用原生液态玻璃，较早版本使用系统材质。

**Dock 图标**默认与访达一致。选「跟随应用」，运行中的 Dock 图标会随窗口切换黑白配色。改回「与访达一致」即可恢复系统图标。二维码预览和导出始终保持白底黑码。

在 macOS 26 及以上版本，若希望桌面快捷方式、访达和 Dock 一起随系统变色，请保留「与访达一致」，从「Dock 图标」菜单打开「系统图标设置…」，在「图标与小组件样式」里选「深色」→「自动」。这项系统设置也会影响其他应用和小组件。活码台不会自动修改它。

### 第一次发布

**Windows** · 首次部署 Cloudflare 或使用草料需要 Mac。Windows 可离线编辑草稿，连接已有服务后可发布、换图、核对、导出和删除。两端登录同一服务即可管理同一批线上记录，本机草稿不会自动同步。

**macOS**

1. 在左侧选择「草料」或「Cloudflare」。
2. 按 **⌘N**，输入二维码名称，点「选择二维码截图」或「粘贴截图或链接」，然后点「保存草稿」。支持包含 HTTP 或 HTTPS 网页链接的二维码。
3. 选中草稿，按下表完成发布。
4. 点「保存固定二维码」。扫描保存的图片，确认网页上显示的是你选的二维码，再把固定二维码印到海报上。

| 服务 | 操作 |
| --- | --- |
| 草料 | 点「草料账号」→「登录草料」。看到「已登录」后点「发布二维码」。已有对应的草料固定二维码时，可点「导入固定二维码」。 |
| Cloudflare | 点「开通并发布」，在浏览器授权。已有兼容服务时，展开「已有自己的服务」，输入服务网址和管理密码。 |

Mac 的简体中文界面提供两种服务。切换到其他语言后，只显示 Cloudflare 的记录和本机草稿。切回中文即可恢复之前的服务选择。切换语言不会迁移、删除或发布已有记录。

### 换图与核对

选中已发布的记录，点「编辑页面二维码」→「选择二维码截图」。检查「二维码指向的网页」，再点「更新页面二维码」。用原来的固定二维码扫码，或点「核对页面二维码」。Cloudflare 发布后会自动核对。网络中断时可点「重新核对」。

草料换图需要保持登录。如果自动操作中断，点「显示草料」查看当前步骤。若提示记录已被修改，请先读取最新内容，再决定是否换图。

### 删除与服务更新

Windows 选中一条记录后点「删除」并确认。Mac 点「选择」，勾选项目，点「删除」并确认。删除已发布的记录会让分享出去的固定二维码失效。使用草料时，可在草料后台确认删除，再由活码台核对原网址，也可使用具有「完全」权限的草料个人 API Key。

如果用这台 Mac 开通过 Cloudflare 服务，在侧栏底部点「Cloudflare 连接」，再点「登录 Cloudflare 并更新服务」。更新沿用原网址和数据库。自行部署的服务由管理员更新。新版服务会在写入时检查记录版本，防止一次较早的编辑覆盖后来的修改。扫码页的默认提示会跟随访客浏览器的语言，已填写的自定义文案会保留。

### 从源码构建

Windows 客户端见 [Windows/](Windows/README.md)。下列步骤用于构建 Mac 版。

安装 Xcode 命令行工具和带 npm 的官方 arm64 Node.js 22.12 或更新版本。如需桌面图标支持深浅切换，请选用完整的 Xcode 26 或更新版本。首次构建需要联网下载锁文件指定的依赖。在项目根目录运行以下命令。

```sh
./build.sh
open "build/活码台.app"
```

| 路径 | 内容 |
| --- | --- |
| 根目录的 `.swift` 文件 | 原生界面、二维码识别、存储、账号和发布 |
| `Resources/*.lproj/` | 界面翻译和系统权限提示 |
| `Resources/Web/` | 扫码页面、管理后台和 Cloudflare Worker |
| `Resources/publish.mjs`、`Publisher/` | 部署脚本和锁定的 npm 依赖 |
| `Resources/update-poster.js` | 草料网页中的换图操作 |
| `Tests/` | 回归测试 |

### 反馈与许可

使用问题和功能建议可提交到 [Issues](https://github.com/Lim3277777/LiveQR/issues)。参与开发前请阅读[贡献指南](CONTRIBUTING.md)和[行为准则](CODE_OF_CONDUCT.md)。涉及私密链接或账号安全的问题，请按[安全报告流程](SECURITY.md)私下反馈。公开截图请遮住二维码和账号信息。

活码台是独立客户端，采用 [Apache License 2.0](LICENSE)。网页部分基于 [xxnuo/serverless-qrcode-hub](https://github.com/xxnuo/serverless-qrcode-hub)，改动与第三方组件见 [NOTICE](NOTICE)。

## English

[简体中文](#简体中文) · [Download for macOS and Windows](https://github.com/Lim3277777/LiveQR/releases/latest)

LiveQR for **macOS and Windows** lets you **update a QR code without reprinting your poster**. Print the fixed QR code once. When someone scans it, a page opens with the latest QR code you published. Replace the source image whenever its link changes.

### Install and personalize

**Windows x64** · Download the archive ending in `Windows-x64.zip`, extract it and open `LiveQR.exe`. The unsigned app includes its runtime. Use the language and appearance menus in the upper-right corner. See the [Windows guide](Windows/README.md#english).

**macOS** · You need an Apple Silicon Mac running macOS 14 or later. Download the archive ending in `macOS-arm64.zip` from [GitHub Releases](https://github.com/Lim3277777/LiveQR/releases/latest). Unzip it and drag the app to Applications. The app uses an ad hoc signature and includes the publishing tools.

Click the half-filled circle, sun, or moon in the upper-right corner. In the menu next to the globe, choose **English**. You can also select Simplified Chinese, Japanese, Korean, Spanish, French, or German. Choose **System**, **Light**, or **Dark** for appearance. LiveQR remembers your settings. The controls use Liquid Glass on macOS 26 and later and standard materials on earlier versions.

The **Dock icon** defaults to **Match Finder**. Choose **Match app** to switch the running Dock icon between black and white with the window. Choose **Match Finder** again to restore the system icon. QR previews and exports stay black on white.

On macOS 26 and later, keep **Match Finder** to sync the desktop alias, Finder, and Dock with macOS appearance. Open **System icon settings…** from the **Dock icon** menu and choose **Dark** → **Auto** under **Icon & widget style**. This affects other apps and widgets too. LiveQR never changes that setting automatically.

### Publish your first QR code

**Windows** · Press **Ctrl+N** to save a draft. Use **Connect to a service** with the HTTPS address and admin password of an existing LiveQR deployment. Publishing, editing, verifying, exporting and deleting work on the same service as the Mac app. Drafts stay local. Use a Mac for initial Cloudflare deployment.

**macOS**

1. Press **⌘N**, enter a name, and click **Choose QR Code Screenshot** or **Paste Screenshot or Link**. The QR code must contain an HTTP or HTTPS link.
2. Click **Save Draft** and select the draft in the sidebar.
3. Choose **Set Up and Publish**. Sign in to Cloudflare in your browser. If you already have a compatible service, expand **Use an existing service** and enter its URL and admin password.
4. Click **Save Fixed QR Code**. Scan the saved code with your phone to check the result before printing.

| What you keep | What you can change |
| --- | --- |
| The QR code on the poster and its public URL | The QR code displayed on the page |

On Mac, the English interface uses Cloudflare directly. Simplified Chinese also offers a second hosting provider. Switching languages leaves existing records on their original service. Return to Simplified Chinese to see that provider again.

### Replace and verify a code

Select **the existing code**, click **Edit QR Code on Page**, choose a new screenshot, check **QR code destination**, and click **Update QR Code on Page**. LiveQR checks the public page after saving. If the connection drops, click **Try Again**. To see what a visitor sees, scan the code you printed earlier.

If another person edited the same code, reconnect to load the latest version before deciding what to change.

### Delete a code or update the service

On Windows, select a record, click **Delete**, and confirm. On Mac, click **Select**, check the items, click **Delete**, and confirm. Deleting a published code disables the shared link.

If you set up Cloudflare on this Mac, click **Cloudflare** at the bottom of the sidebar, then **Sign In to Cloudflare and Update**. The update keeps the URL and database. For a separately managed service, ask its administrator to update it. The new service checks for conflicting edits before writing. Default instructions on the public page follow the visitor’s browser language. Custom text stays as written.

### Build from source

For Windows, see [build and test](Windows/README.md#build-and-test). The steps below build the Mac app.

Install the Xcode Command Line Tools and an official arm64 build of Node.js 22.12 or later with npm. Use the full Xcode 26 or later to build adaptive Finder icons. The first build downloads the dependencies pinned in the lockfile. Run these commands from the repository root.

```sh
./build.sh
open "build/活码台.app"
```

| Path | Contents |
| --- | --- |
| Root-level `.swift` files | Native interface, QR recognition, storage, accounts, and publishing |
| `Resources/*.lproj/` | Interface translations and permission prompts |
| `Resources/Web/` | Public scan page, admin dashboard, and Cloudflare Worker |
| `Resources/publish.mjs`, `Publisher/` | Deployment script and pinned npm dependencies |
| `Resources/update-poster.js` | Image replacement in the web editor |
| `Tests/` | Regression tests |

### Feedback and license

Use [Issues](https://github.com/Lim3277777/LiveQR/issues) for questions and feature requests. Read the [contribution guide](CONTRIBUTING.md) and [code of conduct](CODE_OF_CONDUCT.md) before contributing. Report security concerns privately through the [security reporting process](SECURITY.md). Redact QR codes and account details from public screenshots.

LiveQR is an independent client released under the [Apache License 2.0](LICENSE). Its web component builds on [xxnuo/serverless-qrcode-hub](https://github.com/xxnuo/serverless-qrcode-hub). See [NOTICE](NOTICE) for changes and third-party credits.
