#!/usr/bin/env python3
"""Prepare immutable release bundles and publish an explicitly approved bundle."""

import argparse
import hashlib
import io
import json
import os
from pathlib import Path, PurePosixPath
import re
import shutil
import subprocess
import sys
import tempfile
import time
import tomllib
import urllib.error
import urllib.parse
import urllib.request
import uuid
import zipfile
from xml.sax.saxutils import escape


class ReleaseError(Exception):
    pass


def require(condition, message):
    if not condition:
        raise ReleaseError(message)


def encoded(value):
    return (json.dumps(value, sort_keys=True, indent=2) + "\n").encode()


def digest(data):
    return hashlib.sha256(data).hexdigest()


def safe_path(root, name):
    path = PurePosixPath(name)
    require(name and not path.is_absolute() and ".." not in path.parts and "\\" not in name,
            f"Unsafe path: {name}")
    result = root.joinpath(*path.parts)
    require(result.resolve().is_relative_to(root.resolve()), f"Path leaves root: {name}")
    require(not result.is_symlink(), f"Symlink not allowed: {name}")
    return result


def git(root, *args):
    return subprocess.check_output(["git", "-C", str(root), *args], text=True).strip()


def notes(text, expected=None):
    sections = re.split(r"^## ", text, flags=re.M)
    require(len(sections) > 1, "Changelog needs a release heading")
    tag, _, body = sections[1].partition("\n")
    require(re.fullmatch(r"v(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)(?:-(?:alpha|beta|rc)\.[1-9]\d*)?", tag),
            "Expected a vMAJOR.MINOR.PATCH heading (optional alpha/beta/rc suffix)")
    require(body.strip(), "Release notes are empty")
    require(expected is None or expected == tag, f"Expected changelog tag {tag}")
    return tag, f"## {tag}\n\n{body.strip()}\n"


def section(text, title):
    match = re.search(r"^## " + re.escape(title) + r"\n(.*?)(?=^## |\Z)", text, re.M | re.S)
    require(match and match[1].strip(), f"Listing needs a ## {title} section")
    return match[1].strip() + "\n"


def unwrap(text):
    return "\n\n".join(re.sub(r"\n[ \t]*(?![-*#]|$)", " ", block) for block in text.split("\n\n"))


def validate_config(config):
    require(config.get("schema") == 1, "Unsupported release config schema")
    require(re.fullmatch(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+", config["repository"]), "Invalid repository")
    targets = config.get("targets", {})
    require("github" in targets, "GitHub is required for the release journal")
    require(set(targets) <= {"github", "curseforge", "wago", "nexusmods"}, "Unknown publishing target")
    for name in ("curseforge", "wago"):
        if name in targets:
            require(re.fullmatch(r"[A-Za-z0-9]+", targets[name]["project_id"]), f"Invalid {name} project ID")
    if "nexusmods" in targets:
        require(str(targets["nexusmods"]["file_id"]).isdigit(), "Nexus needs an existing file ID")
        require(str(targets["nexusmods"]["mod_id"]).isdigit(), "Nexus needs a mod ID for the changelog")
    for task in config.get("browser", []):
        require(task["content"] in ("description", "announcement"), "Unknown browser content")
        require(re.fullmatch(r"[a-z0-9-]+", task["id"]), "Invalid browser task ID")


def archive(files):
    output = io.BytesIO()
    with zipfile.ZipFile(output, "w", compression=zipfile.ZIP_DEFLATED) as z:
        for name, data in sorted(files.items()):
            info = zipfile.ZipInfo(name, (2020, 1, 1, 0, 0, 0))
            info.compress_type = zipfile.ZIP_DEFLATED
            info.external_attr = 0o100644 << 16
            z.writestr(info, data)
    return output.getvalue()


def prepare(root, config_path, output, tag=None, allow_dirty=False):
    config = tomllib.loads(safe_path(root, config_path).read_text())
    validate_config(config)
    tag, changelog = notes(safe_path(root, config["changelog"]).read_text(), tag)
    dirty = bool(git(root, "status", "--porcelain", "--untracked-files=all"))
    require(allow_dirty or not dirty, "Checkout has uncommitted files; use --allow-dirty for a non-publishable preview")
    require(not output.exists() or not any(output.iterdir()), "Output directory must be empty")
    listing = safe_path(root, config["listing"]).read_text()
    summary, description = section(listing, "Summary"), unwrap(section(listing, "Description"))
    release_url = f"https://github.com/{config['repository']}/releases/tag/{tag}"
    announcement = safe_path(root, config["announcement"]).read_text().format(
        version=tag, release_url=release_url, name=config["name"])
    package = config["package"]
    filename = f"{package['folder']}-{tag}{package.get('suffix', '')}.zip"
    require(re.fullmatch(r"[A-Za-z0-9_.-]+", filename), "Invalid package filename")
    if "artifact" in package:
        payload = safe_path(root, package["artifact"]).read_bytes()
        require(zipfile.is_zipfile(io.BytesIO(payload)), "Prebuilt artifact must be a ZIP")
        with zipfile.ZipFile(io.BytesIO(payload)) as z:
            require(z.namelist() and z.testzip() is None, "Prebuilt ZIP is empty or damaged")
            for name in z.namelist():
                safe_path(root, name)
    else:
        files = {}
        for name in package["files"]:
            data = safe_path(root, name).read_bytes()
            if name == package.get("toc"):
                text = data.decode()
                require("## Version: @project-version@" in text, "TOC needs the version placeholder")
                require(f"## Interface: {package['interface']}" in text, "TOC interface differs from config")
                for target, field in (("curseforge", "X-Curse-Project-ID"), ("wago", "X-Wago-ID")):
                    if target in config["targets"]:
                        require(f"## {field}: {config['targets'][target]['project_id']}" in text,
                                f"TOC {target} ID differs from config")
                references = [line.strip() for line in text.splitlines() if line.strip() and not line.startswith("#")]
                require(set(references) <= set(package["files"]), "A TOC file is missing from package.files")
                data = text.replace("@project-version@", tag).encode()
            files[f"{package['folder']}/{name}"] = data
        files[f"{package['folder']}/CHANGELOG.md"] = changelog.encode()
        payload = archive(files)
    files = {filename: payload, "notes.md": changelog.encode(), "description.md": description.encode(),
             "summary.txt": summary.encode(), "announcement.md": announcement.encode()}
    if "toc" in package:
        files["release.json"] = encoded({"releases": [{"name": config["name"], "version": tag,
            "filename": filename, "nolib": False,
            "metadata": [{"flavor": package["flavor"], "interface": package["interface"]}]}]})
    tasks = []
    for task in config.get("browser", []):
        body = description if task["content"] == "description" else announcement
        tasks.append({**task, "key": f"{config['repository']}:{tag}:{task['id']}",
                      "title": f"{config['name']} {tag}", "summary": summary.strip(), "body": body})
    files["browser-tasks.json"] = encoded({"schema": 1, "repository": config["repository"], "tag": tag, "tasks": tasks})
    manifest = {"schema": 1, "config": config, "tag": tag, "source_sha": git(root, "rev-parse", "HEAD"),
                "dirty": dirty, "artifact": filename, "files": {k: digest(v) for k, v in files.items()}}
    files["manifest.json"] = encoded(manifest)
    output.mkdir(parents=True, exist_ok=True)
    for name, data in files.items():
        safe_path(output, name).write_bytes(data)
    checksum = digest(files["manifest.json"])
    print(f"Prepared {tag}: {output}\nApproval SHA256: {checksum}\nPublishable: {not dirty}")
    return manifest, checksum


def verify(bundle, approval, repository=None, source_sha=None):
    raw = (bundle / "manifest.json").read_bytes()
    require(re.fullmatch(r"[0-9a-f]{64}", approval or ""), "Provide the prepared manifest SHA256")
    require(digest(raw) == approval, "Bundle differs from the approved manifest")
    manifest = json.loads(raw)
    require(manifest["schema"] == 1, "Unsupported bundle schema")
    validate_config(manifest["config"])
    require(not manifest["dirty"], "Working-tree previews cannot be published")
    require(not repository or manifest["config"]["repository"] == repository, "Repository differs from prepared run")
    require(not source_sha or manifest["source_sha"] == source_sha, "Source differs from prepared run")
    require(re.fullmatch(r"[0-9a-f]{40}", manifest["source_sha"]), "Invalid source commit")
    for name, checksum in manifest["files"].items():
        require(digest(safe_path(bundle, name).read_bytes()) == checksum, f"Bundle file changed: {name}")
    require(manifest["artifact"] in manifest["files"], "Artifact is not covered by manifest")
    require({"notes.md", "summary.txt", "description.md", "announcement.md", "browser-tasks.json"} <= set(manifest["files"]),
            "Bundle is missing publishing copy")
    require({p.name for p in bundle.iterdir()} == set(manifest["files"]) | {"manifest.json"}, "Unexpected bundle files")
    notes((bundle / "notes.md").read_text(), manifest["tag"])
    return manifest


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        raise ReleaseError("API redirect refused")


def request(url, method="GET", headers=None, data=None, json_body=None):
    require(url.startswith("https://"), "Publishing requires HTTPS")
    headers = {"User-Agent": "releasekit/1", "Accept": "application/json", **(headers or {})}
    if json_body is not None:
        data = encoded(json_body)
        headers["Content-Type"] = "application/json"
    req = urllib.request.Request(url, method=method, headers=headers, data=data)
    try:
        with urllib.request.build_opener(NoRedirect).open(req, timeout=120) as response:
            body = response.read()
            if "json" in response.headers.get("Content-Type", ""):
                return json.loads(body) if body else None
            return body
    except urllib.error.HTTPError as exc:
        raise ReleaseError(f"{method} {urllib.parse.urlsplit(url).netloc}: HTTP {exc.code}") from None
    except (urllib.error.URLError, TimeoutError, OSError):
        raise ReleaseError("Network request failed; check remote state before retrying a write") from None


def upload_form(url, headers, metadata, path):
    boundary = "releasekit" + uuid.uuid4().hex
    with tempfile.TemporaryFile() as body:
        body.write(f'--{boundary}\r\nContent-Disposition: form-data; name="metadata"\r\n\r\n'.encode())
        body.write(encoded(metadata))
        body.write(f'\r\n--{boundary}\r\nContent-Disposition: form-data; name="file"; filename="{path.name}"\r\nContent-Type: application/zip\r\n\r\n'.encode())
        with path.open("rb") as source:
            shutil.copyfileobj(source, body)
        body.write(f"\r\n--{boundary}--\r\n".encode())
        size = body.tell()
        body.seek(0)
        return request(url, "POST", {**headers, "Content-Type": f"multipart/form-data; boundary={boundary}",
                                     "Content-Length": str(size)}, data=body)


def secret(name):
    value = os.environ.get(name, "")
    require(value, f"Missing credential: {name}")
    return value


class GitHub:
    def __init__(self, repository):
        self.base = f"https://api.github.com/repos/{repository}"
        self.headers = {"Authorization": "Bearer " + secret("GH_TOKEN"), "X-GitHub-Api-Version": "2022-11-28"}

    def api(self, path, method="GET", body=None):
        return request(self.base + path, method, self.headers, json_body=body)

    def release(self, manifest):
        tag = manifest["tag"]
        try:
            ref = self.api(f"/git/ref/tags/{tag}")["object"]
        except ReleaseError as exc:
            if "HTTP 404" not in str(exc):
                raise
            ref = self.api("/git/refs", "POST", {"ref": f"refs/tags/{tag}", "sha": manifest["source_sha"]})["object"]
        while ref["type"] == "tag":
            ref = self.api(f"/git/tags/{ref['sha']}")["object"]
        require(ref["sha"] == manifest["source_sha"], "Release tag points to another commit")
        try:
            obj = self.api(f"/releases/tags/{tag}")
            require(obj["draft"] or any(a["name"] == "releasekit-manifest.json" for a in self.assets(obj)),
                    "Existing published release was not created by this toolkit; use a new version")
            return obj
        except ReleaseError as exc:
            if "HTTP 404" not in str(exc):
                raise
            return self.api("/releases", "POST", {"tag_name": tag, "target_commitish": manifest["source_sha"],
                           "name": tag, "draft": True, "prerelease": "-" in tag})

    def assets(self, release):
        return self.api(f"/releases/{release['id']}/assets?per_page=100")

    def asset(self, release, name, data, new_only=False):
        existing = next((a for a in self.assets(release) if a["name"] == name), None)
        if existing:
            require(not new_only, f"Another run already started this upload: {name}")
            require(existing.get("digest") == "sha256:" + digest(data), f"Existing asset differs or lacks digest: {name}")
            return
        url = release["upload_url"].split("{")[0] + "?name=" + urllib.parse.quote(name)
        require(urllib.parse.urlsplit(url).hostname == "uploads.github.com", "Unexpected asset upload host")
        request(url, "POST", {**self.headers, "Content-Type": "application/octet-stream"}, data=data)


def curseforge(bundle, manifest, target, token):
    headers = {"X-Api-Token": token}
    base = "https://wow.curseforge.com/api"
    versions = request(base + "/game/wow/versions", headers=headers)
    ids = [v["id"] for v in versions if v["name"] == target["game_version"] and
           v["gameVersionTypeID"] == target["game_version_type"]]
    require(len(ids) == 1, "CurseForge has no exact matching game version; refusing a fallback")
    return upload_form(base + f"/projects/{target['project_id']}/upload-file", headers,
                       {"displayName": manifest["artifact"].removesuffix(".zip"), "gameVersions": ids,
                        "releaseType": stability(manifest["tag"], "release"), "changelogType": "markdown",
                        "changelog": (bundle / "notes.md").read_text()}, bundle / manifest["artifact"])


def stability(tag, stable):
    return "alpha" if "-alpha." in tag else "beta" if "-" in tag else stable


def wago(bundle, manifest, target, token):
    known = request("https://addons.wago.io/api/data/game")["patches"]
    require(target["patches"] and all(values and set(values) <= set(known.get(flavor, []))
            for flavor, values in target["patches"].items()), "Wago does not recognise every configured patch")
    metadata = {"label": manifest["tag"], "stability": stability(manifest["tag"], "stable"),
                "changelog": (bundle / "notes.md").read_text()}
    metadata.update({f"supported_{flavor}_patches": values for flavor, values in target["patches"].items()})
    upload_form(f"https://addons.wago.io/api/projects/{target['project_id']}/version",
                {"Authorization": "Bearer " + token}, metadata, bundle / manifest["artifact"])
    return {"status": "accepted", "url": target["url"]}


def nexusmods(bundle, manifest, target, token):
    base = "https://api.nexusmods.com/v3"
    headers = {"apikey": token}
    path = bundle / manifest["artifact"]
    upload = request(base + "/uploads/multipart", "POST", headers,
                     json_body={"filename": path.name, "size_bytes": str(path.stat().st_size)})["data"]
    parts = []
    with path.open("rb") as source:
        for index, url in enumerate(upload["part_presigned_urls"], 1):
            data = source.read(int(upload["part_size_bytes"]))
            require(url.startswith("https://"), "Invalid upload URL")
            req = urllib.request.Request(url, data=data, method="PUT", headers={"Content-Type": "application/octet-stream"})
            with urllib.request.build_opener(NoRedirect).open(req, timeout=120) as response:
                etag = response.headers.get("ETag")
                require(etag, "Nexus upload returned no ETag")
                parts.append(f"<Part><PartNumber>{index}</PartNumber><ETag>{escape(etag.strip(chr(34)))}</ETag></Part>")
        require(not source.read(1), "Nexus upload parts did not cover the file")
    request(upload["complete_presigned_url"], "POST", {"Content-Type": "application/xml"},
            data=("<CompleteMultipartUpload>" + "".join(parts) + "</CompleteMultipartUpload>").encode())
    upload_id = upload["id"]
    request(base + f"/uploads/{upload_id}/finalise", "POST", headers)
    for _ in range(60):
        state = request(base + f"/uploads/{upload_id}", headers=headers)["data"]["state"]
        if state == "available":
            break
        require(state not in {"failed", "rejected"}, "Nexus rejected the upload")
        time.sleep(5)
    else:
        raise ReleaseError("Nexus upload processing timed out")
    version = manifest["tag"].removeprefix("v")
    result = request(base + f"/mod-files/{target['file_id']}/versions", "POST", headers,
                     json_body={"upload_id": upload_id, "name": path.stem, "version": version,
                                "file_category": target.get("category", "main"), "archive_existing_file": False,
                                "update_mod_version": True})
    request(base + f"/mods/{target['mod_id']}/changelogs", "POST", headers,
            json_body={"version": version, "changelog": (bundle / "notes.md").read_text()})
    return {"version_id": result["data"]["version"]["id"], "url": target["url"]}


def publish(bundle, approval, selected, execute=False):
    manifest = verify(bundle, approval)
    config = manifest["config"]
    names = list(config["targets"]) if selected == "all" else selected.split(",")
    require(set(names) <= set(config["targets"]), "Target is not configured")
    require("github" in config["targets"], "Missing GitHub target")
    if not execute:
        print(f"Would publish {manifest['tag']} to {', '.join(names)}; no network requests made")
        return
    credentials = {name: secret({"curseforge": "CF_API_TOKEN", "wago": "WAGO_API_TOKEN",
                                "nexusmods": "NEXUSMODS_API_KEY"}[name]) for name in names if name != "github"}
    gh = GitHub(config["repository"])
    release = gh.release(manifest)
    gh.asset(release, "releasekit-manifest.json", (bundle / "manifest.json").read_bytes())
    for name in (manifest["artifact"], "release.json"):
        if name in manifest["files"]:
            gh.asset(release, name, (bundle / name).read_bytes())
    errors = []
    for name in names:
        if name == "github":
            continue
        prefix = f"releasekit-{name}"
        assets = {a["name"] for a in gh.assets(release)}
        if f"{prefix}-done.json" in assets:
            print(f"{name}: already accepted")
            continue
        if f"{prefix}-started.json" in assets:
            errors.append(f"{name}: previous attempt needs reconciliation; inspect the remote file before retrying")
            continue
        gh.asset(release, f"{prefix}-started.json", encoded({"manifest": approval, "status": "started"}), new_only=True)
        try:
            result = globals()[name](bundle, manifest, config["targets"][name], credentials[name])
            gh.asset(release, f"{prefix}-done.json", encoded({"manifest": approval, "status": "accepted", "result": result}))
            print(f"{name}: accepted (store visibility may await review)")
        except Exception as exc:
            errors.append(f"{name}: {exc if isinstance(exc, ReleaseError) else type(exc).__name__}; reconcile before retrying")
    if errors:
        raise ReleaseError("\n".join(errors))
    assets = {a["name"] for a in gh.assets(release)}
    complete = all(f"releasekit-{name}-done.json" in assets for name in config["targets"] if name != "github")
    if complete:
        gh.asset(release, "browser-tasks.json", (bundle / "browser-tasks.json").read_bytes())
        gh.api(f"/releases/{release['id']}", "PATCH", {"body": (bundle / "notes.md").read_text(), "draft": False})
        if config["targets"]["github"].get("sync_description"):
            if os.environ.get("GH_METADATA_TOKEN"):
                request(gh.base, "PATCH", {"Authorization": "Bearer " + secret("GH_METADATA_TOKEN")},
                        json_body={"description": (bundle / "summary.txt").read_text().strip()})
            else:
                print("GitHub repository description pending: set GH_METADATA_TOKEN with repository Administration write")
        print(f"GitHub: published {release['html_url']}")
    else:
        print("GitHub: draft retained until all configured uploads are accepted")


def reconcile(bundle, approval, target, outcome, evidence, execute=False):
    manifest = verify(bundle, approval)
    require(target in manifest["config"]["targets"] and target != "github", "Unknown store target")
    require(evidence.startswith("https://"), "Provide the inspected file or project URL as evidence")
    if not execute:
        print(f"Would record {target}: {outcome}; no network requests made")
        return
    gh = GitHub(manifest["config"]["repository"])
    obj = gh.release(manifest)
    gh.asset(obj, "releasekit-manifest.json", (bundle / "manifest.json").read_bytes())
    assets = {a["name"]: a for a in gh.assets(obj)}
    prefix = f"releasekit-{target}"
    require(f"{prefix}-started.json" in assets and f"{prefix}-done.json" not in assets,
            "No uncertain upload to reconcile")
    report = encoded({"manifest": approval, "outcome": outcome, "evidence": evidence})
    gh.asset(obj, f"{prefix}-reconcile-{uuid.uuid4().hex}.json", report)
    if outcome == "accepted":
        gh.asset(obj, f"{prefix}-done.json", report)
    else:
        gh.api(f"/releases/assets/{assets[f'{prefix}-started.json']['id']}", "DELETE")
    print(f"Reconciled {target}: {outcome}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    p = commands.add_parser("prepare")
    p.add_argument("--root", type=Path, default=Path.cwd())
    p.add_argument("--config", default="release.toml")
    p.add_argument("--output", type=Path, required=True)
    p.add_argument("--tag")
    p.add_argument("--allow-dirty", action="store_true")
    for name in ("verify", "publish", "reconcile"):
        p = commands.add_parser(name)
        p.add_argument("--bundle", type=Path, required=True)
        p.add_argument("--approval", required=True)
        if name == "verify":
            p.add_argument("--repository")
            p.add_argument("--source-sha")
        elif name == "publish":
            p.add_argument("--targets", default="all")
            p.add_argument("--execute", action="store_true")
        else:
            p.add_argument("--target", required=True)
            p.add_argument("--outcome", choices=["accepted", "not-uploaded"], required=True)
            p.add_argument("--evidence", required=True)
            p.add_argument("--execute", action="store_true")
    args = vars(parser.parse_args())
    command = args.pop("command")
    try:
        if command == "prepare":
            args["config_path"] = args.pop("config")
            prepare(**args)
        elif command == "verify":
            manifest = verify(**args)
            print(f"Verified {manifest['tag']} at {manifest['source_sha']}")
        elif command == "publish":
            args["selected"] = args.pop("targets")
            publish(**args)
        else:
            reconcile(**args)
    except (ReleaseError, KeyError, ValueError, OSError) as exc:
        parser.exit(1, f"Release failed: {exc}\n")


if __name__ == "__main__":
    main()
