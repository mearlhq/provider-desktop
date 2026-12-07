# 桌面 App Provider

[简体中文](README.md) | [English](README.en.md)

在 macOS 上通过 Mearl 打开或接入原生 App。每个 App 实例有一个 `browserId`，每个可访问的窗口有自己的 `tabId`。

## 安装和使用

需要 macOS 14 或更高版本、Swift 命令行工具和支持 Provider 协议 3 的 Mearl。允许运行 Provider 的宿主访问「隐私与安全性 → 辅助功能」。窗口截图还需要屏幕录制权限。

```sh
pnpm install --frozen-lockfile
pnpm build
pnpm pack
npx @mearl/setup provider install "@mearl/provider-desktop@file:$PWD/mearl-provider-desktop-0.1.0.tgz"
mearl browser_manage --local --payload '{"operation":"launch","provider":"desktop","providerOptions":{"appId":"com.apple.calculator"}}'
mearl tab_list --browser '<browserId>'
mearl page_snapshot --browser '<browserId>' --payload '{"tabId":1}'
mearl page_click --browser '<browserId>' --payload '{"tabId":1,"selector":"<快照中的 @eN>"}'
```

用 `attachExisting: true` 只接入已经运行的 App。`detach` 断开连接并保留 App。`close` 对 Provider 启动的实例发送正常退出请求，等待 App 确认退出。

`page_snapshot` 读取窗口的无障碍树。`page_click` 可操作支持原生 Press 的控件，也可点击前台窗口完整截图中的像素坐标。`page_type` 支持可写的文本控件。可用 `page_screenshot` 截取目标窗口。使用实际返回的 `tabId` 和本次快照中的 `@eN`。

如果自动启动的 Provider 没有辅助功能权限，可在已授权的终端运行 `node dist/runtime.js`，然后从另一终端调用 Mearl。完成本地注册并退出 TextEdit 后，`node tests/verify.mjs` 用临时文件验证窗口快照、输入、截图和退出。
