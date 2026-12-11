#!/usr/bin/env python3
"""Persistent browser and approval queue for release descriptions and announcements."""

import base64
import hashlib
import hmac
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import queue
import re
import sqlite3
import threading
import time
import urllib.parse
import urllib.request
import uuid

ROOT = Path(__file__).parent
DATA = Path(os.environ.get("WORKER_DATA", "/data"))
CONFIG = Path(os.environ.get("WORKER_CONFIG", "/config/config.json"))


def canonical(value):
    return json.dumps(value, sort_keys=True, separators=(",", ":"))


def checksum(value):
    return hashlib.sha256(canonical(value).encode()).hexdigest()


def db():
    connection = sqlite3.connect(DATA / "queue.sqlite3", timeout=30)
    connection.row_factory = sqlite3.Row
    return connection


def initialize():
    DATA.mkdir(parents=True, exist_ok=True)
    (DATA / "screenshots").mkdir(exist_ok=True)
    with db() as connection:
        connection.execute("PRAGMA journal_mode=WAL")
        connection.execute("CREATE TABLE IF NOT EXISTS tasks (id TEXT PRIMARY KEY, task_key TEXT UNIQUE, payload TEXT, digest TEXT, state TEXT, detail TEXT, approval TEXT, updated REAL)")
        connection.execute("CREATE TABLE IF NOT EXISTS events (id INTEGER PRIMARY KEY, task_id TEXT, action TEXT, detail TEXT, created REAL)")
        connection.execute("UPDATE tasks SET state='uncertain', detail='Worker restarted during a save', approval=NULL WHERE state='saving'")
        connection.execute("UPDATE tasks SET state='pending', detail='Preview expired on restart', approval=NULL WHERE state='preview'")


def config():
    value = json.loads(CONFIG.read_text())
    overrides = DATA / "recipes.json"
    if overrides.exists():
        for name, recipe in json.loads(overrides.read_text()).items():
            if name in value["recipes"]:
                value["recipes"][name].update(recipe)
    return value


def configure(recipe_name, settings):
    recipe = config()["recipes"][recipe_name]
    if set(settings) - {"url", "before", "fields", "save", "success"}:
        raise ValueError("Only editor bindings can be changed here")
    parsed = urllib.parse.urlsplit(settings.get("url", recipe["url"]))
    if parsed.scheme != "https" or parsed.username or parsed.hostname not in recipe["hosts"]:
        raise ValueError("Editor URL must use an allowed host")
    path = DATA / "recipes.json"
    current = json.loads(path.read_text()) if path.exists() else {}
    current[recipe_name] = settings
    temporary = path.with_suffix(".tmp")
    temporary.write_text(canonical(current))
    temporary.replace(path)
    return {"configured": recipe_name}


def get_task(task_id):
    with db() as connection:
        row = connection.execute("SELECT * FROM tasks WHERE id=?", (task_id,)).fetchone()
    if row is None:
        raise ValueError("Unknown task")
    return dict(row)


def record(task_id, state, detail="", approval=None):
    with db() as connection:
        connection.execute("UPDATE tasks SET state=?, detail=?, approval=?, updated=? WHERE id=?",
                           (state, detail, approval, time.time(), task_id))
        connection.execute("INSERT INTO events(task_id,action,detail,created) VALUES(?,?,?,?)",
                           (task_id, state, detail, time.time()))


def enqueue(document, repository, tag):
    if document.get("schema") != 1 or document.get("repository") != repository or document.get("tag") != tag:
        raise ValueError("Release task identity mismatch")
    recipes = config()["recipes"]
    with db() as connection:
        for task in document["tasks"]:
            if task["recipe"] not in recipes:
                raise ValueError(f"Recipe is not configured: {task['recipe']}")
            recipe = recipes[task["recipe"]]
            if recipe["repository"] != repository or task["key"] != f"{repository}:{tag}:{task['id']}":
                raise ValueError("Recipe or task belongs to another project")
            if len(task["body"]) > 100000:
                raise ValueError("Task body is too large")
            payload, fingerprint = canonical(task), checksum(task)
            old = connection.execute("SELECT digest FROM tasks WHERE task_key=?", (task["key"],)).fetchone()
            if old and old["digest"] != fingerprint:
                raise ValueError("A queued release changed. Use a new version")
            connection.execute("INSERT OR IGNORE INTO tasks VALUES(?,?,?,?,?,?,?,?)",
                               (uuid.uuid4().hex, task["key"], payload, fingerprint, "pending", "", None, time.time()))


def fetch_json(url):
    request = urllib.request.Request(url, headers={"User-Agent": "releasekit-browser/1", "Accept": "application/vnd.github+json"})
    with urllib.request.urlopen(request, timeout=30) as response:
        data = response.read(2_000_001)
        if len(data) > 2_000_000:
            raise ValueError("Release metadata is too large")
        return json.loads(data)


def sync_releases():
    added = []
    for repository in config()["repositories"]:
        if not re.fullmatch(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+", repository):
            raise ValueError("Invalid repository")
        releases = fetch_json(f"https://api.github.com/repos/{repository}/releases?per_page=10")
        releases = [r for r in releases if not r["draft"] and not r["prerelease"]]
        if not releases:
            continue
        release = max(releases, key=lambda r: r["published_at"])
        asset = next((a for a in release["assets"] if a["name"] == "browser-tasks.json"), None)
        if not asset:
            continue
        url = asset["browser_download_url"]
        if not url.startswith(f"https://github.com/{repository}/releases/download/"):
            raise ValueError("Unexpected release asset URL")
        document = fetch_json(url)
        enqueue(document, repository, release["tag_name"])
        added.append(repository + ":" + release["tag_name"])
        current_keys = {task["key"] for task in document["tasks"]}
        with db() as connection:
            rows = connection.execute("SELECT id, task_key FROM tasks WHERE state IN ('pending','preview')").fetchall()
        for row in rows:
            if row["task_key"].startswith(repository + ":") and row["task_key"] not in current_keys:
                record(row["id"], "superseded", "A newer published release is queued")
    return added


class Browser:
    def __init__(self):
        self.commands = queue.Queue()
        self.page = None
        self.preview = None
        self.ready = threading.Event()
        self.error = None
        threading.Thread(target=self.run, daemon=True).start()

    def run(self):
        try:
            from playwright.sync_api import sync_playwright
            with sync_playwright() as playwright:
                context = playwright.chromium.launch_persistent_context(
                    str(DATA / "profile"), headless=os.environ.get("HEADLESS") == "1",
                    viewport={"width": 1440, "height": 1000}, accept_downloads=False)
                self.page = context.pages[0] if context.pages else context.new_page()
                self.page.set_default_timeout(10000)
                self.ready.set()
                while True:
                    command, args, reply = self.commands.get()
                    if command == "_stop":
                        context.close()
                        reply.put((True, None))
                        break
                    try:
                        reply.put((True, getattr(self, command)(**args)))
                    except Exception as exc:
                        reply.put((False, str(exc).split("Call log:")[0][:500]))
        except Exception as exc:
            self.error = type(exc).__name__
            self.ready.set()

    def call(self, command, **args):
        if not self.ready.wait(30) or self.error:
            raise ValueError("Browser unavailable: " + (self.error or "startup timeout"))
        reply = queue.Queue()
        self.commands.put((command, args, reply))
        try:
            ok, value = reply.get(timeout=60)
        except queue.Empty:
            raise ValueError("Browser command timed out; inspect its state before continuing") from None
        if not ok:
            raise ValueError(value)
        return value

    def invalidate(self):
        if self.preview:
            task_id = self.preview[0]
            if get_task(task_id)["state"] == "preview":
                record(task_id, "pending", "Browser page changed; prepare again")
        self.preview = None

    def recipe(self, name):
        recipe = config()["recipes"][name]
        if not recipe.get("url"):
            raise ValueError("Set the recipe editor URL first")
        parsed = urllib.parse.urlsplit(recipe["url"])
        if parsed.scheme != "https" or parsed.username or parsed.hostname not in recipe["hosts"]:
            raise ValueError("Editor URL is outside the recipe's allowed hosts")
        return recipe

    def check_host(self, recipe):
        if urllib.parse.urlsplit(self.page.url).hostname not in recipe["hosts"]:
            raise ValueError("Browser is on another host. Finish signing in, then preview again")

    def open(self, recipe_name):
        self.invalidate()
        recipe = self.recipe(recipe_name)
        self.page.goto(recipe["url"], wait_until="domcontentloaded")
        return {"url": self.page.url}

    def inspect(self):
        script = "elements => elements.filter(e => e.getClientRects().length).map(e => ({tag:e.tagName,id:e.id,name:e.getAttribute('name'),role:e.getAttribute('role'),label:e.getAttribute('aria-label'),text:e.innerText?.slice(0,100),type:e.getAttribute('type')}))"
        return {"url": self.page.url, "frames": [{"url": frame.url, "name": frame.name,
                "elements": frame.locator("input, textarea, [contenteditable=true], button, [role=button]").evaluate_all(script)}
                for frame in self.page.frames]}

    def locator(self, selector):
        if isinstance(selector, dict):
            node = self.page.frame_locator(selector["frame"]).locator(selector["selector"])
        else:
            node = self.page.locator(selector)
        if node.count() != 1 or not node.is_visible():
            raise ValueError("Selector must match exactly one visible element")
        return node

    def fill(self, task_id):
        self.invalidate()
        task = get_task(task_id)
        if task["state"] not in {"pending", "preview", "failed"}:
            raise ValueError("Task needs reconciliation or is already complete")
        payload = json.loads(task["payload"])
        recipe = self.recipe(payload["recipe"])
        if not recipe.get("fields") or not recipe.get("save") or not recipe.get("success"):
            raise ValueError("Calibrate the fields, save button and success selector before previewing")
        self.page.goto(recipe["url"], wait_until="domcontentloaded")
        self.check_host(recipe)
        for selector in recipe.get("before", []):
            self.locator(selector).click()
        for field, selector in recipe["fields"].items():
            if field not in {"title", "summary", "body"}:
                raise ValueError("Unknown content field")
            self.locator(selector).fill(payload[field])
        if self.page.locator(recipe["success"]).count() and self.page.locator(recipe["success"]).is_visible():
            raise ValueError("Success marker is already visible; select a marker that appears only after saving")
        self.locator(recipe["save"])
        self.page.screenshot(path=str(DATA / "screenshots" / f"{task_id}.png"), full_page=True)
        approval = uuid.uuid4().hex
        self.preview = (task_id, checksum(recipe), time.monotonic(), self.page.url)
        record(task_id, "preview", "Check the browser screenshot and text before approving", approval)
        return {"approval": approval, "url": self.page.url}

    def save(self, task_id, approval):
        task = get_task(task_id)
        payload = json.loads(task["payload"])
        recipe = self.recipe(payload["recipe"])
        if task["state"] != "preview" or not hmac.compare_digest(task["approval"] or "", approval):
            raise ValueError("Preview approval is missing or expired")
        if not self.preview or self.preview[0] != task_id or self.preview[1] != checksum(recipe) or time.monotonic() - self.preview[2] > 600:
            raise ValueError("Preview changed or expired; prepare again")
        if self.page.url != self.preview[3]:
            raise ValueError("Browser navigated after preview; prepare again")
        self.check_host(recipe)
        for field, selector in recipe["fields"].items():
            node = self.locator(selector)
            actual = node.evaluate("e => ('value' in e ? e.value : e.innerText)")
            if actual.replace("\r\n", "\n").strip() != payload[field].strip():
                raise ValueError("Editor text changed after preview")
        marker = self.page.locator(recipe["success"])
        if marker.count() and marker.is_visible():
            raise ValueError("Success marker appeared before approval; inspect the page and prepare again")
        record(task_id, "saving", "Save requested")
        self.preview = None
        try:
            self.locator(recipe["save"]).click()
            self.page.locator(recipe["success"]).wait_for(state="visible", timeout=20000)
            self.check_host(recipe)
            self.page.screenshot(path=str(DATA / "screenshots" / f"{task_id}-saved.png"), full_page=True)
            record(task_id, "done", self.page.url)
        except Exception:
            record(task_id, "uncertain", "Save was attempted. Check the site before retrying")
            raise
        return {"url": self.page.url}


class Handler(BaseHTTPRequestHandler):
    browser = None
    password = ""

    def log_message(self, format, *args):
        pass

    def authorized(self):
        value = self.headers.get("Authorization", "")
        expected = "Basic " + base64.b64encode(("release:" + self.password).encode()).decode()
        return hmac.compare_digest(value, expected)

    def send(self, status, body, content_type="application/json"):
        if not isinstance(body, bytes):
            body = json.dumps(body).encode()
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        if status == 401:
            self.send_header("WWW-Authenticate", 'Basic realm="Release worker"')
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        if not self.authorized():
            return self.send(401, {"error": "Sign in as release"})
        path = urllib.parse.urlsplit(self.path).path
        if path == "/":
            return self.send(200, (ROOT / "index.html").read_bytes(), "text/html; charset=utf-8")
        if path == "/api/state":
            with db() as connection:
                tasks = [dict(row) for row in connection.execute("SELECT * FROM tasks ORDER BY updated DESC")]
            return self.send(200, {"tasks": tasks, "recipes": config()["recipes"]})
        match = re.fullmatch(r"/screenshots/([0-9a-f]{32}(?:-saved)?)\.png", path)
        if match:
            file = DATA / "screenshots" / f"{match[1]}.png"
            if file.exists():
                return self.send(200, file.read_bytes(), "image/png")
        return self.send(404, {"error": "Not found"})

    def do_POST(self):
        if not self.authorized():
            return self.send(401, {"error": "Sign in required"})
        if self.headers.get("X-Release-Worker") != "1" or self.headers.get("Content-Type") != "application/json":
            return self.send(403, {"error": "Invalid request origin or content type"})
        try:
            length = int(self.headers.get("Content-Length", "0"))
            if length > 100000 or length < 2:
                raise ValueError("Invalid request size")
            args = json.loads(self.rfile.read(length))
            command = self.path.removeprefix("/api/")
            if command == "sync":
                result = sync_releases()
            elif command in {"open", "inspect", "fill", "save"}:
                result = self.browser.call(command, **args)
            elif command == "configure":
                result = configure(**args)
            elif command == "reconcile":
                task = get_task(args["task_id"])
                if task["state"] not in {"uncertain", "failed"} or args["outcome"] not in {"done", "pending"}:
                    raise ValueError("Only uncertain or failed tasks can be reconciled")
                if not args.get("evidence", "").startswith("https://"):
                    raise ValueError("Provide the inspected page URL as evidence")
                record(task["id"], args["outcome"], "Reconciled: " + args["evidence"])
                result = {"state": args["outcome"]}
            else:
                return self.send(404, {"error": "Unknown action"})
            return self.send(200, result)
        except Exception as exc:
            return self.send(400, {"error": str(exc)[:500]})


def poll():
    while True:
        try:
            sync_releases()
        except Exception as exc:
            print("Release sync failed: " + type(exc).__name__, flush=True)
        time.sleep(300)


def main():
    initialize()
    password = Path(os.environ.get("WORKER_PASSWORD_FILE", "/run/secrets/worker_password")).read_text().strip()
    if len(password) < 16:
        raise ValueError("Worker password must have at least 16 characters")
    Handler.password = password
    Handler.browser = Browser()
    threading.Thread(target=poll, daemon=True).start()
    ThreadingHTTPServer(("0.0.0.0", 8765), Handler).serve_forever()


if __name__ == "__main__":
    main()
