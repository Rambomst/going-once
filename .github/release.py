#!/usr/bin/env python3
"""Prepare and publish the Going Once addon on GitHub after approval."""

import argparse
import hashlib
import io
import json
import os
from pathlib import Path, PurePosixPath
import re
import subprocess
import tomllib
import urllib.error
import urllib.parse
import urllib.request
import zipfile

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
    tag = tag if tag.startswith("v") else "v" + tag
    require(re.fullmatch(r"v(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)(?:-(?:alpha|beta|rc)\.[1-9]\d*)?", tag),
            "Expected a vMAJOR.MINOR.PATCH heading (optional alpha/beta/rc suffix)")
    require(body.strip(), "Release notes are empty")
    require(expected is None or expected == tag, f"Expected changelog tag {tag}")
    return tag, f"## {tag}\n\n{body.strip()}\n"


def archive(files):
    output = io.BytesIO()
    with zipfile.ZipFile(output, "w", compression=zipfile.ZIP_DEFLATED) as z:
        for name, data in sorted(files.items()):
            info = zipfile.ZipInfo(name, (2020, 1, 1, 0, 0, 0))
            info.compress_type = zipfile.ZIP_DEFLATED
            info.external_attr = 0o100644 << 16
            z.writestr(info, data)
    return output.getvalue()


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
            return obj
        except ReleaseError as exc:
            if "HTTP 404" not in str(exc):
                raise
            return self.api("/releases", "POST", {"tag_name": tag, "target_commitish": manifest["source_sha"],
                           "name": tag, "draft": True, "prerelease": "-" in tag})

    def assets(self, release):
        return self.api(f"/releases/{release['id']}/assets?per_page=100")

    def asset(self, release, name, data):
        existing = next((a for a in self.assets(release) if a["name"] == name), None)
        if existing:
            require(existing.get("digest") == "sha256:" + digest(data), f"Existing asset differs or lacks digest: {name}")
            return
        url = release["upload_url"].split("{")[0] + "?name=" + urllib.parse.quote(name)
        require(urllib.parse.urlsplit(url).hostname == "uploads.github.com", "Unexpected asset upload host")
        request(url, "POST", {**self.headers, "Content-Type": "application/octet-stream"}, data=data)


def prepare(root, output, tag=None, allow_dirty=False):
    config = tomllib.loads((root / "release.toml").read_text())
    require(set(config) == {"schema", "name", "repository", "changelog", "package"}, "Unexpected release configuration")
    require(config["schema"] == 1, "Unsupported configuration")
    require(re.fullmatch(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+", config["repository"]), "Invalid repository")
    tag, changelog = notes(safe_path(root, config["changelog"]).read_text(), tag)
    dirty = bool(git(root, "status", "--porcelain", "--untracked-files=all"))
    require(allow_dirty or not dirty, "Checkout has uncommitted files; --allow-dirty creates a preview only")
    require(not output.exists() or not any(output.iterdir()), "Output directory must be empty")
    package = config["package"]
    filename = f"{package['folder']}-{tag}{package.get('suffix', '')}.zip"
    require(re.fullmatch(r"[A-Za-z0-9_.-]+", filename), "Invalid package filename")
    files = {}
    for name in package["files"]:
        data = safe_path(root, name).read_bytes()
        if name == package["toc"]:
            text = data.decode()
            require("## Version: @project-version@" in text, "TOC needs the version placeholder")
            require(f"## Interface: {package['interface']}" in text, "TOC interface differs from config")
            references = [line.strip() for line in text.splitlines() if line.strip() and not line.startswith("#")]
            require(set(references) <= set(package["files"]), "A TOC file is missing from package.files")
            data = text.replace("@project-version@", tag).encode()
        files[f"{package['folder']}/{name}"] = data
    files[f"{package['folder']}/CHANGELOG.md"] = changelog.encode()
    payload = archive(files)
    files = {filename: payload, "notes.md": changelog.encode(), "release.json": encoded({"releases": [
        {"name": config["name"], "version": tag, "filename": filename, "nolib": False,
         "metadata": [{"flavor": package["flavor"], "interface": package["interface"]}]}]})}
    manifest = {"schema": 2, "repository": config["repository"], "tag": tag,
                "source_sha": git(root, "rev-parse", "HEAD"), "dirty": dirty, "artifact": filename,
                "files": {name: digest(data) for name, data in files.items()}}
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
    require(manifest.get("schema") == 2, "Expected an addon-only release bundle")
    require(set(manifest) == {"schema", "repository", "tag", "source_sha", "dirty", "artifact", "files"},
            "Unexpected manifest fields")
    require(not manifest["dirty"], "Working-tree previews cannot be published")
    require(re.fullmatch(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+", manifest["repository"]), "Invalid repository")
    require(not repository or manifest["repository"] == repository, "Repository differs from prepared run")
    require(not source_sha or manifest["source_sha"] == source_sha, "Source differs from prepared run")
    require(re.fullmatch(r"[0-9a-f]{40}", manifest["source_sha"]), "Invalid source commit")
    require(re.fullmatch(r"[A-Za-z0-9_.-]+\.zip", manifest["artifact"]), "Invalid package filename")
    require(set(manifest["files"]) == {manifest["artifact"], "notes.md", "release.json"}, "Unexpected bundle contents")
    require({p.name for p in bundle.iterdir()} == set(manifest["files"]) | {"manifest.json"}, "Unexpected bundle files")
    for name, checksum in manifest["files"].items():
        require(digest(safe_path(bundle, name).read_bytes()) == checksum, f"Bundle file changed: {name}")
    notes((bundle / "notes.md").read_text(), manifest["tag"])
    return manifest


def publish(bundle, approval, execute=False):
    manifest = verify(bundle, approval)
    if not execute:
        print(f"Would publish {manifest['tag']} to GitHub; no network requests made")
        return
    gh = GitHub(manifest["repository"])
    obj = gh.release(manifest)
    allowed = {manifest["artifact"], "release.json"}
    require({a["name"] for a in gh.assets(obj)} <= allowed, "Existing release has unexpected attachments")
    for name in sorted(allowed):
        gh.asset(obj, name, (bundle / name).read_bytes())
    gh.api(f"/releases/{obj['id']}", "PATCH", {"body": (bundle / "notes.md").read_text(), "draft": False})
    print(f"Published {obj['html_url']}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    p = commands.add_parser("prepare")
    p.add_argument("--root", type=Path, default=Path.cwd())
    p.add_argument("--output", type=Path, required=True)
    p.add_argument("--tag")
    p.add_argument("--allow-dirty", action="store_true")
    for name in ("verify", "publish"):
        p = commands.add_parser(name)
        p.add_argument("--bundle", type=Path, required=True)
        p.add_argument("--approval", required=True)
        if name == "verify":
            p.add_argument("--repository")
            p.add_argument("--source-sha")
        else:
            p.add_argument("--execute", action="store_true")
    args = vars(parser.parse_args())
    command = args.pop("command")
    try:
        globals()[command](**args)
    except (ReleaseError, KeyError, ValueError, OSError) as exc:
        parser.exit(1, f"Release failed: {exc}\n")


if __name__ == "__main__":
    main()
