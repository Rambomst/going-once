# Release toolkit

A Python 3.11+ CLI with no third-party runtime dependencies. It prepares a fixed release bundle and uploads those bytes after approval. GitHub is the release journal; CurseForge, Wago and Nexus Mods are optional adapters.

## Use in another project

Copy `tools/releasekit/release.py`, `tools/releasekit/check_run.py`, and the two release workflows into that project. Add its `release.toml`, changelog, listing copy and announcement. Adapt the preparation workflow's `test` job to that project's CI. Keep all publishing jobs behind the explicit dispatch. Do not use a fork or pull-request run as the prepared input.

The listing file has `## Summary` and `## Description` sections. The changelog's first section is `## vMAJOR.MINOR.PATCH`, optionally suffixed with `-alpha.N`, `-beta.N` or `-rc.N`. An announcement is explicit editorial copy with `{name}`, `{version}` and `{release_url}` substitutions.

The `package.files` builder creates a deterministic ZIP and replaces the version in a configured WoW TOC. All TOC references must be included. For a compiled mod or a complex addon, run its own build in the preparation job and set `package.artifact` to its ZIP. Build outputs must be ignored by git so the source remains clean. The toolkit does not compile a DLL or resolve BigWigs externals.

The same publishing workflow supports each configured adapter. Add a project-specific browser recipe to the NAS config if it needs descriptions or posts. Use a distinct recipe ID for each project's destinations, including projects that share a Ko-fi account.

## Commands

```bash
python3 tools/releasekit/release.py prepare --output /tmp/release-bundle
python3 tools/releasekit/release.py verify --bundle /tmp/release-bundle --approval SHA256
python3 tools/releasekit/release.py publish --bundle /tmp/release-bundle --approval SHA256
```

`publish` is offline unless `--execute` is present. `prepare --allow-dirty` produces a review artifact that `publish` rejects. Approved publication creates the version tag and draft release through GitHub's API. It does not commit or push source.

A local execution needs `GH_TOKEN` and the configured store credentials. The GitHub Actions workflow handles these at runtime and can resolve store keys through 1Password. See [the release guide](../../docs/releasing.md) for recovery and credential names.

The GitHub publishing workflow serializes all releases in a repository. A store's unique started receipt also prevents two independent commands from beginning the same upload. Never work around an uncertain receipt without checking the destination.
