<h2 align="center">🌐 <a href="./README.zh-CN.md">中文用户：点击查看中文版本</a></h2>

# ChatGPT Web Desktop

<p align="center">
  <strong>Use ChatGPT Web's visible model and reasoning controls in a fast, private ~2 MB native desktop app.</strong><br>
  <em>Keep the web selector, voice mode, and thinking controls in view for complex code, math, and research — wrapped in a lightweight, isolated Apple Silicon macOS shell (macOS 12+ arm64).</em>
</p>

<p align="center">
  <a href="https://github.com/GravityPoet/chatgpt-web-desktop/releases/latest"><img src="https://img.shields.io/github/v/release/GravityPoet/chatgpt-web-desktop?label=Latest%20Release&color=007AFF" alt="Latest Release"></a>
  <a href="https://github.com/GravityPoet/chatgpt-web-desktop/releases/latest"><img src="https://img.shields.io/badge/macOS-12.0%2B%20arm64-34C759" alt="macOS 12+ arm64"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-blue.svg" alt="License: MIT"></a>
</p>

<p align="center">
  <a href="https://github.com/GravityPoet/chatgpt-web-desktop/releases/latest/download/ChatGPT.Swift.dmg">
    <img src="https://img.shields.io/badge/Download-ChatGPT.Swift.dmg%20(~2MB)-007AFF?style=for-the-badge&logo=apple&logoColor=white" alt="Download ChatGPT Swift DMG">
  </a>
</p>

---

## The Core Problem: Keeping the Web Workflow in Reach

When working on difficult programming, architecture design, mathematical proofs, or deep research, **the visible model, voice, and reasoning controls matter**. ChatGPT Web often exposes controls that differ from or arrive earlier than native desktop clients. This project keeps that web workflow in a focused native macOS shell instead of adding another client-side router.

**The app cannot guarantee how the service routes, limits, or processes a request after it leaves the device.** It preserves the controls exposed by ChatGPT Web and does not claim to prevent server-side routing decisions.

## Before vs. After

| Experience | Official App / Browser Tab | ChatGPT Web Desktop |
|---|---|---|
| **Web Model & Reasoning Controls** | Official clients may expose a different set of visible controls | **Direct web controls**: use the model picker, voice mode, and reasoning settings exposed by ChatGPT Web |
| **macOS Compatibility** | Locked to macOS 14+ Sonoma | **Native Apple Silicon (`arm64`) app for macOS 12.0+** (multi-account isolation on macOS 14+; Secure Enclave protected spaces on macOS 15+) |
| **App Footprint** | Heavy Electron wrappers (>150 MB) | **~2 MB DMG** (Native Swift + AppKit + WKWebView, arm64-only) |
| **Workspace Focus** | Buried in dozens of browser tabs | **Dedicated Dock tile**, 680pt split-screen support, window position restore & single-instance lock |
| **Desktop Ergonomics** | No native find bar or quick toggle | **Native Find Bar (`⌘F` / `⌘G`)**, floating **Quick Window (`⇧⌘Space`, `Esc` to hide)**, and **Conversation Question Rail** |
| **Context Workflow** | Manual copy-pasting from notes | **1-click Apple Notes prompt insertion** (`⌘⌥N`) |
| **Task Awareness** | Constantly checking if long reasoning finished | **Native macOS background notifications** (click to jump back to window) |
| **Storage & Privacy** | Shared browser cookies & tracking | **Per-space isolated WebKit data stores**, default non-essential cookie rejection, and `0600` local draft storage |
| **Downloads & Images** | `blob:`/`data:` links and Fake-IP proxies often fail in WebViews | **Native Download Center** (open, reveal, cancel, retry) + instant right-click image menu (download, copy image, copy address) |
| **Draft Protection** | Reload or crash loses unsent prompt | **Private per-conversation draft recovery** (30-entry LRU / 30-day TTL, never stored in temporary chat or incognito) |

## Killer Features

### 1. Keep ChatGPT Web's visible controls in reach
Use the model picker, voice mode, and reasoning settings exposed by ChatGPT Web without adding another client-side router or replacing the page's controls. The wrapper preserves the web workflow for complex codebases, refactors, and research; it cannot guarantee how the service routes or limits a request after it leaves the app.

### 2. Focused ~2 MB native Apple Silicon shell
Built on native AppKit + WKWebView with a tiny footprint (`arm64`-only, macOS 12.0+ deployment target). Supports split-screen layouts down to 680pt width, standard macOS shortcuts (`⌘F`, `⌘H`, `⌥⌘H`, `⌥⌘T`, `⌃⌘F`, `⌘,`), native JavaScript alert/confirm/prompt sheets, and Sparkle `2.10.1`.

### 3. Native macOS Integrations for Power Users
- **Apple Notes Context Bridge (`⌘⌥N`)**: Instantly inject the title and body of your selected Apple Note into the prompt box as clearly delimited reference context (never auto-sent).
- **Native Find Bar (`⌘F` / `⌘G` / `⇧⌘G`)**: Search long conversations directly inside the window with Enter / Shift+Enter navigation and Esc dismissal.
- **Floating Quick Window (`⇧⌘Space`)**: Optional global hotkey toggles a compact floating window bound to your current account space (`Esc` to hide).
- **Conversation Question Navigator**: Subtle left-side question rail with hover previews and click-to-jump; toggleable in Settings.
- **Background Completion Alerts**: Receive a native macOS notification when a long reply finishes in the background; click the notification to jump right back to the window.
- **Download Center & Instant Image Menu**: Unified download ledger with progress, file size, timestamp, Open, Reveal in Finder, Cancel, and Retry; instant right-click image menu works seamlessly even behind Clash/Mihomo Fake-IP or system proxies.
- **Private Draft Protection**: Preserves unsent prompts per space and conversation inside private `0600` Application Support files (never stored for temporary chat or incognito windows).

### 4. Isolated Account Spaces & Default Cookie Privacy
- **Independent Storage**: Keeps ChatGPT credentials completely separate from Safari, Chrome, and other browsers. Multi-space `WKWebsiteDataStore` isolation works on macOS 14+; per-space Secure Enclave WebCrypto protection works on macOS 15+.
- **Consent Opt-Out**: Pre-sets official OpenAI consent preferences to reject non-essential tracking cookies while preserving login.
- **Transparent Network Surface**: Connects directly to `chatgpt.com` / OpenAI origins by default. The project operates no analytics or relay servers. Optional `ipwho.is` / `ipinfo.io` lookup runs only if you manually enable a custom fingerprint preset; `chatgpt.com/cdn-cgi/trace` is sampled only during active Cloudflare challenge diagnostics.

## Quick Start

> **Prerequisites**: Apple Silicon (`arm64`) Mac, macOS 12.0+ (macOS 14+ for multi-account isolation, macOS 15+ with Secure Enclave for protected spaces), and an active ChatGPT account.

### Option 1: Direct Download (Recommended)

1. **Download** the latest [ChatGPT.Swift.dmg](https://github.com/GravityPoet/chatgpt-web-desktop/releases/latest/download/ChatGPT.Swift.dmg) (~2 MB) or visit the [Releases Page](https://github.com/GravityPoet/chatgpt-web-desktop/releases) to inspect checksums and changelogs.
2. Open the DMG and drag **ChatGPT Swift** into your `Applications` folder.
3. Launch `ChatGPT Swift` and sign in with your OpenAI account.

*(Note: Builds use unified local self-signing rather than an Apple Developer ID. On first launch, if macOS displays a developer verification prompt, click "Open Anyway" in **System Settings > Privacy & Security**).*

### Option 2: Build & Install from Source

```bash
git clone https://github.com/GravityPoet/chatgpt-web-desktop.git
cd chatgpt-web-desktop/swift
./packaging/install-local-app.sh
```

Or build an archive without installing:

```bash
cd chatgpt-web-desktop/swift
./packaging/make-app.sh
```

The arm64 archive is created at `dist/ChatGPT Swift.zip`.

## Implementations

- **`swift/` (Primary macOS App)**: Native macOS AppKit + WKWebView wrapper (`arm64`-only, macOS 12.0+, Sparkle `2.10.1`). Recommended for Apple Silicon Mac users.
- **`tauri/` (Cross-Platform)**: Rust + Tauri v2 implementation; the current packaged macOS profile-isolation route requires macOS 14+, while Windows/Linux paths need target-environment validation.
- **`cloak/` (Multi-Account)**: Specialized launcher for power users running multiple ChatGPT accounts with isolated Chromium profiles, fingerprint seeds, and network-derived timezone alignment.

## Disclaimer

This is an independent open-source project and is not affiliated with, endorsed by, or sponsored by OpenAI. ChatGPT, OpenAI, and associated trademarks belong to OpenAI.

---

<p align="center">
  <strong>Ready to keep your ChatGPT Web workflow focused?</strong><br><br>
  <a href="https://github.com/GravityPoet/chatgpt-web-desktop/releases/latest/download/ChatGPT.Swift.dmg">
    <img src="https://img.shields.io/badge/Download-ChatGPT.Swift.dmg%20(~2MB)-007AFF?style=for-the-badge&logo=apple&logoColor=white" alt="Download ChatGPT Swift DMG">
  </a>
</p>
