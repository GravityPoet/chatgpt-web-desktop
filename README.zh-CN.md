<h2 align="center">🌐 <a href="./README.md">Switch to the English version</a></h2>

# ChatGPT Web Desktop

<p align="center">
  <strong>在 2.7 MB 原生桌面 App 中直接使用 ChatGPT Web 可见的模型与思考设置。</strong><br>
  <em>把网页端模型选择器和思考控制保留在复杂代码与深度研究工作流中 — 封装在轻量、隐私隔离的原生 Apple Silicon macOS 窗口中（macOS 12+ arm64）。</em>
</p>

<p align="center">
  <a href="https://github.com/GravityPoet/chatgpt-web-desktop/releases/latest"><img src="https://img.shields.io/github/v/release/GravityPoet/chatgpt-web-desktop?label=%E6%9C%80%E6%96%B0%E7%89%88%E6%9C%AC&color=007AFF" alt="最新版本"></a>
  <a href="https://github.com/GravityPoet/chatgpt-web-desktop/releases/latest"><img src="https://img.shields.io/badge/macOS-12.0%2B%20arm64-34C759" alt="macOS 12+ arm64"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/%E5%BC%80%E6%BA%90%E5%8D%8F%E8%AE%AE-MIT-blue.svg" alt="开源协议: MIT"></a>
</p>

<p align="center">
  <a href="https://github.com/GravityPoet/chatgpt-web-desktop/releases/latest/download/ChatGPT.Swift.dmg">
    <img src="https://img.shields.io/badge/%E7%AB%8B%E5%8D%B3%E4%B8%8B%E8%BD%BD-ChatGPT.Swift.dmg%20(2.7MB)-007AFF?style=for-the-badge&logo=apple&logoColor=white" alt="下载 ChatGPT Swift DMG">
  </a>
</p>

---

## 核心痛点：把网页工作流留在手边

在面对复杂代码重构、系统架构设计、算法推导或深度研究时，**网页端可见的模型与思考控制很重要**。不同客户端可能展示不同的控制项；本项目把 ChatGPT Web 的网页工作流放进专注的原生窗口，而不是另加一套路由器。

**请求离开设备后，服务端的路由、额度和处理限制不由本项目保证。** 本项目只保留 ChatGPT Web 当前公开的可见控制。

## 痛点对比（Before vs. After）

| 体验维度 | 官方桌面 App / 自动模式标签页 | ChatGPT Web Desktop |
|---|---|---|
| **思考强度控制** | 官方客户端展示的可见控制项可能不同 | **直接使用网页控制**：使用 ChatGPT Web 当前公开的模型与思考设置 |
| **网页模型同步** | 网页版新控制项延迟或缺失 | **直接使用**账号当前可见的网页模型选择器与工具 |
| **系统兼容门槛** | 官方 App 强制要求 macOS 14+ Sonoma | **原生支持 macOS 12.0+**（Monterey, Ventura, Sonoma, Sequoia） |
| **安装包与体积** | 常见 Electron 封装动辄 150 MB+ | **~2.7 MB DMG**（Swift 原生 arm64，适配 Apple Silicon） |
| **工作流专注度** | 淹没在 50+ 浏览器标签页中 | **独立 Dock 图标**、自动记忆窗口位置、单实例防重复开启 |
| **上下文快速输入** | 从备忘录手动复制粘贴文本 | **一键读取 Apple Notes 备忘录**（快捷键 `Cmd+Option+N`） |
| **长回答进度感知** | 必须频繁切回标签页查看是否生成完毕 | **后台完成通知**：AI 生成完毕后自动发送 macOS 原生通知 |
| **Cookie 与隐私** | 与主浏览器混用 Cookie，容易被追踪 | **按应用/空间隔离 WebView 数据**（取决于所选路线），默认自动拒绝非必要追踪 Cookie |
| **文件下载支持** | 网页生成的 `blob:` / `data:` 经常在 WebView 卡死 | **原生下载桥接**，自动安全保存至 `~/Downloads` |
| **未发送草稿保护** | 意外刷新或进程崩溃丢失刚写好的长 Prompt | **草稿自动恢复**，重新加载后自动还原输入框内容 |

## 杀手级核心特性

### 1. 把网页端思考控制留在手边
使用 ChatGPT Web 当前公开的模型选择器和思考设置；本壳不会额外替换或隐藏网页端控制项，也不会自行进行模型路由。请求离开应用后，服务端的路由、额度和限制不由本项目保证。

### 2. ChatGPT Web + 2.7 MB 轻量原生桌面
无需忍受浏览器杂乱的标签页，直接在原生 macOS 窗口中使用账号当前可用的网页模型、工具和思考设置。基于 AppKit + WKWebView 构建，体积约 2.7 MB，兼容 macOS 12+ Apple Silicon arm64。

### 3. 深度融入 macOS 工作流的原生集成
- **Apple Notes 一键导入（`Cmd+Option+N`）**：在备忘录选中内容后，一键自动提取标题与正文填入 ChatGPT 输入框，免去繁琐复制粘贴。
- **后台完成通知**：处理长文生成或深度思考推理时，切换到其他工作窗口；回答生成完毕后系统自动弹出 macOS 横幅通知。
- **智能下载桥接**：完美支持 ChatGPT 生成的各类文件、代码与图片，自动桥接保存至系统 `~/Downloads` 目录。
- **输入草稿防丢保护**：页面刷新、白屏恢复或 WebKit 渲染进程重启后，自动尝试将未发送的 Prompt 还原到输入框。

### 4. 独立空间与开箱即用的隐私保护
- **独立 Cookie 存储库**：ChatGPT 登录凭证与 Safari、Chrome 完全隔离，多账号互不干扰。
- **默认拒绝追踪 Cookie**：自动配置 OpenAI 官方 Cookie Consent 偏好为拒绝非必要追踪 Cookie，同时保留正常登录态。
- **不运营中转服务**：Swift/Tauri 默认直连 OpenAI 官方服务器；Cloak 可使用用户配置的代理。本项目不运营分析或中转服务器，也不收集密码。

## 极简上手（60 秒搞定）

> **前置要求**：Apple Silicon arm64 Mac、macOS 12.0+，以及有效的 ChatGPT 账号。

### 方式一：直接下载安装包（推荐）

1. **下载** 最新版 [ChatGPT.Swift.dmg](https://github.com/GravityPoet/chatgpt-web-desktop/releases/latest/download/ChatGPT.Swift.dmg)（约 2.7 MB）；亦可在 [Releases 发布页面](https://github.com/GravityPoet/chatgpt-web-desktop/releases/latest) 查看所有版本与 SHA-256 校验码。
2. 打开 DMG 文件，将 **ChatGPT Swift** 拖入 `Applications` 应用程序文件夹。
3. 打开 `ChatGPT Swift` 并登录你的 ChatGPT 账号即可使用。

*(注：由于本包使用统一自签名，若 macOS 首次打开时提示未验证开发者，前往“系统设置 > 隐私与安全性”点击“仍要打开”即可)*

### 方式二：从源码构建

```bash
git clone https://github.com/GravityPoet/chatgpt-web-desktop.git
cd chatgpt-web-desktop/swift
./packaging/make-app.sh
```

构建好的 arm64 应用位于 `dist/ChatGPT Swift.zip`。

## 适用人群与场景

- **开发者与算法工程师**：在独立、无干扰的桌面窗口中使用 ChatGPT Web 可见的模型与思考控制完成架构设计、代码审查和复杂 Debug。
- **写作者与研究人员**：通过 Apple Notes 快速导入研究笔记，并在长篇深度回答生成时放心切换窗口，依靠后台通知获知完成状态。
- **仍在 macOS 12 / 13 系统的用户**：无需升级整机系统即可畅享丝滑的 ChatGPT 原生桌面级体验。
- **多账号与注重隐私的用户**：拥有独立的账号 Profile 与 Cookie 存储，杜绝浏览器追踪与数据混杂。

## 仓库内实现路线

- **`swift/`（macOS 主力推荐）**：基于 AppKit + WKWebView 的原生 macOS 封装，当前发布提供 Apple Silicon `arm64` 产物（推荐 Apple Silicon Mac 用户直接使用）。
- **`tauri/`（跨平台）**：基于 Rust + Tauri v2 的轻量跨平台桌面封装；当前打包的 macOS Profile 隔离路径要求 macOS 14+，Windows/Linux 路径需要各自目标环境验收。
- **`cloak/`（多账号隔离）**：面向多账号用户的独立启动器，通过每账号隔离的 Chromium Profile、指纹种子与出口时区推导实现账号环境隔离。

## 隐私承诺与数据安全

- **本机存储（Swift 路线）**：Session 与 Cookie 由 App 的本机 WebKit 数据空间保存。
- **网络路径透明**：Swift/Tauri 默认直连 `chatgpt.com`；Cloak 路线可使用用户配置的代理。本项目不运营分析或中转服务。
- **官方 Cookie 偏好**：开箱即默认向 OpenAI 提交拒绝非必要追踪 Cookie 偏好。

## 免责声明

本项目为独立开源项目，不隶属于 OpenAI，亦未获得 OpenAI 的认可、背书或赞助。ChatGPT、OpenAI 及相关标识均为 OpenAI 的注册商标。

---

<p align="center">
  <strong>准备好让 ChatGPT Web 工作流更专注了吗？</strong><br><br>
  <a href="https://github.com/GravityPoet/chatgpt-web-desktop/releases/latest/download/ChatGPT.Swift.dmg">
    <img src="https://img.shields.io/badge/%E7%AB%8B%E5%8D%B3%E4%B8%8B%E8%BD%BD-ChatGPT.Swift.dmg%20(2.7MB)-007AFF?style=for-the-badge&logo=apple&logoColor=white" alt="下载 ChatGPT Swift DMG">
  </a>
</p>
