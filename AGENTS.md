# AGENTS.md

## Development

- Use the pnpm version declared in `package.json`. Install with `pnpm install --frozen-lockfile --ignore-scripts`.
- Keep Provider actions and lifecycle aligned with the public Mearl SDK. Use `launch` for a new app and `attach` for an existing app. Keep platform-specific behavior behind the existing helper boundary.
- Keep the Chinese and English READMEs equivalent. Describe platform limits and report hardware verification separately from automated checks.
- Run `pnpm typecheck` and `pnpm build`, plus the relevant platform tests in `.github/workflows/ci.yml`. Verify the actual npm archive on macOS with `node tests/verify-package.mjs <archive>`.

## Delivery

- Develop directly on `main` when permitted. Use a separate `codex/` branch only when branch protection, a required review, or isolation from unrelated changes makes it necessary.
- For implementation changes, verify the normal user workflow and obtain independent implementation and architecture review before committing. Include visual review for changes to the floating preview or other UI.
- Write concise English Conventional Commit messages. Preserve unrelated changes, compare the exact candidate with the remote, and push without rewriting shared history.
- Follow the checks for the exact commit to completion. Release verified changes that need a new artifact to reach users. Use the published artifact and package integrity to verify distribution. Follow [RELEASING.md](RELEASING.md) for versioning and publication.
