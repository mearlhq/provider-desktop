<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="https://img.alicdn.com/imgextra/i1/O1CN01ZPbshEjbj3K2R3g7_!!6000000005140-49-tps-1200-471.webp" />
  <img src="https://img.alicdn.com/imgextra/i1/O1CN01UMyZ5wAHgbD2R3g7_!!6000000005261-49-tps-1200-471.webp" width="460" alt="Mearl Desktop App Provider" />
</picture>

<h1>Mearl Desktop App Provider</h1>

<p><strong>让 AI Agent 直接操作 macOS、Windows 和 Linux 原生桌面应用。</strong></p>

<p>
  <a href="https://github.com/mearlhq/mearl"><img src="https://img.shields.io/github/stars/mearlhq/mearl?style=social&label=Mearl" alt="Mearl GitHub Stars" /></a>
  <a href="https://www.npmjs.com/package/@mearl/provider-desktop"><img src="https://img.shields.io/npm/v/@mearl/provider-desktop?color=2563eb" alt="npm version" /></a>
  <a href="https://www.npmjs.com/package/@mearl/provider-desktop"><img src="https://img.shields.io/npm/dm/@mearl/provider-desktop?color=2563eb" alt="npm downloads" /></a>
  <a href="https://github.com/mearlhq/provider-desktop/actions/workflows/ci.yml"><img src="https://github.com/mearlhq/provider-desktop/actions/workflows/ci.yml/badge.svg" alt="CI" /></a>
  <a href="LICENSE"><img src="https://img.shields.io/github/license/mearlhq/provider-desktop?color=64748b" alt="Apache-2.0 License" /></a>
</p>

<p>
  <b>简体中文</b> ·
  <a href="README.en.md">English</a> ·
  <a href="https://github.com/mearlhq/mearl">Mearl 主仓</a> ·
  <a href="https://mearlhq.github.io/mearl/installation.html">安装指南</a>
</p>

</div>

[Mearl](https://github.com/mearlhq/mearl) 官方桌面 App Provider：

- **三端原生接入**：内置 macOS（Universal 2）、Windows 和 Linux helper，复用同一套 Mearl 命令；每个 App 实例对应一个 `browserId`，每个窗口对应一个 `tabId`。
- **无障碍树 + 系统 OCR 补盲**：优先通过系统无障碍树（Accessibility / UI Automation / AT-SPI）读取控件并执行静默后台操作；遇到 Canvas、Flutter 等自绘界面时自动调用系统 OCR 补盲并分配可点击 `@eN` 引用。
- **随时暂停与人工接管**：支持标准 `session_manage` 人工 `handoff` / `resume`，macOS 菜单栏可随时暂停操作或打开实时窗口预览。

## 快速开始

### 1. 安装

需要 Node.js ≥ 20.18 与 [Mearl](https://github.com/mearlhq/mearl) ≥ 3.5.0：

```sh
npx @mearl/setup provider install @mearl/provider-desktop
```

### 2. 交给你的 Agent

在 **Claude Code、Codex、Antigravity、WorkBuddy** 等 Agent 中直接提需求即可，Agent 会自动列出已安装或运行中的 App 并引导缺失权限：

- 「用 Mearl 打开系统计算器，算一下 128 × 64 并把结果发给我。」
- 「用 Mearl 接入我当前打开的桌面客户端，截一张主窗口图并帮我检查按钮文案。」
- 「帮我把这份 PDF 粘贴上传到当前聊天窗口，发送前先 `handoff` 让我确认一下。」

> 也可在 **Mearl 浏览器管理器** 中直接选择已安装的 macOS / Linux App 或运行中的 Windows / Linux App。

## 平台能力总览

| 平台 | 底层通道 | 核心能力 |
| --- | --- | --- |
| macOS 14+ | Accessibility + Apple Vision OCR | 后台启动与点击、无障碍树 + OCR `@eN`、输入、快捷键与后台按键、拖拽、截图、剪贴板粘贴上传、菜单栏暂停/预览 |
| Windows | UI Automation + WinRT OCR | 启动与接入、无障碍树 + OCR `@eN`、后台写入、快捷键、拖拽、截图、剪贴板粘贴上传 |
| Linux（X11 / Wayland） | AT-SPI（X11 可选 `tesseract` / `xclip`） | 窗口枚举、无障碍树 `@eN` 点击/输入/滚动；X11 另支持截图、物理键鼠输入、OCR 与剪贴板粘贴上传 |

## 进阶说明

<details>
<summary>各平台首次授权与环境说明（macOS / Windows / Linux）</summary>

- **macOS 14+**：允许运行 Provider 的宿主访问「隐私与安全性 → 辅助功能」（截图和预览还需屏幕录制权限）。用 Bundle ID 选择 App（如 `com.apple.calculator`）；同一 Bundle ID 有多实例时在选择器里选进程，或用 `pid:<数字>` 接入。
- **Windows**：在当前登录用户的交互式桌面运行 Mearl，用 exe 名称或本地绝对路径接入。使用随系统提供的 Windows PowerShell 和 UI Automation；普通权限进程可操作同一用户、同一权限级别的 App。
- **Linux**：以当前登录的桌面用户运行 Mearl（在后台服务或 SSH 启动时会自动探测当前活跃图形会话的显示、D-Bus 与代理环境，不泄露临时 `TMPDIR`）。启动需要系统 Python 3.9+ 和 PyGObject，原生控制需要 AT-SPI；Debian / Ubuntu 可运行 `sudo apt install at-spi2-core python3-gi gir1.2-atspi-2.0`（X11 下可额外安装 `python3-xlib`、`xclip` 与 `tesseract`）。用 `.desktop` ID、可执行文件名、绝对路径或 `pid:<数字>` 接入。

</details>

<details>
<summary>动作行为、焦点规则与平台验证边界</summary>

- `page_snapshot`：`full` 模式读取系统无障碍树，支持 `ocr: "auto" | "always" | "off"`（默认 `auto`），无障碍树稀疏或存在自绘容器时自动调用系统 OCR 补盲并分配 `@eN`（`ocr_text`）引用，返回 `source: "ax+ocr"`。
- `page_click` / `page_hover` / `page_drag`：通过 `@eN` 或截图坐标执行控件动作；`page_click` 支持 `button`（`left` / `right` / `middle`）、`clickCount`（1–3，如双击）与 `modifiers`（修饰键组合点击），`page_hover` 移动光标触发悬停态。OCR 生成的 `@eN` 会换算坐标并在 `auto` 模式下优先探测下方控件静默点击，未命中（或指定右键/双击/修饰键）再回退到前台物理点击（窗口移动或缩放会自动拒绝以防误点）。物理点击、悬停、按键和拖动要求目标窗口在前台且无遮挡。
- `page_type` / `page_scroll` / `page_wait` / `page_press`：写入可编辑控件（支持 `@eN` 或 `:focus`；macOS / Windows 在非 AX/UIA 可写焦点上自动回退到前台输入，Linux `:focus` 需当前聚焦控件暴露 AT-SPI 可编辑文本接口）、操作纵向与横向滚动容器（`up` / `down` / `left` / `right` / `top` / `bottom`）、等待文本或状态变化及发送常用键。启动或接入 Electron / CEF 应用时，若进程开启了 `--remote-debugging-port`（或传入 `cdpPort`），会自动校验并在 `browser.details.cdpPort` 暴露给 Mearl CDP 通道。
- `page_upload`：向 `@eN` 目标控件粘贴 1–32 个本地文件（macOS 为 `Cmd+V` 并在粘贴后尽量恢复剪贴板，Windows 为 `CF_HDROP` + `Ctrl+V`，Linux X11 需 `xclip` + `Ctrl+V`，Wayland 不可用）。
- **后台与焦点**：macOS 默认后台启动并优先走无障碍动作，菜单栏可随时暂停/恢复或开启窗口预览；Windows 默认非激活后台启动，前台交互可用 `background: false`；Linux X11 截图需 Composite、物理输入需 XTEST，Wayland 下仅支持 `@eN` 结构化操作。
- **验证状态**：Windows Server 2022 已完成大部分原生动作验证（键盘回退焦点恢复、Windows 11 桌面 App 及各平台 `page_upload` 真机粘贴、Intel Mac 与 macOS 首次授权链路仍待更多真机验证）。

</details>

<details>
<summary>手动 CLI 示例、远程启动 Linux Chrome 与 macOS 后台按键</summary>

基础 CLI 流程：

```sh
mearl browser_manage --local --payload '{"operation":"launch","provider":"desktop","providerOptions":{"appId":"com.apple.calculator"}}'
mearl tab_list --browser '<browserId>'
mearl page_snapshot --browser '<browserId>' --payload '{"tabId":1}'
mearl page_click --browser '<browserId>' --payload '{"tabId":1,"selector":"<快照中的 @eN>"}'
```

`attach` 接入已运行 App，`detach` 保留 App，`close` 请求退出由 Provider 启动的 App，`tab_close` 关闭选定窗口。

**远程启动 Linux 桌面 Chrome**：

```sh
mearl browser_manage --connector '<connector>' --payload '{"operation":"launch","provider":"desktop","providerOptions":{"appId":"google-chrome.desktop","background":false}}'
mearl browser_list --connector '<connector>'
```

若返回 `running_disconnected`，可通过同一 Connector 查找 Chrome 扩展实例，或开启远程调试后用 `cdp` 接入。

**macOS 后台按键**（与 `background` 启动选项独立，修改前先 `detach`，无前台回退）：

```sh
mearl browser_manage --local --payload '{"operation":"attach","provider":"desktop","providerOptions":{"appId":"com.apple.TextEdit","backgroundKeyboard":true}}'
mearl tab_list --browser '<browserId>'
mearl page_press --browser '<browserId>' --payload '{"tabId":1,"key":"a","modifiers":["Shift"],"observe":false}'
```

</details>

<details>
<summary>从源码构建</summary>

在安装 Swift 命令行工具的 Mac 上运行 `pnpm install --frozen-lockfile` 和 `npm pack`（会编译并临时签入两个 macOS 架构并打包三端 helper），用 `node tests/verify-package.mjs <归档路径>` 验证；Windows 和 Linux 可运行 `pnpm build && npm pack --ignore-scripts`。macOS 图形会话下可运行 `node tests/verify-background-keyboard.mjs` 验证双窗口后台按键。

</details>

源码采用 [Apache-2.0](LICENSE) 许可证。[发布流程](https://github.com/mearlhq/provider-desktop/blob/main/RELEASING.md)。
