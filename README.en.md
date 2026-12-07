# Desktop App Provider

[简体中文](README.md) | [English](README.en.md)

Launch or attach to macOS apps through Mearl. Each App instance has a `browserId` and each accessible window has its own `tabId`.

## Build and use

Requires macOS 14 or later, the Swift Command Line Tools, and a Mearl host that supports Provider protocol 3. Grant Accessibility permission to the host that runs the Provider. Window screenshots also require Screen Recording permission.

```sh
pnpm install --frozen-lockfile
pnpm build
pnpm pack
npx @mearl/setup provider install "@mearl/provider-desktop@file:$PWD/mearl-provider-desktop-0.1.0.tgz"
mearl browser_manage --local --payload '{"operation":"launch","provider":"desktop","providerOptions":{"appId":"com.apple.calculator"}}'
mearl tab_list --browser '<browserId>'
mearl page_snapshot --browser '<browserId>' --payload '{"tabId":1}'
mearl page_click --browser '<browserId>' --payload '{"tabId":1,"selector":"<snapshot @eN>"}'
```

Use `attachExisting: true` to select a running App. `detach` leaves the App running. For Apps the Provider starts, `close` sends a normal quit request and waits for the App to exit.

`page_snapshot` reads the window accessibility tree. `page_click` invokes a control's native Press action or clicks a pixel coordinate from a fresh screenshot of the frontmost window. `page_type` targets writable text controls. `page_screenshot` captures the target window. Use the `tabId` from discovery and an `@eN` from the current snapshot.

If the automatically started Provider lacks Accessibility permission, run `node dist/runtime.js` in an authorized terminal and call Mearl from another terminal. After local registration, quit TextEdit and run `node tests/verify.mjs` to check window snapshots, text input, screenshot, and quit with a temporary file.
