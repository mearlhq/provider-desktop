# Desktop App Provider

[简体中文](README.md) | [English](README.en.md)

Use Mearl to control native macOS, Windows, and Linux apps. Each app instance has a `browserId`. Each accessible window has a `tabId`.

## Installation

The shared archive includes macOS Universal 2, Windows, and Linux helpers. Installation requires Node.js 20.18 or later and Mearl 3.5.0 or later.

```sh
npx @mearl/setup provider install @mearl/provider-desktop
```

- **macOS 14 or later.** Allow the Mearl host in System Settings under Privacy & Security → Accessibility. Screenshots and previews also require Screen Recording permission. Identify an app by its bundle ID, such as `com.apple.calculator`. If multiple processes share a bundle ID, choose the process in the app picker or attach by `pid:<number>`.
- **Windows.** Run the host as the signed-in user on an interactive desktop. Identify an app by its executable name or a local absolute path. The helper uses the built-in Windows PowerShell and UI Automation. The available windows depend on the user's session and process privileges.
- **Linux.** Start Mearl from the signed-in user's graphical session so it inherits the desktop's D-Bus and display environment. Launching requires system Python 3.9 or later and PyGObject. Native control requires AT-SPI. On Debian and Ubuntu, run `sudo apt install at-spi2-core python3-gi gir1.2-atspi-2.0`. On X11, install `python3-xlib` for additional actions. Launch with an installed `.desktop` ID, executable name, or absolute path. Use `pid:<number>` to attach to a running app.

Browser Manager lists installed macOS and Linux apps and running Windows or Linux apps. It also accepts a manually entered app identifier.

```sh
mearl browser_manage --local --payload '{"operation":"launch","provider":"desktop","providerOptions":{"appId":"com.apple.calculator"}}'
mearl tab_list --browser '<browserId>'
mearl page_snapshot --browser '<browserId>' --payload '{"tabId":1}'
mearl page_click --browser '<browserId>' --payload '{"tabId":1,"selector":"<snapshot @eN>"}'
```

Use `browser_manage attach` to connect to a running app. Use `detach` to keep it running. Use `close` to ask a connected app launched by the provider to quit. Use `tab_close` to close one window. When a confirmation opens, refresh the window list or snapshot before acting on it.

### Launch Chrome on a remote Linux desktop

Use the Connector running in the signed-in user's graphical session to start Chrome through its installed desktop entry. Chrome uses the entry's configuration and user profile.

```sh
mearl browser_manage --connector '<connector>' --payload '{"operation":"launch","provider":"desktop","providerOptions":{"appId":"google-chrome.desktop","background":false}}'
mearl browser_list --connector '<connector>'
```

Launch returns `running_disconnected` when the process is still running and AT-SPI control is unavailable. Find the Chrome extension instance on the same Connector to control web pages. A launcher can hand over the request to an existing instance and exit before Mearl identifies the resulting process. Check the browser list or desktop App picker before retrying. After fixing an AT-SPI initialization problem, restart Mearl from the graphical session and attach to the native app.

## Actions and focus

- `page_snapshot` in `full` mode reads the macOS accessibility, Windows UI Automation, or Linux AT-SPI tree. Accessible menus, drop-downs, modal controls, and file choosers use regular control refs. Take another snapshot after opening a menu.
- `page_click` invokes accessible controls by ref. For screenshot coordinates, `auto` attempts a structured action first. Physical clicks require the target window in the foreground and the click point unobstructed.
- `page_type` writes to editable controls. `page_scroll` uses the vertical scrolling interface exposed by the app. Choose a scroll container by ref when several are present.
- `page_wait` accepts a ref, text, or a duration. `page_press` supports common keys and can use macOS accessibility confirm and cancel actions where available. Physical keyboard input and drags require the target window in the foreground. Coordinate drags also require a current screenshot.
- macOS launches apps in the background by default and uses accessibility actions when available. When physical clicks, keys, or drags are required, the provider tries to raise the window for the given `tabId` and checks focus before sending input. Screenshot coordinates must still match the current window position. The menu bar item can pause and resume actions. Snapshots and the preview remain available while paused. Choose Show Window Preview to capture the last controlled window. Closing the preview stops capture.
- On Windows, the default launch requests a minimized app window. Applications can handle that request differently. Window screenshots use system window capture and depend on the app's rendering support.
- On Linux, AT-SPI supports window enumeration, snapshots, control clicks, typing, and scrolling on X11 and Wayland. Background actions and window closing depend on what the app exposes. The default launch does not request activation. The desktop and app decide whether the new window takes focus.
- X11 screenshots and physical input require an EWMH-compatible window manager. Screenshots use Composite. Physical input requires XTEST and the target window in the foreground. On Wayland, use `@eN` control refs. Screenshot and physical input actions return an unsupported-action message.

Structured action coverage depends on the app's accessibility implementation. Windows, Intel Macs, and first-run permission prompts on a fresh macOS account still need device verification.

## Building the archive

Run `pnpm install --frozen-lockfile` and `npm pack` on a Mac with the Swift command-line tools. The pack step builds both macOS architectures, preserves the helper's execute permissions, and includes the Windows and Linux helpers. Run `node tests/verify-package.mjs <archive>` to check the files, architectures, and macOS signature. On Windows and Linux, run `pnpm build` and then `npm pack --ignore-scripts` to create an archive for use on that platform.

The macOS helper is ad hoc signed. Verify managed-device distribution policies in the target environment.

Source code is available under the [Apache-2.0 license](LICENSE). See the [publishing guide](https://github.com/mearlhq/provider-desktop/blob/main/RELEASING.md).
