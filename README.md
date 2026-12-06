<h2 align="center">🌐 <a href="./README.zh-CN.md">中文用户：点击查看中文版 README</a></h2>

<div align="center">

<h1>ChatGPT Web Desktop</h1>

<p>
  <strong>The ~2 MB native macOS desktop shell for ChatGPT Web — keep full web model &amp; reasoning controls, isolate your accounts, and skip 150 MB+ Electron bloat.</strong><br>
  <em>Built in native Swift (AppKit + WKWebView) for Apple Silicon (<code>arm64</code>, macOS 12.0+).</em>
</p>

<p>
  <a href="https://github.com/GravityPoet/chatgpt-web-desktop/releases/latest"><img src="https://img.shields.io/github/v/release/GravityPoet/chatgpt-web-desktop?label=Release&color=007AFF" alt="Latest Release"></a>
  <a href="https://github.com/GravityPoet/chatgpt-web-desktop/releases/latest"><img src="https://img.shields.io/badge/macOS-12.0%2B%20arm64-34C759" alt="macOS 12.0+ arm64"></a>
  <a href="./LICENSE"><img src="https://img.shields.io/github/license/GravityPoet/chatgpt-web-desktop?color=0A84FF" alt="License: MIT"></a>
</p>

<p>
  <a href="https://github.com/GravityPoet/chatgpt-web-desktop/releases/latest/download/ChatGPT.Swift.dmg">
    <img src="https://img.shields.io/badge/Download-ChatGPT.Swift.dmg%20(~2%20MB)-007AFF?style=for-the-badge&logo=apple&logoColor=white" alt="Download ChatGPT.Swift.dmg (~2 MB)">
  </a>
</p>

<p>
  <a href="#quick-start">60-Second Quick Start</a> ·
  <a href="#three-editions-in-one-repo">Compare Editions</a> ·
  <a href="#licensing-support--commercial-inquiries">Team &amp; Commercial Builds</a>
</p>

</div>

```mermaid
flowchart LR
    U["Your Mac (Apple Silicon · macOS 12+)"] --> A["ChatGPT Web Desktop (~2 MB Native Swift)"]
    A --> W["Direct ChatGPT Web Controls (Model · Voice · Reasoning)"]
    A --> P["Native macOS Ergonomics (Apple Notes ⌘⌥N · Quick Window · Alerts · Downloads)"]
    A --> S["Isolated Privacy Boundary (Separate WebKit Store · Consent Opt-Out · Zero Relay)"]
```

---

## Why This Exists

Browser tabs bury active ChatGPT sessions under dozens of unrelated tabs, mix cookies with everyday browsing, lose long unsent drafts on reload, and force you to keep checking whether deep reasoning finished. Meanwhile, heavy Electron wrappers burn memory and disk, and official desktop apps require macOS 14+ while exposing a different control surface than ChatGPT Web.

**ChatGPT Web Desktop** wraps `chatgpt.com` in a focused **~2.0 MB** native Swift shell — keeping the web UI's visible model, voice, and reasoning controls intact while giving you dedicated macOS productivity and privacy boundaries.

> **Honest boundary:** This app preserves the controls exposed by ChatGPT Web and adds no client-side model router. It cannot guarantee how OpenAI routes, limits, or processes requests after they leave your Mac.

| Experience | ChatGPT Web Desktop (Swift) | Browser Tab | Official App / Electron Wrappers |
|---|---|---|---|
| **Footprint & Engine** | **~2.0 MB DMG** (Native Swift + AppKit + WKWebView) | Shared multi-tab browser process | 150 MB+ Electron wrappers / official macOS 14+ app |
| **Web Model & Reasoning Controls** | **Direct ChatGPT Web controls** untouched in a dedicated window | Full web controls, lost in tab clutter | May differ from ChatGPT Web's visible controls |
| **macOS Requirement** | **macOS 12.0+ Apple Silicon (`arm64`)** | Any supported browser | Official app requires macOS 14+ Sonoma |
| **Account & Cookie Isolation** | **Dedicated WebKit store** (multi-space on macOS 14+; Secure Enclave spaces on macOS 15+†) | Shares cookies & tracking with daily browsing | Single account or OS-coupled session |
| **Desktop Workflow** | **Apple Notes bridge (`⌘⌥N`)**, **Question Rail**, **Background Alerts**, **Quick Window**, **Native Find (`⌘F`)**† | Manual copy-paste and constant tab-switching | No Apple Notes context bridge or question rail |
| **Downloads & Draft Safety** | **Download Center** + instant right-click image menu (proxy/Fake-IP friendly) + local draft recovery† | Standard browser; page reload drops unsent text | `blob:`/`data:` downloads often break in WebViews |

*Items marked with † (Native Find Bar `⌘F`, macOS 15+ Secure Enclave device-protected spaces, and `0600` private draft files excluded from temporary chats) are live on `main` (`v0.2.12`) via source build and queued for the next DMG release; the downloadable `v0.2.11` DMG already includes the ~2 MB native shell, Apple Notes bridge, Quick Window, Question Rail, Download Center, multi-space isolation (macOS 14+), and Background Alerts.*

**When NOT to use this:**
- You need an **Intel Mac (`x86_64`)** or a **ready-to-install Windows/Linux binary** today (published DMGs are Apple Silicon `arm64` macOS only; Windows/Linux Tauri builds are unverified).
- Your organization requires an **Apple-notarized, zero-prompt installer** out of the box without building or signing it yourself (public GitHub DMGs are self-signed; see [Team & Commercial Builds](#licensing-support--commercial-inquiries)).

---

## Three Killer Capabilities

1. **Stay in deep focus on code, math, and research — without tab-hopping.**
   Keep ChatGPT Web's visible model, voice, and reasoning controls pinned to your Dock with split-screen layouts down to `680×560`, a **Conversation Question Rail** for jumping across long threads, **Background Completion Alerts** that notify you the instant a long run finishes, and an optional floating **Quick Window** (`⇧⌘Space`, `Esc` to hide).
2. **Pull context in and save files out at native macOS speed.**
   Press **`⌘⌥N`** to inject your currently selected **Apple Note** (title and full body, wrapped as clearly delimited reference context, never auto-sent). Grab generated files and images through the built-in **Download Center** (open, reveal in Finder, cancel, retry) and zero-delay right-click image actions that work reliably behind Clash/Mihomo Fake-IP and system proxies.
3. **Keep sessions private, isolated, and fully auditable.**
   Isolates ChatGPT cookies from Safari and Chrome in dedicated `WKWebsiteDataStore` spaces, pre-sets OpenAI's official consent preference to reject non-essential cookies, and connects directly to `chatgpt.com` with **zero analytics or relay servers**. On `main` (`v0.2.12`), unsent drafts are stored privately in `0600` Application Support files (never in temporary chat or incognito), and macOS 15+ adds Secure Enclave-backed protected spaces.

---

## Quick Start

> **Prerequisites:** Apple Silicon (`arm64`) Mac, macOS 12.0+ (macOS 14+ for multi-account spaces; macOS 15+ for Secure Enclave spaces on `main`), and an active ChatGPT account.

### Option 1: Direct Download (Fastest — 60 Seconds)

1. Download the latest **[ChatGPT.Swift.dmg](https://github.com/GravityPoet/chatgpt-web-desktop/releases/latest/download/ChatGPT.Swift.dmg)** (~2.0 MB) or inspect checksums on the [Releases page](https://github.com/GravityPoet/chatgpt-web-desktop/releases).
2. Open the DMG and drag **ChatGPT Swift** into **Applications**.
3. Launch **ChatGPT Swift** and sign in with your OpenAI account.

**First-launch tip:** Public GitHub builds are self-signed (not Apple-notarized). If macOS displays an unidentified-developer prompt, open **System Settings → Privacy & Security** and click **Open Anyway**.

### Option 2: Build & Install Latest `main` (`v0.2.12`) from Source

Requires Xcode Command Line Tools / Swift 5.9+ on Apple Silicon macOS:

```bash
git clone https://github.com/GravityPoet/chatgpt-web-desktop.git
cd chatgpt-web-desktop/swift
./packaging/install-local-app.sh
```

Expected output when installation and uniqueness checks pass:

```text
INSTALLED_APP=/Applications/ChatGPT Swift.app
```

*(Upgrading an existing install also prints `BACKUP_ZIP=...` with an automatic rollback archive. Prefer a standalone archive without installing? Run `./packaging/make-app.sh` to create `dist/ChatGPT Swift.zip`.)*

---

## Who Uses ChatGPT Web Desktop

- **Engineers & Technical Researchers** — Park a 680pt split-screen window beside your IDE, let long reasoning run in the background, and jump back on the macOS completion notification instead of polling browser tabs.
- **macOS 12 / 13 Apple Silicon Owners** — Run a fast, dedicated ~2 MB native ChatGPT desktop app without upgrading to macOS 14+ or installing a bloated Electron shell.
- **Multi-Account & Privacy-Focused Power Users** — Separate work and personal ChatGPT accounts in isolated spaces (`swift/` on macOS 14+, or per-account isolated Chromium fingerprints and proxies in [`cloak/`](./cloak/README.md)) without leaking cookies into your main browser.

---

## Three Editions in One Repo

| Edition | Stack | Best For | Current Packaging Status |
|---|---|---|---|
| **[`swift/`](./swift/README.md)** *(Recommended)* | Swift + AppKit + WKWebView | Daily Apple Silicon macOS 12+ driver (~2.0 MB) | Pre-built DMG (`v0.2.11`) + source build (`v0.2.12` on `main`) |
| **[`tauri/`](./tauri/README.md)** | Rust + Tauri v2 | Rust desktop alternative (macOS 14+ packaged; Win/Linux experimental) | Pre-built macOS `arm64` DMG ([`chatgpt-rust-v0.2.2`](https://github.com/GravityPoet/chatgpt-web-desktop/releases/tag/chatgpt-rust-v0.2.2), ~4.5 MB) |
| **[`cloak/`](./cloak/README.md)** | Rust + CloakBrowser Chromium | Isolated multi-account launcher with per-account seeds, GeoIP timezone & proxies | Source & local macOS launcher (`UNLICENSED` in Cargo manifest) |

---

## Licensing, Support & Commercial Inquiries

- **Open-Source Core (MIT):** Free to download, audit, build from source, and use under the [MIT License](./LICENSE). *(Sub-workspace note: `cloak/` is an experimental multi-account orchestration workspace currently marked `UNLICENSED` in `cloak/Cargo.toml` and relies on third-party CloakBrowser binaries.)*
- **Need Apple Developer ID Notarized Builds, Sparkle Auto-Updates, or Team Support?**
  This repository already includes automated **Developer ID signing & notarization** (`notarize-dmg.sh`) and **Sparkle EdDSA appcast** (`make-sparkle-appcast.sh`) pipelines. If you or your team want notarized zero-prompt builds, private Sparkle update hosting, custom macOS workflow integrations, or priority support:
  - Open an inquiry via **[GitHub Issues](https://github.com/GravityPoet/chatgpt-web-desktop/issues/new)** or contact the maintainer at **[@GravityPoet](https://github.com/GravityPoet)**.
- **Disclaimer:** Independent open-source project. Not affiliated with, endorsed by, or sponsored by OpenAI. ChatGPT, OpenAI, and related marks belong to OpenAI.

---

## Deep Reference

<details>
<summary>⌨️ Keyboard Shortcuts &amp; Native Controls</summary>

| Shortcut | Action |
|---|---|
| `⌘⌥N` | Insert currently selected Apple Note (title + body) into prompt box (never auto-sent) |
| `⌘F` / `⌘G` / `⇧⌘G` | Native Find Bar: search, next match, previous match (`Esc` to close; `main` / `v0.2.12`) |
| `⇧⌘Space` | Toggle optional Floating Quick Window (`Esc` to hide; configurable in Settings) |
| `⌘⌥I` | Focus the ChatGPT prompt composer |
| `⇧⌘N` | Open an Incognito window (no local drafts or download history persisted) |
| `⌘L` / `⌘[` / `⌘]` / `⇧⌘H` / `⌘R` | Go to URL, Back, Forward, Home, Reload |
| `⌘⌥O` / `⇧⌘C` | Open current page in default browser / Copy current page URL |
| `⌘=` / `⌘-` / `⌘0` | Zoom in, Zoom out, Reset zoom |
| `⌥⌘T` / `⌃⌘F` / `⌘,` | Toggle toolbar, Full Screen, Open Settings |

</details>

<details>
<summary>🔒 Network Surface, Privacy &amp; Diagnostics</summary>

- **Direct OpenAI Traffic Only by Default:** Connects directly to `chatgpt.com` and official OpenAI origins. No project-operated analytics, telemetry, or proxy relay servers exist.
- **Opt-In Lookups Only:** Optional `ipwho.is` / `ipinfo.io` timezone checks run only if you explicitly select a custom fingerprint preset. `chatgpt.com/cdn-cgi/trace` is sampled only during active Cloudflare challenge diagnostics.
- **Consent & Passkeys:** Automatically sets OpenAI's official consent preference to reject non-essential tracking cookies while preserving login. Keeps native WebKit WebAuthn enabled (because this app is not associated with OpenAI's domain for Apple Associated Domains, passkeys inside `WKWebView` are not guaranteed; use `Help → Passkeys & Sign-In…` for alternatives).
- **Redacted Diagnostics:** Built-in read-only **Diagnostics** window exports a redacted diagnostic bundle (startup latency, crash pointers, memory/CPU trend, recent app logs) for fast troubleshooting.

</details>

<details>
<summary>📦 Checksum Verification, Developer ID &amp; Release SOP</summary>

Verify a downloaded DMG against its published `.sha256` file:

```bash
shasum -a 256 -c ChatGPT.Swift.dmg.sha256
```

For full architecture notes, Developer ID notarization (`notarize-dmg.sh`), Sparkle EdDSA appcast setup, and release gates, see:
- [`swift/README.md`](./swift/README.md) — Swift architecture, signing, Sparkle, and Secure Enclave details
- [`docs/RELEASE_SOP.md`](./docs/RELEASE_SOP.md) — End-to-end release verification and rollback SOP
- [`tauri/README.md`](./tauri/README.md) & [`cloak/README.md`](./cloak/README.md) — Companion editions

</details>

---

<div align="center">

**Keep your ChatGPT Web controls in view — in a clean ~2 MB native Mac app.**

<a href="https://github.com/GravityPoet/chatgpt-web-desktop/releases/latest/download/ChatGPT.Swift.dmg">
  <img src="https://img.shields.io/badge/Download-ChatGPT.Swift.dmg%20(~2%20MB)-007AFF?style=for-the-badge&logo=apple&logoColor=white" alt="Download ChatGPT.Swift.dmg (~2 MB)">
</a>

</div>
