<h2 align="center">🌐 <a href="./README.md">English Version — Read in English</a></h2>

<div align="center">

<h1>ChatGPT Web Desktop</h1>

<p>
  <strong>仅 ~2 MB 的原生 macOS ChatGPT 网页桌面端 — 完整保留网页端模型与思考控制，独立账号隔离，彻底告别 150 MB+ Electron 壳与标签页混乱。</strong><br>
  <em>基于原生 Swift（AppKit + WKWebView）构建，专为 Apple Silicon（<code>arm64</code>，macOS 12.0+）打造。</em>
</p>

<p>
  <a href="https://github.com/GravityPoet/chatgpt-web-desktop/releases/latest"><img src="https://img.shields.io/github/v/release/GravityPoet/chatgpt-web-desktop?label=%E6%9C%80%E6%96%B0%E7%89%88%E6%9C%AC&color=007AFF" alt="最新版本"></a>
  <a href="https://github.com/GravityPoet/chatgpt-web-desktop/releases/latest"><img src="https://img.shields.io/badge/macOS-12.0%2B%20arm64-34C759" alt="macOS 12.0+ arm64"></a>
  <a href="./LICENSE"><img src="https://img.shields.io/github/license/GravityPoet/chatgpt-web-desktop?label=%E5%BC%80%E6%BA%90%E5%8D%8F%E8%AE%AE&color=0A84FF" alt="开源协议: MIT"></a>
</p>

<p>
  <a href="https://github.com/GravityPoet/chatgpt-web-desktop/releases/latest/download/ChatGPT.Swift.dmg">
    <img src="https://img.shields.io/badge/%E7%AB%8B%E5%8D%B3%E4%B8%8B%E8%BD%BD-ChatGPT.Swift.dmg%20(~2%20MB)-007AFF?style=for-the-badge&logo=apple&logoColor=white" alt="立即下载 ChatGPT.Swift.dmg (~2 MB)">
  </a>
</p>

<p>
  <a href="#60-秒极简上手">60 秒极简上手</a> ·
  <a href="#同仓库三条实现路线对比">三条实现路线对比</a> ·
  <a href="#开源许可团队定制与商业合作">团队定制与商业支持</a>
</p>

</div>

```mermaid
flowchart LR
    U["你的 Mac（Apple Silicon · macOS 12+）"] --> A["ChatGPT Web Desktop（~2 MB 原生 Swift）"]
    A --> W["直连网页端完整控制（模型 · 语音 · 思考设置）"]
    A --> P["原生 macOS 效率集成（备忘录 ⌘⌥N · 快速窗口 · 后台通知 · 下载中心）"]
    A --> S["独立隐私边界（独立 WebKit 存储 · 默认拒追踪 · 零中转服务器）"]
```

---

## 为什么做它：别再在 40 个标签页与臃肿客户端之间二选一

在浏览器里用 ChatGPT，写到一半的复杂对话动辄淹没在几十个标签页里，Cookie 和日常浏览混在一起，刷新一下刚写好的长 Prompt 就没了，跑深度思考还得反复切回来盯进度；换成常见 Electron 桌面壳，动辄占掉 150 MB+ 体积与大量内存；而官方桌面 App 不仅锁死了 macOS 14+，展示的模型与思考控制项也常常与网页端不同步。

**ChatGPT Web Desktop** 用一个仅 **~2.0 MB** 的原生 Swift 窗口承载 `chatgpt.com` — 不动网页端任何模型、语音与思考控制，同时把浏览器标签页缺掉的 macOS 桌面效率与账号隔离一次性补齐。

> **诚实边界：** 本应用只保留 ChatGPT Web 当前公开可见的控制项，不内置任何客户端路由器；请求离开本机后，OpenAI 服务端的路由、限额与处理策略不由本应用保证。

| 对比维度 | ChatGPT Web Desktop（Swift） | 浏览器标签页 | 官方 App / Electron 壳 |
|---|---|---|---|
| **体积与内核** | **~2.0 MB DMG**（原生 Swift + AppKit + WKWebView） | 寄生在多标签浏览器进程中 | Electron 动辄 150 MB+ / 官方 App 限 macOS 14+ |
| **模型与思考控制** | **直用网页端完整控制**，独立窗口不迷路 | 网页控制全，但淹没在海量标签页 | 可见控制项可能与网页端不同 |
| **系统兼容门槛** | **macOS 12.0+ Apple Silicon（`arm64`）** | 依赖浏览器版本 | 官方 App 要求 macOS 14+ Sonoma |
| **账号与 Cookie 隔离** | **独立 WebKit 数据空间**（macOS 14+ 多账号隔离；macOS 15+ 安全隔区保护空间†） | 与日常网页混用 Cookie 与追踪 | 单账号或与系统高度耦合 |
| **原生桌面效率** | **Apple Notes 导入（`⌘⌥N`）**、**对话问题导航**、**后台完成通知**、**快速窗口**、**页内查找（`⌘F`）**† | 手动复制粘贴、来回切页盯进度 | 缺少备忘录联动与长对话索引 |
| **下载与草稿保护** | **下载中心** + 即时图片右键菜单（兼容代理 / Fake-IP）+ 本机草稿恢复† | 普通下载；意外刷新丢长草稿 | WebView 下 `blob:`/`data:` 下载常失败 |

*带 † 标注的增强特性（原生页内查找栏 `⌘F`、macOS 15+ 安全隔区设备保护空间、`0600` 私有草稿文件且排除临时聊天）已合并至 `main` 分支（`v0.2.12`），可直接源码构建体验，并将在下个 DMG 版本发布；当前可下载的 `v0.2.11` DMG 已包含 ~2 MB 原生壳、备忘录联动、快速窗口、问题导航、下载中心、macOS 14+ 多账号隔离与后台完成通知。*

**什么时候不适合选它：**
- 你目前需要 **Intel Mac（`x86_64`）** 或 **开箱即用的 Windows / Linux 安装包**（当前公开发布渠道仅含 Apple Silicon `arm64` macOS；Tauri 的 Windows/Linux 路径尚未完成目标环境验收）。
- 你的团队要求 **开箱即用、经 Apple 公证且零 Gatekeeper 弹窗** 的安装包，且不打算自己签名打包（GitHub 公开 DMG 为自签名；需要公证与自动更新部署可看下方 [团队定制与商业支持](#开源许可团队定制与商业合作)）。

---

## 三个决定下载的核心卖点

1. **深度写代码、推公式、做研究全程不跳戏。**
   把 ChatGPT Web 完整的模型、语音和思考控制固定在独立 Dock 图标里：最低支持 `680×560` 半屏分屏贴靠编辑器，长对话自带左侧 **问题导航栏** 一键回跳，回答在后台跑完立刻弹出 **原生 macOS 通知** 点击直达，还支持可选全局快捷键呼出悬浮 **快速窗口**（`⇧⌘空格`，`Esc` 秒收）。
2. **上下文一键进、文件图片稳稳出，顺手到像系统自带。**
   按下 **`⌘⌥N`** 直接提取 **Apple Notes 备忘录** 当前选中项的标题与完整正文，带清晰边界填入输入框（绝不误发）。内置 **下载中心** 统一管理常规文件与图片下载（支持打开、Finder 定位、取消、重试），右键图片菜单零延迟弹出，在 Clash/Mihomo 等 Fake-IP 与系统代理环境下同样稳定可用。
3. **独立隐私边界，代码全开源可审计。**
   登录态与 Safari、Chrome 完全隔离在独立 `WKWebsiteDataStore` 中，自动设置 OpenAI 官方偏好拒绝非必要追踪 Cookie，默认只直连 `chatgpt.com`，**不经过任何第三方中转或统计服务器**。`main`（`v0.2.12`）进一步将未发送草稿隔离存放在 `0600` 私有文件中（临时聊天与无痕窗口绝不落盘），并在 macOS 15+ 提供安全隔区保护空间。

---

## 60 秒极简上手

> **前置要求：** Apple Silicon（`arm64`）Mac、macOS 12.0+（多账号隔离需 macOS 14+，安全隔区保护空间需 macOS 15+ 且位于 `main`），以及有效的 ChatGPT 账号。

### 方式一：直接下载 ~2 MB DMG（最快，3 步搞定）

1. 下载最新版 **[ChatGPT.Swift.dmg](https://github.com/GravityPoet/chatgpt-web-desktop/releases/latest/download/ChatGPT.Swift.dmg)**（约 2.0 MB），也可前往 [Releases 发布页](https://github.com/GravityPoet/chatgpt-web-desktop/releases) 核对校验码与版本说明。
2. 打开 DMG，将 **ChatGPT Swift** 拖入 **应用程序（Applications）** 文件夹。
3. 启动 **ChatGPT Swift** 并登录你的 OpenAI 账号即可开始使用。

**首次打开提示处理：** GitHub 公开包采用自签名、未经 Apple 公证。如 macOS 提示“无法验证开发者”，前往 **系统设置 → 隐私与安全性** 点击 **仍要打开** 即可。

### 方式二：从源码一键安装最新 `main`（`v0.2.12` 预览）

需本机已安装 Apple Silicon macOS 的 Xcode Command Line Tools / Swift 5.9+ 工具链：

```bash
git clone https://github.com/GravityPoet/chatgpt-web-desktop.git
cd chatgpt-web-desktop/swift
./packaging/install-local-app.sh
```

安装与唯一性校验通过后，终端会输出：

```text
INSTALLED_APP=/Applications/ChatGPT Swift.app
```

*（如覆盖已有本地安装，还会同时输出自动生成的回滚备份路径 `BACKUP_ZIP=...`。如果只想打包不安装，运行 `./packaging/make-app.sh` 即可在 `dist/ChatGPT Swift.zip` 生成归档。）*

---

## 谁最适合用它

- **工程师与重度研究者** — 在 IDE 旁边分出 680pt 窄窗跑长推理，切走写代码等系统完成通知响了再切回，配合左侧问题导航秒翻几十轮长对话。
- **macOS 12 / 13 的 Apple Silicon 用户** — 不用被迫升级系统，也不用忍受 150 MB+ Electron 壳，直接获得轻快顺手的原生桌面端。
- **多账号与重隐私的进阶用户** — 用独立账号空间彻底切开工作与个人会话（`swift/` 原生多空间，或使用 [`cloak/`](./cloak/README.md) 独立指纹种子与按账号代理），绝不污染主力浏览器。

---

## 同仓库三条实现路线对比

| 路线 | 技术栈 | 适用场景 | 当前交付状态 |
|---|---|---|---|
| **[`swift/`](./swift/README.md)** *（主力推荐）* | Swift + AppKit + WKWebView | Apple Silicon macOS 12+ 日常主力（~2.0 MB） | 已发 DMG（`v0.2.11`）+ 源码构建（`main` 为 `v0.2.12`） |
| **[`tauri/`](./tauri/README.md)** | Rust + Tauri v2 | Rust 桌面替代方案（macOS 14+ 已打包；Win/Linux 实验阶段） | 已发 macOS `arm64` DMG（[`chatgpt-rust-v0.2.2`](https://github.com/GravityPoet/chatgpt-web-desktop/releases/tag/chatgpt-rust-v0.2.2)，约 4.5 MB） |
| **[`cloak/`](./cloak/README.md)** | Rust + CloakBrowser 魔改 Chromium | 多账号隔离（独立指纹种子、按出口 IP 对齐时区、分账号代理） | 源码与本机 macOS 启动器（Cargo 清单标为 `UNLICENSED`） |

---

## 开源许可、团队定制与商业合作

- **核心开源（MIT）：** 遵循 [MIT 协议](./LICENSE) 免费下载、审计、源码构建与使用。*（子目录说明：`cloak/` 为实验性多账号编排子工作区，当前 `cloak/Cargo.toml` 标注为 `UNLICENSED`，且依赖第三方 CloakBrowser 二进制。）*
- **需要 Apple Developer ID 公证版、Sparkle 自动更新或团队私有部署？**
  本仓库已内置完整的 **Developer ID 签名公证**（`notarize-dmg.sh`）与 **Sparkle EdDSA 自动更新**（`make-sparkle-appcast.sh`）流水线。如果你或团队需要零弹窗公证分发包、私有更新源、定制 macOS 集成或优先技术支持：
  - 欢迎通过 **[GitHub Issues](https://github.com/GravityPoet/chatgpt-web-desktop/issues/new)** 提交需求，或访问作者主页 **[@GravityPoet](https://github.com/GravityPoet)** 联系沟通。
- **免责声明：** 本项目为独立开源项目，不隶属于 OpenAI，亦未获其认可、背书或赞助。ChatGPT、OpenAI 及相关标识归 OpenAI 所有。

---

## 进阶参考

<details>
<summary>⌨️ 完整快捷键与原生操控一览</summary>

| 快捷键 | 功能 |
|---|---|
| `⌘⌥N` | 一键导入当前选中的 Apple Notes 备忘录标题与正文（绝不自动发送） |
| `⌘F` / `⌘G` / `⇧⌘G` | 原生页内查找栏：查找、下一个、上一个（`Esc` 关闭；`main` / `v0.2.12`） |
| `⇧⌘空格` | 呼出/收起可选悬浮快速窗口（`Esc` 收起；可在设置中开关与重录） |
| `⌘⌥I` | 快速聚焦 ChatGPT 输入框 |
| `⇧⌘N` | 新建无痕窗口（草稿与下载记录均不落盘） |
| `⌘L` / `⌘[` / `⌘]` / `⇧⌘H` / `⌘R` | 前往网址、后退、前进、回到主页、重新加载 |
| `⌘⌥O` / `⇧⌘C` | 在系统默认浏览器打开当前页 / 复制当前页链接 |
| `⌘=` / `⌘-` / `⌘0` | 放大、缩小、恢复实际大小 |
| `⌥⌘T` / `⌃⌘F` / `⌘,` | 显示/隐藏工具栏、进入全屏、打开设置 |

</details>

<details>
<summary>🔒 网络路径、隐私边界与诊断包说明</summary>

- **默认直连零中转：** 默认仅连接 `chatgpt.com` 与 OpenAI 官方域名，项目不运营任何统计分析、遥测或代理中转服务器。
- **可选请求完全透明：** 仅当你主动启用自定义指纹预设时，才会请求 `ipwho.is` / `ipinfo.io` 对齐时区；仅在 Cloudflare 挑战排查时采样 `chatgpt.com/cdn-cgi/trace`。
- **Cookie 与通行密钥：** 默认写入 OpenAI 官方偏好以拒绝非必要追踪 Cookie 并保留登录态。完整保留 WebKit 原生 WebAuthn（因本应用未关联 OpenAI 域名的 Associated Domains，无法保证内嵌页面一定可用通行密钥，可在「帮助 → 通行密钥与登录…」查看备用登录指引）。
- **脱敏诊断面板：** 内置只读「诊断…」窗口，可一键复制或导出默认脱敏的诊断包（启动耗时、崩溃线索、内存/CPU 趋势与近期日志），方便快速排障。

</details>

<details>
<summary>📦 校验码核验、Developer ID 公证与发版文档</summary>

下载后可用对应 `.sha256` 文件一行核验完整性：

```bash
shasum -a 256 -c ChatGPT.Swift.dmg.sha256
```

更多源码结构、Developer ID 公证（`notarize-dmg.sh`）、Sparkle EdDSA 自动更新及完整发版验收流程见：
- [`swift/README.md`](./swift/README.md) — Swift 架构、签名、Sparkle 与安全隔区保护空间详解
- [`docs/RELEASE_SOP.md`](./docs/RELEASE_SOP.md) — 端到端发版验收与回滚 SOP
- [`tauri/README.md`](./tauri/README.md) 与 [`cloak/README.md`](./cloak/README.md) — 另两条实现路线说明

</details>

---

<div align="center">

**用一个干净的 ~2 MB 原生 Mac 应用，把 ChatGPT 网页工作流牢牢握在手边。**

<a href="https://github.com/GravityPoet/chatgpt-web-desktop/releases/latest/download/ChatGPT.Swift.dmg">
  <img src="https://img.shields.io/badge/%E7%AB%8B%E5%8D%B3%E4%B8%8B%E8%BD%BD-ChatGPT.Swift.dmg%20(~2%20MB)-007AFF?style=for-the-badge&logo=apple&logoColor=white" alt="立即下载 ChatGPT.Swift.dmg (~2 MB)">
</a>

</div>
