<h2 align="center">🌐 <a href="./README.md">Switch to the English version</a></h2>

# ChatGPT Web Desktop

<p align="center">
  <strong>在 ~2 MB 原生桌面 App 中直接使用 ChatGPT Web 可见的模型、语音与思考设置。</strong><br>
  <em>把网页端模型选择器和思考控制保留在复杂代码与深度研究工作流中 — 封装在轻量、隐私隔离的原生 Apple Silicon macOS 窗口中（macOS 12+ arm64）。</em>
</p>

<p align="center">
  <a href="https://github.com/GravityPoet/chatgpt-web-desktop/releases/latest"><img src="https://img.shields.io/github/v/release/GravityPoet/chatgpt-web-desktop?label=%E6%9C%80%E6%96%B0%E7%89%88%E6%9C%AC&color=007AFF" alt="最新版本"></a>
  <a href="https://github.com/GravityPoet/chatgpt-web-desktop/releases/latest"><img src="https://img.shields.io/badge/macOS-12.0%2B%20arm64-34C759" alt="macOS 12+ arm64"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/%E5%BC%80%E6%BA%90%E5%8D%8F%E8%AE%AE-MIT-blue.svg" alt="开源协议: MIT"></a>
</p>

<p align="center">
  <a href="https://github.com/GravityPoet/chatgpt-web-desktop/releases/latest/download/ChatGPT.Swift.dmg">
    <img src="https://img.shields.io/badge/%E7%AB%8B%E5%8D%B3%E4%B8%8B%E8%BD%BD-ChatGPT.Swift.dmg%20(~2MB)-007AFF?style=for-the-badge&logo=apple&logoColor=white" alt="下载 ChatGPT Swift DMG">
  </a>
</p>

---

## 核心痛点：把网页工作流留在手边

在面对复杂代码重构、系统架构设计、算法推导或深度研究时，**网页端可见的模型、语音与思考控制很重要**。不同客户端展示的功能与更新节奏往往不同；本项目把 ChatGPT Web 的网页工作流放进专注的原生窗口，而不是另加一套路由器。

**请求离开设备后，服务端的路由、额度和处理限制不由本项目保证。** 本项目只保留 ChatGPT Web 当前公开的可见控制。

## 痛点对比（Before vs. After）

| 体验维度 | 官方桌面 App / 浏览器标签页 | ChatGPT Web Desktop |
|---|---|---|
| **模型、语音与思考控制** | 官方客户端展示的可见控制项可能不同 | **直接使用网页控制**：保留 ChatGPT Web 当前公开的模型选择器、语音与思考设置 |
| **系统兼容门槛** | 官方 App 要求 macOS 14+ Sonoma | **Apple Silicon (`arm64`) 原生支持 macOS 12.0+**（多账号隔离需 macOS 14+；安全隔区保护空间需 macOS 15+） |
| **安装包与体积** | 常见 Electron 封装动辄 150 MB+ | **~2 MB DMG**（Swift + AppKit + WKWebView 原生 arm64） |
| **工作流专注度** | 淹没在 50+ 浏览器标签页中 | **独立 Dock 图标**、支持 680pt 半屏分屏、记忆窗口位置、单实例锁 |
| **原生桌面效率** | 缺少内嵌查找栏或悬浮切换 | **页内查找栏（`⌘F` / `⌘G`）**、悬浮 **快速窗口（`⇧⌘空格`，`Esc` 收起）**、**左侧对话问题导航** |
| **上下文快速输入** | 从备忘录手动复制粘贴文本 | **一键读取 Apple Notes 备忘录**（快捷键 `⌘⌥N`） |
| **长回答进度感知** | 必须频繁切回标签页查看是否生成完毕 | **后台完成通知**：AI 生成完毕后发送 macOS 通知，点击通知直接回到窗口 |
| **Cookie 与隐私** | 与主浏览器混用 Cookie，容易被追踪 | **按空间隔离 WebView 数据**，默认拒绝非必要追踪 Cookie，草稿存入 `0600` 私有文件 |
| **文件与图片下载** | `blob:`/`data:` 链接与 Fake-IP 代理下容易失败 | **下载中心**（支持打开、定位、取消、重试）+ 即时图片右键菜单（兼容代理 / Fake-IP） |
| **未发送草稿保护** | 意外刷新或进程崩溃丢失刚写好的长 Prompt | **按会话私有草稿恢复**（30 条 LRU / 30 天自动清理，临时聊天与无痕窗口不落盘） |

## 核心特性

### 1. 把网页端控制留在手边
使用 ChatGPT Web 当前公开的模型选择器、语音和思考设置；本壳不会额外替换或隐藏网页端控制项，也不会自行进行模型路由。请求离开应用后，服务端的路由、额度和限制不由本项目保证。

### 2. ~2 MB 轻量 Apple Silicon 原生桌面
基于 AppKit + WKWebView 构建，纯 Apple Silicon `arm64` 原生产物，体积约 2 MB，内嵌 Sparkle `2.10.1`。支持最低 680pt 宽度的半屏分屏、完整 macOS 标准菜单与快捷键（`⌘F`、`⌘H`、`⌥⌘H`、`⌥⌘T`、`⌃⌘F`、`⌘,`）以及原生 JS 对话框。

### 3. 深度融入 macOS 工作流的原生集成
- **Apple Notes 一键导入（`⌘⌥N`）**：一键提取备忘录列表中当前选中项的标题与正文，带不可信资料边界包装填入 ChatGPT 输入框（绝不自动发送）。
- **页内原生查找栏（`⌘F` / `⌘G` / `⇧⌘G`）**：支持实时高亮查找、回车 / Shift+回车前后跳转以及 Esc 关闭。
- **悬浮快速窗口（`⇧⌘空格`）**：可选全局快捷键，再次按下即可一键呼出/收起悬浮输入窗口，按 `Esc` 也可快速收起。
- **左侧对话问题导航**：长对话左侧自动显示问题索引，悬停预览、点击跳转，可在设置中一键开关。
- **后台完成通知**：切换去写代码或看文档时，回答生成完成即弹 macOS 通知，点击通知直接切回主窗口。
- **下载中心与即时图片菜单**：统一展示进度、文件大小与时间，支持直接打开、Finder 显示、取消和重试；右键图片菜单零延迟弹出，并支持「下载图像 / 拷贝图像 / 拷贝图像地址」，兼容 Clash/Mihomo 等 Fake-IP 与系统代理环境。
- **输入草稿私有保护**：草稿按空间和会话保存在 `Application Support` 私有 `0600` 文件中（最多保留 30 条 / 30 天），不污染偏好 plist，临时聊天与无痕窗口不写入草稿。

### 4. 独立账号空间与开箱即用的隐私保护
- **独立 Cookie 与数据空间**：ChatGPT 登录态与 Safari、Chrome 完全隔离。macOS 14+ 支持多账号独立 `WKWebsiteDataStore`；macOS 15+ Apple Silicon 支持安全隔区（Secure Enclave）设备级保护空间（支持新建、克隆、导入导出配置）。
- **默认拒绝追踪 Cookie**：自动配置 OpenAI 官方 Cookie Consent 偏好为拒绝非必要追踪 Cookie，同时保留正常登录态。
- **网络路径完全透明**：默认仅直连 `chatgpt.com` / OpenAI 官方域名，不运营任何分析或中转服务器。仅当你主动开启自定义指纹预设时才可选请求 `ipwho.is` / `ipinfo.io` 对齐时区；仅在排查 Cloudflare 挑战诊断时采样 `chatgpt.com/cdn-cgi/trace`。

## 极简上手（60 秒搞定）

> **前置要求**：Apple Silicon (`arm64`) Mac、macOS 12.0+（多账号隔离需 macOS 14+，本机安全隔区保护空间需 macOS 15+），以及有效的 ChatGPT 账号。

### 方式一：直接下载安装包（推荐）

1. **下载** 最新版 [ChatGPT.Swift.dmg](https://github.com/GravityPoet/chatgpt-web-desktop/releases/latest/download/ChatGPT.Swift.dmg)（约 2 MB）；亦可在 [Releases 发布页面](https://github.com/GravityPoet/chatgpt-web-desktop/releases) 查看所有版本与校验码。
2. 打开 DMG 文件，将 **ChatGPT Swift** 拖入 `Applications` 应用程序文件夹。
3. 打开 `ChatGPT Swift` 并登录你的 ChatGPT 账号即可使用。

*(注：本包采用统一自签名、未引入 Apple Developer ID。首次打开若 macOS 提示未验证开发者，前往「系统设置 > 隐私与安全性」点击「仍要打开」即可)*

### 方式二：从源码一键构建并安装

```bash
git clone https://github.com/GravityPoet/chatgpt-web-desktop.git
cd chatgpt-web-desktop/swift
./packaging/install-local-app.sh
```

如仅打包不安装：

```bash
cd chatgpt-web-desktop/swift
./packaging/make-app.sh
```

构建好的 arm64 归档位于 `dist/ChatGPT Swift.zip`。

## 仓库内实现路线

- **`swift/`（macOS 主力推荐）**：基于 AppKit + WKWebView 的原生 macOS 封装，纯 Apple Silicon `arm64` 产物（推荐 Apple Silicon Mac 用户直接使用）。
- **`tauri/`（跨平台）**：基于 Rust + Tauri v2 的轻量跨平台桌面封装；当前打包的 macOS Profile 隔离路径要求 macOS 14+，Windows/Linux 路径需要各自目标环境验收。
- **`cloak/`（多账号隔离）**：面向多账号用户的独立启动器，通过每账号隔离的 Chromium Profile、指纹种子与出口时区推导实现账号环境隔离。

## 免责声明

本项目为独立开源项目，不隶属于 OpenAI，亦未获得 OpenAI 的认可、背书或赞助。ChatGPT、OpenAI 及相关标识均为 OpenAI 的注册商标。

---

<p align="center">
  <strong>准备好让 ChatGPT Web 工作流更专注了吗？</strong><br><br>
  <a href="https://github.com/GravityPoet/chatgpt-web-desktop/releases/latest/download/ChatGPT.Swift.dmg">
    <img src="https://img.shields.io/badge/%E7%AB%8B%E5%8D%B3%E4%B8%8B%E8%BD%BD-ChatGPT.Swift.dmg%20(~2MB)-007AFF?style=for-the-badge&logo=apple&logoColor=white" alt="下载 ChatGPT Swift DMG">
  </a>
</p>
