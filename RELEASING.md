# Publishing Desktop Provider

Follow the [Mearl release guide for standalone Providers](https://github.com/mearlhq/mearl/blob/main/docs/releases.en.md#standalone-providers). Run **Publish to npm** on `main` with the version in `package.json`. Enable `publish` and supply bilingual notes for a release.

The packaging job uses macOS to build the Universal 2 helper and verifies that the archive also includes the Windows and Linux helpers. Install the verified archive in a clean directory and exercise the helper on the affected platform. Record any platform that still needs first-run validation.
