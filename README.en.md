# Desktop App Provider

[![Mearl GitHub Stars](https://img.shields.io/github/stars/mearlhq/mearl?style=social&label=Mearl)](https://github.com/mearlhq/mearl)
[![npm](https://img.shields.io/npm/v/@mearl/provider-desktop?color=2563eb)](https://www.npmjs.com/package/@mearl/provider-desktop)
[![npm downloads](https://img.shields.io/npm/dm/@mearl/provider-desktop?color=2563eb)](https://www.npmjs.com/package/@mearl/provider-desktop)
[![CI](https://github.com/mearlhq/provider-desktop/actions/workflows/ci.yml/badge.svg)](https://github.com/mearlhq/provider-desktop/actions/workflows/ci.yml)
[![License](https://img.shields.io/github/license/mearlhq/provider-desktop?color=64748b)](LICENSE)

[简体中文](README.md) · [English](README.en.md) · [Mearl](https://github.com/mearlhq/mearl/blob/main/README.en.md) · [Installation](https://mearlhq.github.io/mearl/en/installation.html)

Official desktop app provider for [Mearl](https://github.com/mearlhq/mearl) to control native macOS, Windows, and Linux apps. Each app instance has a `browserId`. Each accessible window has a `tabId`.

## Installation

The shared archive includes macOS Universal 2, Windows, and Linux helpers. Installation requires Node.js 20.18 or later and Mearl 3.5.0 or later.

```sh
npx @mearl/setup provider install @mearl/provider-desktop
```

- **macOS 14 or later.** Allow the Mearl host in System Settings under Privacy & Security → Accessibility. Screenshots and previews also require Screen Recording permission. Identify an app by its bundle ID, such as `com.apple.calculator`. If multiple processes share a bundle ID, choose the process in the app picker or attach by `pid:<number>`.
- **Windows.** Run the host as the signed-in user on an interactive desktop. Identify an app by its executable name or a local absolute path. The helper uses the built-in Windows PowerShell and UI Automation. The available windows depend on the user's session and process privileges.
- **Linux.** Run Mearl as the signed-in desktop user. When started inside the graphical session, it inherits the display and D-Bus environment directly; when started from a non-graphical process for the same user (such as a background service or SSH), the helper automatically discovers the active graphical session's display, D-Bus, and proxy environment and avoids leaking ephemeral task-scoped `TMPDIR` values into launched desktop apps. Launching requires system Python 3.9 or later and PyGObject. Native control requires AT-SPI. On Debian and Ubuntu, run `sudo apt install at-spi2-core python3-gi gir1.2-atspi-2.0`. On X11, install `python3-xlib` for additional actions (and `xclip` for clipboard-based file uploads). Launch with an installed `.desktop` ID, executable name, or absolute path. Use `pid:<number>` to attach to a running app.

Browser Manager lists installed macOS and Linux apps and running Windows or Linux apps. It also accepts a manually entered app identifier.

```sh
mearl browser_manage --local --payload '{"operation":"launch","provider":"desktop","providerOptions":{"appId":"com.apple.calculator"}}'
mearl tab_list --browser '<browserId>'
mearl page_snapshot --browser '<browserId>' --payload '{"tabId":1}'
mearl page_click --browser '<browserId>' --payload '{"tabId":1,"selector":"<snapshot @eN>"}'
```

Use `browser_manage attach` to connect to a running app. Use `detach` to keep it running. Use `close` to ask a connected app launched by the provider to quit. Use `tab_close` to close one window. When a confirmation opens, refresh the window list or snapshot before acting on it.

### Launch Chrome on a remote Linux desktop

Use the Connector running as the signed-in desktop user to start Chrome through its installed desktop entry. Chrome uses the entry's configuration and user profile.

```sh
mearl browser_manage --connector '<connector>' --payload '{"operation":"launch","provider":"desktop","providerOptions":{"appId":"google-chrome.desktop","background":false}}'
mearl browser_list --connector '<connector>'
```

Launch returns `running_disconnected` when the process is still running and AT-SPI control is unavailable. Find the Chrome extension instance on the same Connector to control web pages. A launcher can hand over the request to an existing instance and exit before Mearl identifies the resulting process. Check the browser list or desktop App picker before retrying. After fixing an AT-SPI initialization problem, restart Mearl from the graphical session and attach to the native app.

If that Chrome instance has remote debugging enabled, use `browser_manage attach` with the `cdp` provider on the same Connector. Use the returned `browserId` for web actions. The connection uses the sign-in state of that Chrome profile.

## Actions and focus

- `page_snapshot` in `full` mode reads the macOS accessibility, Windows UI Automation, or Linux AT-SPI tree. Accessible menus, drop-downs, modal controls, and file choosers use regular control refs. Take another snapshot after opening a menu. Supports optional `ocr: "auto" | "always" | "off"` (default `auto`): when the accessibility tree is sparse or contains a large childless custom-rendered container (e.g. Canvas or Flutter), the helper runs native OCR fallback (Apple Vision `VNRecognizeTextRequest` on macOS, WinRT `Windows.Media.Ocr.OcrEngine` on Windows, optional `tesseract` on X11 Linux), deduplicates against existing accessibility text bounds, assigns clickable `@eN` (`ocr_text`) refs to missed text, and reports `source: "ax+ocr"`.
- `page_click` invokes accessible controls by ref. For OCR-generated `@eN` refs, it verifies the window bounds have not changed since snapshot, resolves the text center, tries structured hit-testing first in `auto` mode, and falls back to foreground mouse click (or pass `clickMode: "mouse"` directly); `page_drag` also accepts OCR `@eN` endpoints. For screenshot coordinates, `auto` attempts a structured action first. Physical clicks require the target window in the foreground and the click point unobstructed.
- `page_type` writes to editable controls. `page_scroll` uses the vertical scrolling interface exposed by the app. Choose a scroll container by ref when several are present.
- `page_wait` accepts a ref, text, or a duration. `page_press` supports common keys and can use macOS accessibility confirm and cancel actions where available. Physical keyboard input and drags require the target window in the foreground. Coordinate drags also require a current screenshot.
- `page_upload` pastes 1–32 local files (via `files` or `filePaths`) into the target `@eN` control. It raises the target window, focuses the control, stages the files on the system clipboard, and sends paste (`Cmd+V` on macOS, writing file URLs plus PNG/TIFF image data for a single image and restoring the previous clipboard if unchanged after paste; `CF_HDROP` plus `Ctrl+V` on Windows; `text/uri-list` via `xclip` plus `Ctrl+V` on X11 Linux, unavailable on Wayland). Whether the app attaches files or embeds pasted images depends on the target app's clipboard paste support.
- Desktop apps use Mearl's standard control session model, supporting `session_manage` with `new`, `handoff`, `resume`, and `end`. During `handoff`, agent actions in that session are paused so a human can review or confirm sensitive actions directly in the native window before resuming. On macOS, the Mearl menu bar item can also pause and resume local actions (including `page_upload`).
- macOS launches apps in the background by default and uses accessibility actions when available. When physical clicks, keys, or drags are required, the provider tries to raise the window for the given `tabId` and checks focus before sending input. Screenshot coordinates must still match the current window position. The menu bar item can pause and resume actions. Snapshots and the preview remain available while paused. Choose Show Window Preview to capture the last controlled window. Closing the preview stops capture.
- On Windows, the default launch requests a normal-sized window without activating it; applications can handle that request differently. Use `background: false` to bring an app to the foreground, and restore minimized windows before taking screenshots or using coordinates. `page_type` prefers background writes via UI Automation or native edit-control messages, and restores the previous foreground window when keyboard fallback temporarily takes focus. Window screenshots use system window capture and depend on the app's rendering support.
- On Linux, AT-SPI supports window enumeration, snapshots, control clicks, typing, and scrolling on X11 and Wayland. A snapshot containing only the window frame includes `warnings`. Use the browser extension or CDP to read web page content. Background actions and window closing depend on what the app exposes. The default launch does not request activation. The desktop and app decide whether the new window takes focus.
- X11 window screenshots and physical input require an EWMH-compatible window manager and a unique X11 match for the AT-SPI window. Screenshots use Composite. Physical input requires XTEST and the target window in the foreground; `page_upload` also requires `xclip`. On Wayland, use `@eN` control refs. Screenshot, file upload, and physical input actions return an unsupported-action message.

Structured action coverage depends on the app's accessibility implementation. Launch, non-activating background launch, attach, snapshots, structured and mouse clicks, native edit-control background typing, keyboard typing, shortcuts, occluded and foreground screenshots, drags, background scrolling, minimized guards and restore, modal dialogs, and window closing have been verified on Windows Server 2022 (foreground focus restoration on keyboard fallback, Windows 11 desktop apps, and live `page_upload` paste behavior still need additional device verification); Intel Macs, first-run permission prompts on a fresh macOS account, and live `page_upload` paste flows across real desktop apps still need device verification.

### Background keystrokes on macOS

Set `providerOptions.backgroundKeyboard: true` on `launch` or `attach` to send `page_press` keystrokes in the background for that attachment. The `background` option controls launch separately. Detach before changing the keyboard option for an attached app.

```sh
mearl browser_manage --local --payload '{"operation":"attach","provider":"desktop","providerOptions":{"appId":"com.apple.TextEdit","backgroundKeyboard":true}}'
mearl tab_list --browser '<browserId>'
mearl page_press --browser '<browserId>' --payload '{"tabId":1,"key":"a","modifiers":["Shift"],"observe":false}'
```

The provider verifies the window identified by `tabId`. If a background app needs to switch its own keyboard window, the provider verifies the switch, sends the keystroke, and restores the previous window. It fails before dispatch if the window cannot be confirmed, is minimized, or would require switching windows in the foreground app. Background dispatch never falls back to foreground input. `dispatchMode: "backgroundKeyboard"` reports that the events were posted to the target process. The app handles those events asynchronously. Check the window state to verify their effect.

## Building the archive

Run `pnpm install --frozen-lockfile` and `npm pack` on a Mac with the Swift command-line tools. The pack step builds both macOS architectures, preserves the helper's execute permissions, and includes the Windows and Linux helpers. Run `node tests/verify-package.mjs <archive>` to check the files, architectures, and macOS signature. On Windows and Linux, run `pnpm build` and then `npm pack --ignore-scripts` to create an archive for use on that platform.

After building, run `node tests/verify-background-keyboard.mjs` in a macOS desktop session with Accessibility permission to verify routing between two windows. The test temporarily opens two fixture apps.

The macOS helper is ad hoc signed. Verify managed-device distribution policies in the target environment.

Source code is available under the [Apache-2.0 license](LICENSE). See the [publishing guide](https://github.com/mearlhq/provider-desktop/blob/main/RELEASING.md).
