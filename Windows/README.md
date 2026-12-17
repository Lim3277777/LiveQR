# LiveQR for Windows

[简体中文](#简体中文) · [English](#english)

## 简体中文

1. 下载 [Windows x64 版](https://github.com/Lim3277777/LiveQR/releases/latest)，解压，双击 `LiveQR.exe`。已包含 .NET 运行时。该程序未签名。
2. 按 **Ctrl+N**，输入名称。选择二维码截图、粘贴截图或链接，也可以直接输入 HTTP 或 HTTPS 网址。点「保存草稿」。
3. 点「连接已有服务」，输入你的 LiveQR 服务 HTTPS 网址和管理密码。点「发布二维码」，核对服务域名后确认。只要登录同一个服务，就能看到 Mac 已发布的二维码。
4. 点「保存固定二维码」导出 PNG。要换内容时，选中已发布的记录，点「编辑页面二维码」，确认新链接后更新。用「核对页面二维码」检查线上结果。删除已发布的记录会让原固定二维码失效。

草稿和偏好保存在 `%LOCALAPPDATA%\LiveQR`，草稿中的网址以明文存储。登录密码不会写入磁盘，关闭应用后需重新连接。请仅连接你信任的服务。支持具有版本检查功能的 LiveQR 服务。首次部署和草料管理请使用 macOS 版。

## English

1. Download the [Windows x64 build](https://github.com/Lim3277777/LiveQR/releases/latest), extract the archive, and open `LiveQR.exe`. It includes .NET and is unsigned.
2. Press **Ctrl+N**. Name the code, choose a screenshot, paste an image or link, or type an HTTP or HTTPS URL. Click **Save Draft**.
3. Choose **Connect to a service**. Enter the HTTPS address and admin password of your own LiveQR deployment. Select the draft, click **Publish Code**, and confirm the host. Connect to the same service to access codes you published on a Mac.
4. Click **Save Fixed QR Code** to export a PNG. Later, use **Edit QR Code on Page**, then **Verify QR Code on Page**. Deleting a published code breaks the shared link.

Drafts and settings are stored in `%LOCALAPPDATA%\LiveQR`. Draft URLs are stored in plain text. The password stays in memory for the current session. Connect only to a trusted LiveQR deployment with conditional updates enabled. Initial Cloudflare deployment and the second hosting provider require the Mac app.

### Build and test

From this directory with .NET 10 SDK and Node.js 24, run the following commands. The integration test starts the repository’s Worker with a disposable SQLite database on loopback. The UI test renders seven locales with generated data.

```sh
dotnet run --project Tests/Checks.csproj -c Release
dotnet run --project Tests/Checks.csproj -c Release --no-build -- --ui
dotnet publish LiveQR.csproj -c Release -r win-x64 --self-contained true -p:PublishSingleFile=true -p:IncludeNativeLibrariesForSelfExtract=true -o artifacts
```

Distribute the executable together with `Notices/`. The Mac and Windows clients share the service protocol and translation resources. The Windows desktop layer uses [Avalonia](https://github.com/AvaloniaUI/Avalonia) and [ZXing.Net](https://github.com/micjahn/ZXing.Net).
