# Releasing

1. Update the first version in `CHANGELOG.md` and check the addon files in `release.toml`.
2. Run the addon tests and `python3 -m unittest discover -s .github/tests -v`.
3. For a local preview, run `python3 .github/release.py prepare --allow-dirty --output .release/preview`. The output directory must be empty. A preview cannot be published.
4. Push the reviewed source to `main` when authorized. **Prepare release** runs CI and saves an addon ZIP, release notes, client metadata and checksum manifest as a `release-bundle` Actions artifact. It creates no tag or release.
5. Review that artifact. Run **Publish approved release** on `main` with the successful preparation run ID and the SHA256 of its `manifest.json`. This dispatch approves the exact prepared files.

Publication verifies the preparation run, source commit and file checksums. It creates the tag at that commit and attaches only the install ZIP and `release.json` to the GitHub release. The changelog becomes the release body. Existing assets must match exactly, so a changed package needs another version.

Only the workflow's GitHub token is needed. Store uploads, descriptions, announcement drafts, credentials and publishing records are managed separately in a private workspace. They are not part of this repository or its Actions artifacts.
