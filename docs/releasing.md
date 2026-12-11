# Releasing Going Once

## Current state

The latest published version checked on 2026-12-11 was v1.5.0. The v1.6.0 changes use the release automation below. Preparation creates a review bundle; publication requires a separate approval.

The local preview is `.release/review-v1.6.0/`. It contains a versioned install ZIP, notes, the store description, a Ko-fi announcement, WoW client metadata, browser tasks and a checksum manifest. A preview built from uncommitted files is deliberately not publishable.

## Prepare, review, publish

1. Update the first version in `CHANGELOG.md`, the summary and description in `docs/curseforge.md`, and `docs/announcement.md`. The announcement supports `{name}`, `{version}` and `{release_url}`. Review `release.toml` if the supported game version or destinations changed.
2. Run `tests/run.sh` and `python3 -m unittest discover -s tools/releasekit/tests -v`. Build a local preview with `python3 tools/releasekit/release.py prepare --allow-dirty --output .release/review-VERSION`. Use a new, empty output directory.
3. Commit and push when ready. **Prepare release** runs the tests and produces a `release-bundle` Actions artifact from the clean `main` commit. It creates no tag and publishes nothing. A version-tag push also publishes nothing.
4. Download and inspect the artifact. The run summary gives its preparation run ID and the SHA256 of `manifest.json`.
5. Run **Publish approved release** on `main`, entering that run ID and checksum. Choose `all`, or one destination when recovering a failure. This dispatch is the approval. An optional required reviewer on the GitHub `release` environment adds another gate; naming the environment alone does not enable reviewers.
6. The workflow verifies the preparation's repository, branch, event, result and commit, then all bundle hashes. It creates the version tag at the prepared commit and a draft GitHub release, stores the exact ZIP, and uploads to the configured stores. Successful uploads receive receipts. After all configured uploads are accepted, it publishes GitHub and exposes the browser task queue. A store may still be reviewing its file.
7. Open the NAS Release desk. It fetches the latest stable public release every five minutes. Prepare each browser preview, inspect it, then approve its Save or Publish click. Description updates and the Ko-fi post have separate statuses. Browser completion does not imply that a store finished reviewing the ZIP.

The old ignored `.release/publish-v1.6.0.sh` belongs to the previous, automatic workflow and is obsolete. Do not use it with this workflow.

## Credentials

| Purpose | Current default | Optional 1Password setting |
| --- | --- | --- |
| GitHub release and receipts | Automatic workflow `GITHUB_TOKEN` | None needed |
| CurseForge upload | Existing `CF_API_TOKEN` Actions secret | Variable `CF_TOKEN_REF=op://vault/item/field` |
| Wago upload | Existing `WAGO_API_TOKEN` Actions secret | Variable `WAGO_TOKEN_REF=op://vault/item/field` |
| Nexus Mods upload | `NEXUSMODS_API_KEY` Actions secret | Variable `NEXUS_TOKEN_REF=op://vault/item/field` |
| GitHub repository About description | Optional `GH_METADATA_TOKEN`, repository Administration write | Can be supplied locally through `op run` |

When using a reference, set the `OP_SERVICE_ACCOUNT_TOKEN` Actions secret to a 1Password service account with read access to a dedicated release vault. The pinned load-secrets action resolves references only in the approved publishing job. Actual item paths and the service account have not been provisioned. Existing store secrets continue to work without 1Password.

`GITHUB_TOKEN` cannot edit the repository About description. Without `GH_METADATA_TOKEN`, the uploader reports that description as pending; the release body and package still publish. README changes follow the source commit.

For local publishing, use `op run --env-file tools/releasekit/secrets.env.example -- python3 tools/releasekit/release.py publish ... --execute` after replacing the example references. Keep passwords and tokens out of project configuration. The NAS browser uses interactive sign-in and a persistent browser profile, not exported browser cookies or a password in the release bundle.

## Recovery

The journal lives in GitHub release assets and survives an Actions runner disappearing. A store's `releasekit-TARGET-started.json` is written before the upload. `releasekit-TARGET-done.json` means the upload was accepted, not necessarily publicly visible. A successful receipt is never uploaded again on a retry.

A started upload without a completion receipt is uncertain. Even a timeout can mean the store accepted the file. Inspect the store first. Download the original bundle and record what you found:

```bash
python3 tools/releasekit/release.py reconcile \
  --bundle /path/to/release-bundle --approval MANIFEST_SHA256 \
  --target wago --outcome accepted \
  --evidence https://addons.wago.io/addons/going-once/versions --execute
```

Use `--outcome not-uploaded` only after confirming no file was accepted. That preserves an audit record and clears the started receipt to permit another upload. Then run publication again for the same prepared bundle. A different commit or artifact requires a new version. If a Nexus file was created but its changelog request failed, finish that changelog before marking the destination accepted.

GitHub refuses an existing release asset with different bytes, and the tool refuses a tag pointing at another commit. A timeout while uploading a GitHub asset can leave a failed asset on GitHub; inspect and remove that failed asset before retrying. Do not delete accepted store receipts to force another upload.

The NAS worker follows the same rule for saves: uncertain results require inspection and reconciliation in the Release desk. Browser previews expire after ten minutes and on restart or editor changes.

## Reuse

See [the release toolkit](../tools/releasekit/README.md), [the Nexus example](../tools/releasekit/examples/nexus.toml), [the NAS worker](../tools/browser-worker/README.md), and [the audit and rollout plan](release-plan.md). The code is project independent; `release.toml` supplies Going Once's names, files, IDs and browser recipes.
