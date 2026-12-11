# NAS release browser

A saved Chromium session, a SQLite approval queue, a web desk and a noVNC desktop. The worker fetches `browser-tasks.json` from the latest stable release of each configured public GitHub repository. It never saves or publishes a task merely because the release appeared.

## Start on Unraid

The intended directory is `/mnt/user/appdata/release-browser`. This is a separate Compose project from Ramlabs and uses its own profile. Build with `docker compose -f compose.yml build` or load the locally tested image as `release-browser:local`.

Copy `config.example.json` to `config.local.json`. Create `data` and a random password in `data/worker-password`, both owned by the image's `pwuser` UID/GID (1001 in the pinned image). Use mode 700 for the directory and 600 for the password. Check the IDs with `docker run --rm --entrypoint id release-browser:local` when upgrading. The image runs as `pwuser`, not root. Then run:

```bash
docker compose -p release-browser -f compose.yml up -d --no-build
```

Ports bind to the NAS loopback interface. From your workstation:

```bash
ssh -N -L 8765:127.0.0.1:8765 -L 6085:127.0.0.1:6085 ramlabs-prod
```

Open <http://localhost:8765>. The username is `release`, with the generated password. The saved browser is at <http://localhost:6085/vnc.html>; its VNC password is the first eight characters of that password. Retrieve the password directly on the NAS or place it in your password manager. Do not put it in chat, git, or a release artifact.

## One-time editor setup

1. Open each site's editor using the saved browser and sign in. Complete MFA or challenges there. The profile lives in `data/profile` and survives restarts. The worker does not copy another browser's cookies.
2. On the Release desk choose a recipe, then **Inspect fields**. This reports labels and IDs, without input values. Set the actual project editor URL and bindings under **Editor setup**. No guessed live selectors ship enabled.
3. A recipe's `fields` maps `body`, optionally `title` and `summary`, to Playwright selectors. A selector must identify one visible element. For an iframe use `{"frame":"iframe-selector","selector":"body"}`. Use the site's Markdown/source mode where available. `before` is an optional list of editor-tab selectors, never a Save or Publish control.
4. `save` identifies the final Save or Publish button. `success` identifies a visible confirmation that appears only after saving. Existing success banners are rejected during preview. If the site needs a final audience dialog, calibrate that flow before using it; multi-step publishing dialogs are not currently automated.
5. Preview a queued release and inspect both the text and screenshot. Check the account, destination, Ko-fi audience and notification settings in noVNC before the first approval. Click **Approve save / publish** once. The worker checks that the page, recipe and text still match the preview.

Saved bindings live in `data/recipes.json`. Allowed hosts and repository ownership remain in the base configuration. Recipe IDs must match `release.toml`. The initial recipes still require real account sign-in and calibration.

## Recovery and maintenance

- `pending`: ready to preview, or awaiting setup/sign-in.
- `preview`: filled and awaiting approval, valid for ten minutes.
- `saving`: one save attempt is in flight.
- `done`: the configured success confirmation was observed; the URL and screenshot were recorded.
- `uncertain`: a save was attempted but could not be confirmed, or the worker restarted during it. Check the actual site, then record either **Already saved** or **Confirmed absent, allow retry**, with the URL checked. It never retries an uncertain post automatically.
- `superseded`: a newer published release replaced an older queued task.

Back up the complete `data` directory securely, including the profile, database, screenshots and password. These contain authenticated sessions and unpublished copy. Keep ports private or place them behind your authenticated HTTPS access layer. Do not publish noVNC or Chromium debugging ports to the internet.

Run browser fixture tests without site access:

```bash
docker run --rm --network none --entrypoint python3 \
  -v "$PWD:/work:ro" -w /work release-browser:local -m unittest test_browser -v
```

The image pins Playwright to the same version as its browser image. Rebuild and test together when upgrading. See [Playwright's Docker guide](https://playwright.dev/python/docs/docker).
