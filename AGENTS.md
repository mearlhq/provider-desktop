# AGENTS.md

## Development

- Use the pnpm version declared in `package.json`. Install with `pnpm install --frozen-lockfile --ignore-scripts`.
- Keep Provider actions and lifecycle aligned with the public Mearl SDK. Use `launch` for a new app and `attach` for an existing app. Keep platform-specific behavior behind the existing helper boundary.
- Keep the Chinese and English READMEs equivalent. Describe platform limits and report hardware verification separately from automated checks.
- Run `pnpm typecheck` and `pnpm build`, plus the relevant platform tests in `.github/workflows/ci.yml`. Verify the actual npm archive on macOS with `node tests/verify-package.mjs <archive>`.

## Delivery

- Follow the [Mearl delivery rules for standalone Providers](https://github.com/mearlhq/mearl/blob/main/docs/releases.en.md#standalone-providers). Use [the release entry point](RELEASING.md) for publication.
