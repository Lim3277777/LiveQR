# 首次发布到 GitHub

1. 在根目录运行 `./build.sh`。打开生成的 App，用测试二维码验证要发布的功能。
2. 运行 `git status --short` 和 `git diff --cached --stat` 核对将提交的内容。二维码图片、账号导出和登录凭据应保存在项目目录之外。
3. 检查本机提交身份。若希望隐藏私人邮箱，先到 GitHub 邮箱设置查看自己的 noreply 地址，再设置本仓库的 Git 邮箱。
4. 核对 `LICENSE`、`NOTICE` 和 `licenses/`，提交本地文件。新建空的 GitHub 仓库，选择想要的可见性，再按该仓库页面的提示关联远程并推送 `main`。
5. 在 GitHub 检查 README、Issues 模板和 Actions 结果，在仓库设置中启用私下漏洞报告。确认后可以打版本标签，并在 Releases 写版本说明。

[GitHub 开源指南](https://opensource.guide/zh-hans/starting-a-project/) · [上传本地仓库](https://docs.github.com/en/migrations/importing-source-code/using-the-command-line-to-import-source-code/adding-locally-hosted-code-to-github) · [私下漏洞报告](https://docs.github.com/en/code-security/security-advisories/working-with-repository-security-advisories/configuring-private-vulnerability-reporting-for-a-repository)
