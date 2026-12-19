# 桌面 App Provider

[![Mearl GitHub Stars](https://img.shields.io/github/stars/mearlhq/mearl?style=social&label=Mearl)](https://github.com/mearlhq/mearl)
[![npm](https://img.shields.io/npm/v/@mearl/provider-desktop?color=2563eb)](https://www.npmjs.com/package/@mearl/provider-desktop)
[![npm downloads](https://img.shields.io/npm/dm/@mearl/provider-desktop?color=2563eb)](https://www.npmjs.com/package/@mearl/provider-desktop)
[![CI](https://github.com/mearlhq/provider-desktop/actions/workflows/ci.yml/badge.svg)](https://github.com/mearlhq/provider-desktop/actions/workflows/ci.yml)
[![License](https://img.shields.io/github/license/mearlhq/provider-desktop?color=64748b)](LICENSE)

[简体中文](README.md) · [English](README.en.md) · [Mearl 主仓](https://github.com/mearlhq/mearl) · [安装指南](https://mearlhq.github.io/mearl/installation.html)

[Mearl](https://github.com/mearlhq/mearl) 官方桌面 App Provider，用于控制 macOS、Windows 和 Linux 原生应用。每个 App 实例有一个 `browserId`，每个可访问的窗口有自己的 `tabId`。

## 安装和接入

发行包包含 macOS Universal 2、Windows 和 Linux helper。安装需要 Node.js 20.18 或更新版本及 Mearl 3.5.0 或更新版本。

```sh
npx @mearl/setup provider install @mearl/provider-desktop
```

- **macOS 14 或更新版本**。允许运行 Provider 的宿主访问「隐私与安全性 → 辅助功能」。截图和预览还需要屏幕录制权限。可用 Bundle ID 选择 App，例如 `com.apple.calculator`。同一个 Bundle ID 有多个实例时，在 App 选择器里选对应的进程，或用 `pid:<数字>` 接入。
- **Windows**。在当前登录用户的交互式桌面运行 Mearl。用 exe 名称或本地绝对路径接入 App。Windows helper 使用随系统提供的 Windows PowerShell 和 UI Automation。普通权限进程可操作同一用户、同一权限级别的 App。系统安全桌面和权限更高的窗口由 Windows 管理。
- **Linux**。以当前登录的桌面用户运行 Mearl；在图形会话内运行时直接继承显示与 D-Bus 环境，从同一用户的后台服务或 SSH 等非图形进程运行时，helper 会自动探测当前活跃图形会话的显示、D-Bus 与代理环境，并避免把任务级临时 `TMPDIR` 传给已启动的桌面 App。启动需要系统 Python 3.9+ 和 PyGObject，原生控制需要 AT-SPI。在 Debian 或 Ubuntu 上可运行 `sudo apt install at-spi2-core python3-gi gir1.2-atspi-2.0`。X11 下可额外安装 `python3-xlib`（文件粘贴上传另需 `xclip`）。用已安装的 `.desktop` ID、可执行文件名或绝对路径启动 App，用 `pid:<数字>` 接入运行中的 App。

浏览器管理器可选择已安装的 macOS 和 Linux App，以及正在运行的 Windows 或 Linux App，也可手动填写。CLI 示例使用 macOS App 的 Bundle ID。

```sh
mearl browser_manage --local --payload '{"operation":"launch","provider":"desktop","providerOptions":{"appId":"com.apple.calculator"}}'
mearl tab_list --browser '<browserId>'
mearl page_snapshot --browser '<browserId>' --payload '{"tabId":1}'
mearl page_click --browser '<browserId>' --payload '{"tabId":1,"selector":"<快照中的 @eN>"}'
```

用 `browser_manage attach` 接入已运行的 App。`detach` 保留 App。`close` 请求退出由 Provider 启动且已接入的 App。`tab_close` 向选定窗口发送关闭请求。App 打开确认窗口时，先重新枚举窗口或获取快照，再处理确认。

### 远程启动 Linux 桌面上的 Chrome

通过以当前登录桌面用户运行的 Connector，启动 Chrome 的已安装桌面项。Chrome 沿用该启动项的配置和用户 profile。

```sh
mearl browser_manage --connector '<connector>' --payload '{"operation":"launch","provider":"desktop","providerOptions":{"appId":"google-chrome.desktop","background":false}}'
mearl browser_list --connector '<connector>'
```

进程仍在运行、但暂时无法通过 AT-SPI 接入时，启动返回 `running_disconnected`。通过同一个 Connector 查找 Chrome 的扩展实例来操作网页。如果启动器把请求转给已有实例后退出，Mearl 可能无法确认目标进程。此时先查看浏览器列表或桌面 App 列表再决定是否重试。修复 AT-SPI 初始化问题后，从图形会话重新启动 Mearl，再接入原生 App。

如果这份 Chrome 已开启远程调试，也可以在同一个 Connector 上用 `browser_manage attach` 选择 `cdp` 接入。网页操作使用接入结果的 `browserId`，沿用该 Chrome profile 的登录态。

## 操作与焦点

- `page_snapshot` 的 `full` 模式读取 macOS 无障碍树、Windows UI Automation 树或 Linux AT-SPI 树。可访问的菜单项、下拉框、弹窗和文件选择器使用普通控件引用。菜单打开后重新获取快照来查找菜单项。支持可选参数 `ocr: "auto" | "always" | "off"`（默认 `auto`）：当无障碍树稀疏或存在无子节点的自绘容器（如 Canvas、Flutter 等）时，自动调用系统 OCR 补盲（macOS 使用原生 Vision `VNRecognizeTextRequest`，Windows 使用 WinRT `Windows.Media.Ocr.OcrEngine`，Linux 在 X11 且安装 `tesseract` 时启用），过滤已有无障碍节点覆盖区域后为遗漏文本分配 `@eN`（`ocr_text`）并返回 `source: "ax+ocr"`。
- `page_click` 通过 `@eN` 调用控件支持的动作；对于 OCR 生成的 `@eN` 引用，也会直接换算窗口坐标，先在 `auto` 模式下探测下方无障碍控件尝试静默点击，未命中再回退到前台物理点击（也可显式传 `clickMode: "mouse"`），若窗口自快照后移动或缩放会自动拒绝以防误点；`page_drag` 同样支持 OCR `@eN` 端点。使用截图坐标时，`auto` 模式优先尝试结构化操作。物理点击要求目标窗口在前台，且点击位置无遮挡。
- `page_type` 写入可编辑控件。`page_scroll` 使用控件暴露的垂直滚动条。多处可滚动时，用 `@eN` 指定控件或滚动容器。
- `page_wait` 可等待文本、快照引用的状态或指定时长。`page_press` 支持常用键，可用 macOS 的确认或取消无障碍动作处理部分窗口。物理按键和拖动要求目标窗口在前台。坐标拖动也需要当前窗口的截图。
- `page_upload` 支持向 `@eN` 对应的目标控件粘贴本地文件（通过 `files` 或 `filePaths` 传入 1–32 个本地文件）。操作会将目标窗口带到前台并聚焦该控件，通过系统剪贴板写入文件并触发粘贴（macOS 为 `Cmd+V`，并在单张图片时同时写入文件 URL 与 PNG/TIFF 图像数据，粘贴后若剪贴板未变化则自动恢复原内容；Windows 通过 `CF_HDROP` 剪贴板格式并发送 `Ctrl+V`；Linux 仅在 X11 且安装 `python3-xlib`、`XTEST` 和 `xclip` 时可用，通过 `text/uri-list` 并发送 `Ctrl+V`，Wayland 下不可用）。实际接收附件或粘贴图片的效果取决于目标 App 本身对剪贴板粘贴的支持。
- 桌面 App 遵循 Mearl 标准控制会话模型，支持通过 `session_manage` 执行 `new`、`handoff`、`resume` 和 `end`。进入 `handoff` 后，该会话内的 Agent 动作会被暂停，由用户直接在原生窗口内核对或确认敏感操作，恢复后再由 Agent 继续执行。macOS 上也可随时通过 Mearl 菜单栏暂停或恢复本地操作（含 `page_upload`）。
- macOS 默认后台启动并优先使用无障碍动作。需要物理点击、按键或拖动时，Provider 会尝试将对应的 `tabId` 窗口带到前台，检查焦点后再发送输入。截图坐标还需要匹配当前窗口位置。Mearl 菜单栏可以暂停或恢复操作，暂停期间仍可读取快照和查看预览。选择「显示窗口预览」才会采集最近操作的窗口，关闭小窗即停止采集。
- Windows 默认请求以非激活方式在后台启动正常尺寸窗口，具体表现取决于 App；需要操作可见前台窗口时可用 `background: false` 启动，或将最小化窗口还原后再截图或使用坐标。`page_type` 优先通过 UI Automation 或原生编辑控件消息在后台写入；必须回退到键盘输入时会临时切到目标窗口并在完成后尽量恢复原前台窗口。Windows 截图由 App 响应系统窗口捕获请求，部分硬件渲染应用可能返回空白。
- Linux 在 X11 和 Wayland 下都可通过 AT-SPI 枚举窗口、读取结构、点击控件、输入和滚动。快照只包含窗口框架时会返回 `warnings`，可通过浏览器扩展或 CDP 读取网页内容。后台操作和关闭窗口取决于 App 暴露的动作。默认启动不请求前台激活，窗口是否抢焦点由桌面环境和 App 决定。
- X11 的窗口截图和物理键鼠输入都需要兼容 EWMH 的窗口管理器，并需要把 AT-SPI 窗口匹配到唯一的 X11 窗口。截图需要 Composite 扩展，物理输入需要 XTEST，且要求目标窗口已在前台；`page_upload` 另需 `xclip`。Wayland 下可继续使用 `@eN` 操作，截图、文件粘贴上传和物理键鼠动作会返回不支持的提示。

自绘控件的结构化覆盖取决于 App 提供的无障碍信息。Windows Server 2022 上已完成启动、非激活后台启动、接入、快照、结构化与物理点击、原生编辑控件后台写入、键盘输入、快捷键、后台与前台截图、拖拽、后台滚动、最小化拦截与还原、模态确认弹窗及窗口关闭的验证（键盘回退时的焦点恢复、Windows 11 桌面 App 表现及 `page_upload` 真机粘贴表现仍待额外真机验证）；Intel Mac、macOS 新用户首次授权以及各平台 `page_upload` 的真实桌面 App 粘贴链路仍待完整真机验证。

### macOS 后台按键

在 `launch` 或 `attach` 时设置 `providerOptions.backgroundKeyboard: true`，使该实例的 `page_press` 使用后台键盘输入。该选项与控制启动行为的 `background` 独立。修改已接入实例的选项前，先 `detach`。

```sh
mearl browser_manage --local --payload '{"operation":"attach","provider":"desktop","providerOptions":{"appId":"com.apple.TextEdit","backgroundKeyboard":true}}'
mearl tab_list --browser '<browserId>'
mearl page_press --browser '<browserId>' --payload '{"tabId":1,"key":"a","modifiers":["Shift"],"observe":false}'
```

Provider 会核验 `tabId` 对应的窗口。当后台 App 需要在自己的窗口之间切换键盘焦点时，Provider 会先验证切换，再发送按键，随后恢复原窗口。目标无法确认、窗口已最小化，或切换会涉及当前前台 App 的其他窗口时，操作会在发送前失败。此模式没有前台回退。`dispatchMode: "backgroundKeyboard"` 表示按键事件已通过 Quartz 向目标进程派发。App 异步处理这些事件，实际效果请通过窗口状态核验。

## 从源码构建

在安装 Swift 命令行工具的 Mac 上运行 `pnpm install --frozen-lockfile` 和 `npm pack`。打包会编译并签入两个 macOS 架构，保留 helper 的可执行权限，并将 Windows 和 Linux helper 放进同一归档。用 `node tests/verify-package.mjs <归档路径>` 验证文件、架构和本地签名。Windows 和 Linux 上可运行 `pnpm build` 生成本机产物，再运行 `npm pack --ignore-scripts` 打包本机使用的归档。

构建后，在已授予辅助功能权限的 macOS 图形会话中运行 `node tests/verify-background-keyboard.mjs`，验证双窗口的后台按键路由。测试会临时打开两个测试 App。

macOS helper 使用临时签名。受管 Mac 的签名和分发策略需在目标环境验证。

源码采用 [Apache-2.0](LICENSE) 许可证。[发布流程](https://github.com/mearlhq/provider-desktop/blob/main/RELEASING.md)。
