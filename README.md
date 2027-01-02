<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="https://img.alicdn.com/imgextra/i1/O1CN01ZPbshEjbj3K2R3g7_!!6000000005140-49-tps-1200-471.webp" />
  <img src="https://img.alicdn.com/imgextra/i1/O1CN01UMyZ5wAHgbD2R3g7_!!6000000005261-49-tps-1200-471.webp" width="460" alt="Mearl Desktop App Provider" />
</picture>

<h1>Mearl Desktop App Provider</h1>

<p><strong>Let AI agents control native macOS, Windows, and Linux desktop apps.</strong></p>

<p>
  <a href="https://github.com/mearlhq/mearl"><img src="https://img.shields.io/github/stars/mearlhq/mearl?style=social&label=Mearl" alt="Mearl GitHub Stars" /></a>
  <a href="https://www.npmjs.com/package/@mearl/provider-desktop"><img src="https://img.shields.io/npm/v/@mearl/provider-desktop?color=2563eb" alt="npm version" /></a>
  <a href="https://www.npmjs.com/package/@mearl/provider-desktop"><img src="https://img.shields.io/npm/dm/@mearl/provider-desktop?color=2563eb" alt="npm downloads" /></a>
  <a href="https://github.com/mearlhq/provider-desktop/actions/workflows/ci.yml"><img src="https://github.com/mearlhq/provider-desktop/actions/workflows/ci.yml/badge.svg" alt="CI" /></a>
  <a href="LICENSE"><img src="https://img.shields.io/github/license/mearlhq/provider-desktop?color=64748b" alt="Apache-2.0 License" /></a>
</p>

<p>
  <a href="README.zh-CN.md">简体中文</a> ·
  <b>English</b> ·
  <a href="https://github.com/mearlhq/mearl/blob/main/README.md">Mearl</a> ·
  <a href="https://mearlhq.github.io/mearl/en/installation.html">Installation</a>
</p>

</div>

Official desktop app provider for [Mearl](https://github.com/mearlhq/mearl):

- **Cross-platform native helpers**: Ships macOS Universal 2, Windows, and Linux helpers under the same Mearl command set. Each app instance gets a `browserId` and each accessible window gets a `tabId`.
- **Accessibility tree + native OCR fallback**: Reads macOS Accessibility, Windows UI Automation, or Linux AT-SPI trees first; when a window uses custom rendering (Canvas, Flutter, etc.), automatically falls back to system OCR and assigns clickable `@eN` refs.
- **Human handoff & live preview**: Supports standard `session_manage` `handoff` / `resume` for sensitive steps, and the macOS menu bar lets you pause actions or open a live window preview anytime.

## Quick start

### 1. Install

Requires Node.js ≥ 20.18 and [Mearl](https://github.com/mearlhq/mearl) ≥ 3.5.0:

```sh
npx @mearl/setup provider install @mearl/provider-desktop
```

### 2. Hand it to your agent

Ask **Claude Code, Codex, Antigravity, WorkBuddy**, or any Mearl-connected agent directly. It discovers installed or running apps and guides any missing OS permissions:

- "Open Calculator with Mearl, compute 128 × 64, and tell me the result."
- "Attach to my open desktop app with Mearl, take a screenshot of the main window, and check the button labels."
- "Paste this PDF into the active chat window and hand off before sending so I can review it."

> You can also pick installed macOS/Linux apps or running Windows/Linux apps directly in **Browser Manager**.

## Platform capabilities overview

| Platform | Transport | Key capabilities |
| --- | --- | --- |
| macOS 14+ | Accessibility + Apple Vision OCR | Background launch & actions, AX + OCR `@eN` refs, typing, shortcuts & background keystrokes, drag, screenshots, clipboard paste upload, menu bar pause/preview |
| Windows | UI Automation + WinRT OCR | Launch & attach, UIA + OCR `@eN` refs, background text entry, shortcuts, drag, screenshots, clipboard paste upload |
| Linux (X11 / Wayland) | AT-SPI (optional `tesseract` / `xclip` on X11) | Window discovery, AT-SPI `@eN` clicks/typing/scrolling; X11 adds screenshots, physical input, OCR, and clipboard paste upload |

## Reference & troubleshooting

<details>
<summary>First-time OS permissions & setup (macOS / Windows / Linux)</summary>

- **macOS 14+**: Allow the Mearl host in System Settings → Privacy & Security → Accessibility (screenshots and previews also require Screen Recording). Identify apps by bundle ID (e.g. `com.apple.calculator`) or `pid:<number>`.
- **Windows**: Run Mearl in the signed-in user's interactive desktop. Identify apps by executable name or local absolute path. Uses built-in PowerShell and UI Automation within the user's session privilege level.
- **Linux**: Run Mearl as the signed-in desktop user (when started from SSH or a background service, the helper discovers the active graphical session's display, D-Bus, and proxy environment without leaking ephemeral `TMPDIR`). Requires Python 3.9+, PyGObject, and AT-SPI (`sudo apt install at-spi2-core python3-gi gir1.2-atspi-2.0` on Debian/Ubuntu; optional `python3-xlib`, `xclip`, and `tesseract` on X11). Launch by `.desktop` ID, executable name, path, or attach via `pid:<number>`.

</details>

<details>
<summary>Actions, focus rules & verification notes</summary>

- `page_snapshot`: `full` mode reads the OS accessibility tree and supports `ocr: "auto" | "always" | "off"` (default `auto`) to supplement sparse or custom-rendered containers with clickable `@eN` (`ocr_text`) refs (`source: "ax+ocr"`).
- `page_click` / `page_hover` / `page_drag`: Invokes accessible controls by `@eN` or screenshot points; `page_click` supports `button` (`left` / `right` / `middle`), `clickCount` (1–3, e.g. double-click), and `modifiers`, and `page_hover` moves the pointer to trigger hover menus or tooltips. OCR `@eN` refs verify window bounds have not shifted, try structured hit-testing first in `auto` mode, and fall back to foreground clicks (or immediately use mouse clicks for right/middle/multi-click/modifier clicks). Physical clicks, hover, keys, and drags require the target window in the foreground and unobstructed.
- `page_type` / `page_scroll` / `page_wait` / `page_press`: Text entry (`@eN` or `:focus`; macOS and Windows fall back to foreground input when the focused element is not AX/UIA-writable, while Linux `:focus` requires a focused editable AT-SPI control), vertical and horizontal scrolling (`up` / `down` / `left` / `right` / `top` / `bottom`), waiting on refs/text/duration, and common keys. For Electron / CEF apps launched with `--remote-debugging-port` (or explicit `cdpPort`), the verified port is exposed in `browser.details.cdpPort` for Mearl's CDP transport.
- `page_upload`: Pastes 1–32 local files into the focused `@eN` control (`Cmd+V` on macOS with clipboard restore when unchanged; `CF_HDROP` + `Ctrl+V` on Windows; `xclip` + `Ctrl+V` on X11 Linux; unavailable on Wayland).
- **Focus & background**: macOS launches in the background by default and prefers AX actions; Windows defaults to non-activating launch (pass `background: false` for foreground); Linux X11 needs Composite for screenshots and XTEST for physical input, while Wayland supports `@eN` structured actions.
- **Verification**: Core workflows are verified on Windows Server 2022 and Apple Silicon macOS; Windows 11 desktop apps, Intel Macs, first-run macOS permission flows, and live `page_upload` paste across real apps still need additional device verification.

</details>

<details>
<summary>Manual CLI examples, remote Linux Chrome & macOS background keystrokes</summary>

Basic CLI flow:

```sh
mearl browser_manage --local --payload '{"operation":"launch","provider":"desktop","providerOptions":{"appId":"com.apple.calculator"}}'
mearl tab_list --browser '<browserId>'
mearl page_snapshot --browser '<browserId>' --payload '{"tabId":1}'
mearl page_click --browser '<browserId>' --payload '{"tabId":1,"selector":"<snapshot @eN>"}'
```

Use `attach` for running apps, `detach` to leave them open, `close` to quit provider-launched apps, and `tab_close` for one window.

**Launch Chrome on a remote Linux desktop**:

```sh
mearl browser_manage --connector '<connector>' --payload '{"operation":"launch","provider":"desktop","providerOptions":{"appId":"google-chrome.desktop","background":false}}'
mearl browser_list --connector '<connector>'
```

If launch returns `running_disconnected`, attach via the Chrome extension or `cdp` on the same Connector.

**macOS background keystrokes** (independent of `background`, detach before changing, never falls back to foreground):

```sh
mearl browser_manage --local --payload '{"operation":"attach","provider":"desktop","providerOptions":{"appId":"com.apple.TextEdit","backgroundKeyboard":true}}'
mearl tab_list --browser '<browserId>'
mearl page_press --browser '<browserId>' --payload '{"tabId":1,"key":"a","modifiers":["Shift"],"observe":false}'
```

</details>

<details>
<summary>Building from source</summary>

Run `pnpm install --frozen-lockfile && npm pack` on macOS with Swift command-line tools to build universal macOS binaries plus Windows/Linux helpers, then verify with `node tests/verify-package.mjs <archive>`. On Windows/Linux run `pnpm build && npm pack --ignore-scripts`. Run `node tests/verify-background-keyboard.mjs` in a macOS desktop session to test dual-window background key routing.

</details>

Source code is available under the [Apache-2.0 license](LICENSE). See the [publishing guide](https://github.com/mearlhq/provider-desktop/blob/main/RELEASING.md).
