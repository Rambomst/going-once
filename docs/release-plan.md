# Release automation audit and plan

Audit date: 2026-12-11 (Australia/Sydney).

## Findings

- GitHub's latest public release was v1.5.0. The working tree already held the v1.6.0 addon changes and an unfinished workflow that tagged and published automatically on changelog changes.
- The previous published workflow used BigWigs to build and upload in one job. Splitting this into independently rebuilt uploads would not guarantee that every destination received the reviewed bytes.
- Repository secrets `CF_API_TOKEN` and `WAGO_API_TOKEN` already exist. No repository Actions variables or environments were configured at audit time. Secret values were not read.
- GitHub's About description still described the earlier Buyout-only feature. The repository's store copy already described v1.6.0; its last recorded live store edit was v1.5.0.
- The existing SSH alias `ramlabs-prod` reaches `192.168.1.115`. The NAS is Unraid 7.3.2, x86-64, Docker 29.5.3 and Compose 2.40.3. It has existing browser services, but this worker has its own profile, queue and container.

## Platform coverage

| Platform | Files and release notes | Permanent description | Announcements |
| --- | --- | --- | --- |
| GitHub | API, including exact assets and release body | README through source; About through an optional Administration-write token | Release body |
| CurseForge | Upload API with exact client-version matching | NAS browser recipe | Release changelog |
| Wago | Upload API with supported patch lists | NAS browser recipe | Release changelog |
| Nexus Mods | v3 multipart API, existing file ID, mod version and changelog | NAS browser recipe when a project is onboarded | Release changelog |
| Ko-fi | Not a mod distribution target | Browser recipe if wanted | NAS browser recipe, separately approved |

The [CurseForge API](https://support.curseforge.com/support/solutions/articles/9000197321-curseforge-upload-api) documents file upload and file metadata management. The [Wago upload API](https://docs.wago.io/upload-api) documents release uploads. Neither reference provides a project-description write endpoint. The plan uses browser editing for those descriptions instead of assuming that upload credentials can edit them.

Nexus Mods now publishes an [official upload action](https://github.com/Nexus-Mods/upload-action). The toolkit follows its v3 upload, version and changelog sequence, inspected at commit `63b8e77630af2d367f4c5bb27a5f5f926485d427`. This needs an existing mod page and an initial uploaded file. It does not automate creating those. The adapter is tested with mocked protocol responses; a live Nexus project has not been onboarded.

[Ko-fi's documented API](https://help.ko-fi.com/hc/en-us/articles/360004162298-Does-Ko-fi-have-an-API-or-webhook) covers payment webhooks. It does not offer a post-creation API. Browser sessions and editor bindings are required for this part.

## Hosting choice

| Option | Benefit | Cost | Decision |
| --- | --- | --- | --- |
| GitHub Actions plus NAS browser worker | Clean builds, existing credentials, persistent browser sessions | One small NAS service | Recommended and implemented |
| Everything on NAS | Full control over builds and sessions | Runner patching, queued builds, broader secret access, trusted-repository isolation | Available later if a build needs local tools or hardware |
| Actions plus manual browser edits | Least maintenance | Copy and paste for each release | Supported by the prepared text files |

Use a [1Password service account](https://developer.1password.com/docs/ci-cd/github-actions/) for hosted Actions. It does not require a Connect server. Connect on the NAS is an alternative if multiple existing services need vault access; it is not required here. A GitHub secret still holds the service account bootstrap token. 1Password does not create missing site APIs or preserve a site's login session.

## Delivery stages

1. Prepare a reusable toolkit and configure Going Once. Produce one immutable bundle, require explicit approval, preserve source/version identity, record destination receipts, and generate browser tasks from shared copy.
2. Validate package contents, failure recovery, workflow identity checks and the browser approval state machine. Run the existing addon scenarios. Build the NAS container.
3. Deploy a dedicated NAS worker under `/mnt/user/appdata/release-browser`, with localhost-only ports, a persistent profile and a durable SQLite queue. Do not mount the Docker socket or an application directory into it.
4. Sign in to CurseForge, Wago and Ko-fi in the worker's browser. Calibrate editor URLs, fields, save buttons and success markers against those accounts. Confirm the Ko-fi audience and any notification settings on the first post. These steps need the real signed-in editors and remain an onboarding requirement.
5. Commit and push the reviewed source when Patrick chooses. Let preparation run, inspect the v1.6.0 bundle, approve file publication, then approve the description edits and announcement in the NAS queue. No release has been approved or published by this implementation session.
6. Onboard another WoW project by changing config and tests. Onboard a Nexus project by supplying its built ZIP, file ID, mod ID and API key. Move the shared toolkit to its own repository and pin consumers to a reviewed revision when that repository creation is authorized.

## Boundaries

The simple ZIP builder handles explicit files and a single WoW TOC. Projects with BigWigs externals, localization or several flavor ZIPs should use their own build step and supply a prebuilt artifact; those packager features are not reimplemented. One project configuration currently publishes one ZIP. Multi-artifact releases need a further extension.

The NAS worker polls only configured public GitHub repositories and only their latest stable release. It never runs downloaded code. It imports copy and identifiers, navigates only to locally configured editor URLs, and requires a separate approved preview before clicking Save or Publish. Private repositories, prerelease announcement policies, rich-media posts and attachments are not implemented.

A changing editor, expired session, CAPTCHA or uncertain save leaves work pending. Autosave can create a draft when text is filled. No claims of live publishing success should be made from fixture tests or an upload response alone.

## Initial implementation verification

The following records the initial handoff, before approval to commit and push. GitHub preparation and publication are separate steps in the release guide.

- 119 addon scenarios, 22 release/queue tests and 6 Chromium fixture tests pass. GitHub workflow lint and `git diff --check` pass.
- The browser worker is deployed in `/mnt/user/appdata/release-browser` on `192.168.1.115`. Its authenticated desk, Chromium process and noVNC connection were checked. Deployed Python, HTML and startup-script hashes match the local source. The image uses UID/GID 1001; the first deployment's file ownership mismatch was corrected.
- A workstation SSH tunnel exposes the desk at <http://localhost:8765> and the saved browser at <http://localhost:6085/vnc.html>. Its control socket is `/tmp/going-once-release-browser.sock`. Close that tunnel with `ssh -S /tmp/going-once-release-browser.sock -O exit ramlabs-prod`; the NAS worker continues running.
- v1.6.0 is prepared locally under `.release/review-v1.6.0`. Because the source is uncommitted, this is a preview and cannot be passed to the publisher.
- No commit, push, tag, GitHub release, store upload, description save or Ko-fi post was made. The new Actions workflows are local, not active on GitHub yet. Store adapter checks use mocks; production publication has not been exercised.
- Required next steps: review and commit/push the code when authorized, approve the resulting clean release bundle, and sign in/calibrate the three real editors. 1Password support is optional and wired, but a service account and actual item references have not been configured. The current GitHub store secrets remain available.
