# Publishing to npm

Release from `main` after the exact source commit passes Desktop Provider CI. Update `package.json` to an unused version. Use a patch version for compatible fixes and `-beta.N` for previews.

Commit each stable major or minor version bump (`X.Y.0`) separately as `chore: v<version>`. Match the version in `package.json`. Include patch and beta version bumps in the corresponding change commit.

1. Run **Publish to npm** on `main` with the package version. The workflow builds the Universal 2 macOS helper on a Mac, packages the Windows and Linux helpers, verifies the archive, and retains it as an Actions artifact.
2. To publish the verified archive, select `publish` when dispatching the workflow. The publishing job uses npm Trusted Publishing with the `mearlhq/provider-desktop` repository and `publish.yml` workflow. Stable versions use `latest`; previews use `beta`.
3. Verify the npm dist-tag and integrity, then install the released package in a clean directory and check its helper on the target platform. Record each platform that still needs first-run validation.
4. Create the matching GitHub Release and attach the archive from the publishing run. Tag the commit that built that archive.

If publishing fails, rerun the failed publish job with the original Actions artifact. The workflow accepts an existing npm version when its integrity matches the verified archive. An occupied version is immutable.
