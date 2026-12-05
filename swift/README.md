# ChatGPT Swift

原生 macOS AppKit + WKWebView 的 ChatGPT 网页壳，把 ChatGPT Web 放进独立 macOS 桌面窗口，并保留独立 WebView 账号空间、macOS 12 兼容、网页优先的模型 / 工具体验、下载桥、诊断和隐私控制；当前发布渠道提供原生 Apple Silicon arm64 App，也用于和 Tauri/Rust 版并排对比。

OpenAI 已在 2026 年 7 月 9 日推出把 Chat、Work 和 Codex 合并到一起的新桌面 App，旧版 macOS App 保留为 ChatGPT Classic；官方公布的 macOS 要求现为 macOS 14+，而本项目当前发布渠道专注原生 Apple Silicon arm64，同时保留 macOS 12+ 的系统兼容目标。本项目不以替代官方 App 为目标，而是提供一个轻量、可审计、独立 profile、可在旧 macOS 上运行的 Web 端桌面壳。参考：[ChatGPT 发布说明](https://help.openai.com/en/articles/6825453-chatgpt-release-notes)、[macOS 系统要求](https://help.openai.com/en/articles/9395554-what-are-the-system-requirements-for-the-chatgpt-macos-app)。

## 特点

- 独立 bundle id：`local.chatgpt-web.swift`
- 独立 Cookie / WebsiteDataStore，与 Chrome、Tauri 版隔离
- 每个账号空间默认写入 ChatGPT 官方“拒绝非必要 Cookie”Consent 偏好，保留登录、安全和功能性 Cookie；关闭时只清理本 App 预置的四个 Consent Cookie，不触碰登录态或其他网站 Cookie
- 原生 `NSWindow`，窗口大小和位置由 macOS `setFrameAutosaveName` 记住
- 原生 Dock / App 图标 / 菜单 / 轻量工具栏，toolbar 自定义布局会保存
- `WKWebView` 加载 `https://chatgpt.com/`
- 默认 Profile 保持原生 WebKit 时区和稳定 WebsiteDataStore，不在启动后重建正在加载的页面；只有用户显式选择指纹预设时才为下一次新建 WebView 刷新出口时区
- 慢加载会收敛到 toolbar 状态；白屏、WebKit 渲染进程重启和加载失败才显示原生状态层，并尽量自动恢复
- Cloudflare 挑战期间暂停草稿、回答状态和页面辅助监听，保留挑战 Cookie 与页面自身脚本的稳定执行环境
- 本机输入草稿静默保存：按账号空间和会话保留最近输入到 `Application Support` 下的私有 `0600` JSON 文件（每空间保留最近 30 条 / 30 天自动清理，不污染偏好 plist），正常聊天不添加提示或改变输入框布局；收到回复、输入框变空或关闭保存开关都不会清除本机副本。在“编辑 → 恢复本页保存的草稿”主动恢复，不覆盖已有输入；仅主动清除时删除，支持撤销
- 官网「临时聊天」与 App 的无痕窗口均不使用本机草稿库。临时模式不会覆盖普通首页的草稿，也不会把普通草稿填入临时输入框。旧版保存的首页草稿无法区分来源，升级时会自动迁移到私有草稿文件。
- 官网登录保留 WebKit 原生 WebAuthn，不屏蔽通行密钥 API。本 App 未关联 OpenAI 的通行密钥域名，不能保证在内嵌页面使用通行密钥。可在「帮助 → 通行密钥与登录…」查看备用方式；浏览器与本 App 的登录状态独立。参见 [Apple 的 WKWebView 通行密钥要求](https://developer.apple.com/documentation/authenticationservices/supporting-passkeys) 和 [OpenAI 登录帮助](https://help.openai.com/en/articles/20001039-passkeys-to-secure-your-openai-account)。
- 原生页内查找栏：支持 `⌘F` 打开查找栏、`⌘G` / `⇧⌘G` 跳转上下匹配项、回车 / Shift+回车快速切换、`Esc` 关闭
- 可选后台完成通知：窗口不在前台时，检测到网页回复从生成中变为空闲后发送 macOS 通知；点击通知可直接切回窗口
- 可用 `⌘⌥N` 把 Apple Notes 列表中当前选中的第一条备忘录标题和完整正文插入 ChatGPT 输入框；不会自动发送
- 标准 `设置…` 窗口，采用 SF Symbols 侧栏集中展示通用、快速窗口、隐私、备忘录和更新与分发状态；支持开关左侧对话问题导航、一键打开系统通知设置与恢复默认首页
- 只读 `诊断…` 面板，可复制或导出默认脱敏的诊断包，包含 App/Profile/WebView/分发状态、启动耗时、非正常退出线索、最近崩溃报告、CPU/RSS/footprint 采样趋势和最近本 App 日志
- 支持 OAuth / 登录弹窗、新窗口和原生 JS alert/confirm/prompt 弹窗；第三方链接可选择 App 内或系统浏览器打开
- 支持清空本 App 的 WebView 网站数据，重置 cookie、登录态、缓存、localStorage、IndexedDB 和 Service Worker
- 下载中心：常规下载及图像下载统一显示数量、进度、大小、时间与完成/失败状态；保留最近 20 项，支持直接打开、在 Finder 中显示、复制路径、取消进行中任务及可恢复任务重试。默认不打开 Finder，可在设置中开启。无痕记录不落盘；右键图片菜单零延迟弹出并提供「下载图像 / 拷贝图像 / 拷贝图像地址」，兼容 Clash/Mihomo 等 Fake-IP 及系统代理
- 窗口尺寸与分屏：主窗口最低支持 `680×560`（适配 13/14 寸屏半屏分屏）；支持 `⌘H`、`⌥⌘H`、`⌥⌘T`、`⌃⌘F` 等标准 macOS 快捷键
- 可选快速窗口：默认关闭，可录制全局快捷键（自动拦截系统保留组合）并报告占用冲突；悬浮置顶且支持快捷键一键呼出/收起及 `Esc` 关闭，沿用当前账号空间
- 网络恢复：区分断网、域名解析、连接超时、HTTP 服务错误、Cloudflare 验证和 WebKit 进程恢复；联网后仅对失败的页面重试一次，不重发问题
- 数据加载恢复：识别异步出现的账户、模型、历史和项目错误；在当前窗口直接展示原网页收到的挑战 HTML，沿用同一账号的 Cookie、浏览器身份和响应安全策略，无需先点击 App 按钮；只有验证页实际收到过挑战，后续 API 的 401 才允许返回原页面重试，单独的无认证 401 不算验证成功；已验证接口在原页面恢复 2xx 后，才自动继续下一个尚未尝试的受阻接口，每类接口同一轮只尝试一次，无进展时停止；忽略旧请求迟到的结果，避免覆盖较新请求的恢复状态；所有受阻接口恢复 2xx 后才解除恢复状态；保留草稿、等待回答生成结束，并兼容验证脚本使用的 `about:blank` 和 `about:srcdoc` 子页面
- 工具栏账号空间切换器可自定义显示/隐藏；切换时保存各空间窗口和聊天页面位置，页面结构未改变时恢复滚动位置，用户开始操作后停止恢复
- 可选快速窗口：默认关闭，可录制全局快捷键并报告占用冲突；使用当前账号空间的小窗口直接聊天和插入备忘录。关闭窗口后释放 WebView
- 输入与回复流畅度：草稿读取避免强制布局；完成状态只跟踪相关控件，流式文字更新不再触发整页扫描；图片保存放到后台队列，下载进度合并更新
- ChatGPT / OpenAI 可信页面首次使用麦克风或摄像头仍由 macOS 原生授权；系统已授权后直接复用，不再反复弹网页授权
- 主窗口标题默认只显示 `ChatGPT Swift`；设置中可改为 Profile 名称（纯邮箱只保留 `@` 前部分）或完整邮箱
- 显式单实例锁：重复打开会激活已有窗口，不会堆多个进程
- `Info.plist` 已声明 Apple Events、麦克风、摄像头、下载目录权限说明

## 源码结构

- `main.swift`：共享运行支撑与 App 启动入口
- `AppDelegate.swift`：菜单、设置、profile 生命周期、诊断与通知编排
- `BrowserWindowController.swift`：WKWebView 窗口、导航、权限与下载桥
- `BrowserSupport.swift`：profile、指纹、隐私脚本与数据存储支撑
- `CompletionNotificationService.swift`、`DownloadStore.swift`、`NotesContextReader.swift`：可独立集成测试的原生能力边界

## 构建

```bash
./packaging/make-app.sh
```

输出：

```text
dist/ChatGPT Swift.zip
```

打包脚本会显式构建原生 `arm64` 主程序，验证最低系统版本为 macOS 12.0，并检查精确的 Sparkle 2.10.1 内嵌可执行文件为 arm64。当前发布不提供 Intel/Universal 产物。默认继续使用本机统一的 `ChatGPT Rust Local Code Signing` 自签名证书；签名身份可通过 `CHATGPT_SWIFT_CODESIGN_IDENTITY` 覆盖。

低层 App 仅在 DMG、安装或调试流程存活，并在退出时物理删除；`.build` 中的 Sparkle Helper 属于依赖组件，不单独删除，只通过构建根索引隔离。不要提交 `.build/`、`dist/`、`.app`、`.dmg` 或 cookie/session 导出文件。

## 生成 DMG

```bash
./packaging/make-dmg.sh
```

源码 / 工作流静态检查（本机需要 Homebrew 的 `actionlint` 与 `shellcheck`）：

```bash
./script/check-source.sh
```

输出：

```text
dist/ChatGPT Swift.dmg
```

## Developer ID / Notarization

本地构建会 codesign 并启用 hardened runtime。由于本地统一自签名证书没有 Apple Team ID，脚本会让 App 与嵌入的 Sparkle framework 使用同一证书签名，并仅附加 `com.apple.security.cs.disable-library-validation` 这一 Sparkle Library Validation 例外；`packaging/verify-app-bundle.sh` 只在本地/GitHub 自签路径允许它，Developer ID 路径会拒绝它。Developer ID 分发需要使用 Apple Developer 证书、timestamp 和 notarization：

```bash
CHATGPT_SWIFT_CODESIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" \
CHATGPT_SWIFT_CODESIGN_TIMESTAMP=1 \
./packaging/make-dmg.sh

APPLE_ID="you@example.com" \
APPLE_TEAM_ID="TEAMID" \
APPLE_APP_SPECIFIC_PASSWORD="xxxx-xxxx-xxxx-xxxx" \
./packaging/notarize-dmg.sh
```

也可以先把 notarization 凭据存到 Keychain profile，再执行：

```bash
CHATGPT_SWIFT_NOTARY_PROFILE="chatgpt-swift-notary" ./packaging/notarize-dmg.sh
```

脚本会执行 `notarytool submit --wait`、`stapler staple`、`stapler validate` 和 `spctl --assess`。没有真实 Developer ID 证书和 Apple 凭据时，不会声称已完成 notarization。

## 更新 / Sparkle

App 菜单里的 `检查更新…` 优先使用 Sparkle；未配置 Sparkle 时回退到 GitHub Releases 并可打开发行页。本地默认构建不会启用自动安装更新，避免没有 feed/key 的开发构建进入半配置状态。

生成 Sparkle EdDSA 公钥：

```bash
./packaging/generate-sparkle-keys.sh
```

默认 Keychain account 是 `chatgpt-swift`；如需换名，两个脚本都使用同一个环境变量：

```bash
CHATGPT_SWIFT_SPARKLE_KEY_ACCOUNT="your-account" ./packaging/generate-sparkle-keys.sh
```

用 HTTPS appcast feed 和公钥打包（仅 Developer ID/同机验证路径；本地自签名不作为跨设备自动更新信任根）：

```bash
CHATGPT_SWIFT_SPARKLE_FEED_URL="https://example.com/appcast.xml" \
CHATGPT_SWIFT_SPARKLE_PUBLIC_ED_KEY="YOUR_PUBLIC_EDDSA_KEY" \
./packaging/make-dmg.sh
```

从已验收的 DMG 生成带 EdDSA 签名的 appcast（必须提供私钥文件或环境变量；生成失败时保留旧 appcast/DMG）：

```bash
CHATGPT_SWIFT_SPARKLE_ED_KEY_FILE="/secure/path/sparkle-ed25519-private-key" \
CHATGPT_SWIFT_SPARKLE_DOWNLOAD_URL_PREFIX="https://example.com/releases/" \
./packaging/make-sparkle-appcast.sh
```

Sparkle 自动更新需要 HTTPS 托管 `appcast.xml` 和 DMG、Sparkle EdDSA 私钥在 Keychain 或 CI secret 中可用。公开 CI 自动更新还必须使用稳定、受系统信任的 Developer ID 签名；workflow 会拒绝 `distribution=github` 与 `enable_sparkle=true` 的组合。统一本地自签名继续适合本机安装和手动 GitHub Release，不作为跨设备自动更新信任根。私钥不要提交到仓库。

## GitHub Release CI

仓库提供手动触发的 GitHub Actions workflow：`.github/workflows/swift-macos-release.yml`。它会：

- 在固定的 macOS 15 arm64 runner 上使用 Xcode 16.4 构建发布；当前渠道只验收和发布原生 arm64，不生成或发布 Intel/Universal 资产
- 校验 `v<major>.<minor>.<patch>` tag，并把 tag 版本和 GitHub run id 写入实际 App 的 `CFBundleShortVersionString` / `CFBundleVersion`
- 在打包前运行 `swift test` 和真实 App 启动/render smoke；任一失败都会停止发布
- 新 release tag 固定指向本次 `GITHUB_SHA`；只允许同一提交重跑 draft，已发布 release 不会被静默覆盖
- 默认用本地自签名构建 GitHub Release DMG，不需要 Apple Developer 账号
- CI 会验收 DMG 内 App 的 `arm64`、macOS 12.0 deployment target 及完整 codesign；本机 `make-app.sh` 另行生成并验收 ZIP，安装脚本验收替换、回滚、启动和 Spotlight/LaunchServices 唯一性
- arm64 App 声明 `LSRequiresNativeExecution=true` 并选择 `arm64`；Intel/Universal 不属于当前发布渠道
- CI 自签名使用 runner 临时钥匙串，并在构建成功或失败后恢复原用户钥匙串搜索列表，避免本地模拟 CI 污染后续签名
- 如果选择 `distribution=developer-id`，才导入 Developer ID Application `.p12`、notarize 并 staple DMG
- 如果开启 `enable_sparkle=true`，必须同时选择 `distribution=developer-id`，才构建带 Sparkle feed/key 的 DMG，并生成带 EdDSA 签名的 `appcast.xml`
- 上传 `ChatGPT Swift.dmg` 到指定 GitHub Release；开启 Sparkle 时额外上传 `appcast.xml`

默认 GitHub-only 分发不需要配置额外 secrets；它会上传自签名 DMG，用户首次打开时可能遇到 macOS Gatekeeper 提示，需要右键打开或手动允许。

如果选择 `distribution=developer-id`，需要配置这些 GitHub Secrets：

```text
CHATGPT_SWIFT_CERTIFICATE_P12_BASE64
CHATGPT_SWIFT_CERTIFICATE_PASSWORD
APPLE_ID
APPLE_TEAM_ID
APPLE_APP_SPECIFIC_PASSWORD
```

如果开启 `enable_sparkle=true`，还需要配置这些 GitHub Secrets：

```text
CHATGPT_SWIFT_SPARKLE_PUBLIC_ED_KEY
CHATGPT_SWIFT_SPARKLE_ED_PRIVATE_KEY
```

检查 GitHub-only 默认分发是否可运行：

```bash
./packaging/check-release-readiness.sh --github-secrets GravityPoet/chatgpt-web-desktop
```

检查 Developer ID + Sparkle 完整分发所需 secrets：

```bash
./packaging/check-release-readiness.sh \
  --github-secrets GravityPoet/chatgpt-web-desktop \
  --distribution developer-id \
  --sparkle on
```

如果本机已经有 Developer ID `.p12`、Sparkle EdDSA key 和 Apple notarization 凭据，并且你确实要做 notarized/Sparkle 分发，可以用脚本写入 GitHub Secrets：

```bash
./packaging/configure-release-credentials.sh \
  --repo GravityPoet/chatgpt-web-desktop \
  --certificate-p12 "/path/to/developer-id.p12" \
  --certificate-password "p12-password" \
  --sparkle-public-ed-key "sparkle-public-key" \
  --sparkle-private-ed-key "sparkle-private-key" \
  --apple-id "you@example.com" \
  --apple-team-id "TEAMID" \
  --apple-app-specific-password "xxxx-xxxx-xxxx-xxxx"
```

脚本通过 `gh secret set` 写入 GitHub，不会把 secret 值打印到终端；它适合在你自己的本机执行，不要在共享机器上用命令行参数传私钥。不要把 `.p12` 或 Sparkle 私钥提交到仓库。

开启 Sparkle 时推荐的 `feed_url` 是固定入口：

```text
https://github.com/GravityPoet/chatgpt-web-desktop/releases/latest/download/appcast.xml
```

发布某个 tag 时，workflow 会把 appcast 内的下载地址指向该 tag 的 release asset，例如 `https://github.com/GravityPoet/chatgpt-web-desktop/releases/download/v0.1.2/`。
如果只想先检查产物，可以用 draft release；要让 Sparkle 客户端真正通过 `latest/download/appcast.xml` 自动发现更新，release 必须发布为非 draft。

## 安装到 Applications

```bash
./packaging/install-local-app.sh
```

该脚本使用 ZIP 回滚、原子替换和唯一性验收；完成后只允许 `/Applications/ChatGPT Swift.app` 作为产品 App。

**升级与 WebCrypto 钥匙串：** 默认从已安装 App 的签名选择证书。对于现有自签名安装，原证书不可用时停止构建，不会为升级另建证书。对于 Developer ID 安装，候选必须属于原团队并满足旧 App 的签名要求，否则在退出或替换旧 App 前停止。自签名构建即使沿用同一张证书，代码签名哈希发生变化后，macOS 仍可能重新询问。首次从自签名转到 Developer ID 也可能需要系统授权。

若本次不能接受签名变化引起的再次授权，请用 `CHATGPT_SWIFT_REQUIRE_KEYCHAIN_CONTINUITY=1 ./packaging/install-local-app.sh`。它不查询钥匙串条目，也不迁移网站数据：遇到无法确认授权可延续的签名变化时，保留旧版而不是尝试替换。它不解锁钥匙串，也不保证其他原因引起的系统提示消失。

**本机保护适用于每个账号空间。** 在 macOS 15+、有安全隔区的 Mac 上，直接用「文件 → 账号空间 → 新建账号空间…」。新建、克隆、导入都会生成独立的设备密钥和 WebKit 数据仓库。克隆默认不复制 Cookie；导入只复制配置，不导入登录态或密钥。每个空间都可以单独设为启动默认。升级会沿用之前的「本机保护空间」，不会让已在其中登录的用户为迁移再登录一次（网站自身的会话过期除外）。

旧的未保护空间不再用于浏览，不会自动改钥或删除。要释放它们的数据，在「文件 → 账号空间 → 清理已停用的旧空间…」核对数量后确认；它只处理旧配置中登记的空间，包括旧内置仓库，不清理新保护空间、未登记的目录、下载文件、云端聊天或钥匙串。此操作不能撤销。回退到旧版本时不要用旧版的“清理遗留数据”功能清理新版创建的空间。

新空间中的网页密钥仍然加密。WebKit 在加载网页前取得由这台 Mac 的安全隔区派生的包装密钥，不再向登录钥匙串索取原 WebCrypto 主密钥。本功能使用 WebKit 的非公开数据仓库委托；系统不支持或设备密钥不可用时，不加载该空间的网页，也不换钥重试。设备密封的凭据不能移到另一台 Mac，导出空间配置不包含凭据。它不绕过网站登录、通行密钥、触控 ID 或其他 macOS 授权。

## 原生聊天架构边界

当前主聊天 UI 仍是 `chatgpt.com` 的整页 `WKWebView`。原生消息列表、原生 token streaming、原生 composer、代码块/表格/数学公式组件可以做，但不能可靠复用 `chatgpt.com` 私有 DOM；需要改成 OpenAI API 或自有中间层驱动的原生聊天栈，再实现会话存储、虚拟列表、异步 Markdown 渲染和组件化富文本。

Route A 当前策略：不新增第二个聊天界面，不替换主聊天区；只在现有 WebView 壳层上补窗口、状态、恢复、设置、诊断和少量 macOS 原生集成。

官方参考：
- [ChatGPT macOS app release notes](https://help.openai.com/en/articles/9703738-chatgpt-macos-app-release-notes)
- [Work with Apps on macOS](https://help.openai.com/en/articles/10119604-work-with-apps-on-macos)
- [Downloading the ChatGPT macOS app](https://help.openai.com/en/articles/9275200-downloading-the-chatgpt-macos-app)
