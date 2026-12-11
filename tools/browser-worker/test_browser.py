"""Exercise approval and save behavior in Chromium against an isolated editor fixture."""

import json
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import worker


HTML = """<!doctype html><title>Fixture editor</title>
<label>Title <input id='title'></label><label>Body <textarea id='body'></textarea></label>
<button id='save' onclick="window.saves++; document.querySelector('#success').hidden=false">Publish</button>
<p id='success' hidden>Saved</p><script>window.saves=0;</script>"""


class FixtureBrowser(worker.Browser):
    def fixture(self):
        self.page.route("https://fixture.invalid/**", lambda route: route.fulfill(body=HTML, content_type="text/html"))

    def tamper(self):
        self.page.locator("#body").fill("Changed after review")

    def state(self):
        return {"saves": self.page.evaluate("window.saves"), "body": self.page.locator("#body").input_value()}

    def cookie(self, set_value=False):
        if set_value:
            self.page.context.add_cookies([{"name": "session-test", "value": "fixture", "domain": "fixture.invalid", "path": "/", "expires": 4102444800}])
        return self.page.context.cookies("https://fixture.invalid")


class BrowserTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.data = patch.object(worker, "DATA", Path(self.tmp.name))
        self.data.start()
        self.addCleanup(self.data.stop)
        self.env = patch.dict(os.environ, {"HEADLESS": "1"})
        self.env.start()
        self.addCleanup(self.env.stop)
        self.recipe = {"repository": "fixture/mod", "hosts": ["fixture.invalid"], "url": "https://fixture.invalid/editor",
                       "fields": {"title": "#title", "body": "#body"}, "save": "#save", "success": "#success"}
        self.settings = patch.object(worker, "config", return_value={"recipes": {"fixture": self.recipe}})
        self.settings.start()
        self.addCleanup(self.settings.stop)
        worker.initialize()
        task = {"id": "post", "key": "fixture/mod:v1.0.0:post", "recipe": "fixture", "title": "Fixture 1.0.0", "body": "Release body\nSecond line"}
        worker.enqueue({"schema": 1, "repository": "fixture/mod", "tag": "v1.0.0", "tasks": [task]}, "fixture/mod", "v1.0.0")
        with worker.db() as connection:
            self.task_id = connection.execute("SELECT id FROM tasks").fetchone()[0]
        self.browser = FixtureBrowser()
        self.browser.call("fixture")
        self.addCleanup(lambda: self.browser.call("_stop"))

    def test_preview_requires_approval_and_changed_text_cannot_publish(self):
        preview = self.browser.call("fill", task_id=self.task_id)
        self.assertEqual(self.browser.call("state")["saves"], 0)
        self.assertEqual(worker.get_task(self.task_id)["state"], "preview")
        with self.assertRaisesRegex(ValueError, "approval"):
            self.browser.call("save", task_id=self.task_id, approval="wrong")
        self.browser.call("tamper")
        with self.assertRaisesRegex(ValueError, "text changed"):
            self.browser.call("save", task_id=self.task_id, approval=preview["approval"])
        preview = self.browser.call("fill", task_id=self.task_id)
        self.browser.call("save", task_id=self.task_id, approval=preview["approval"])
        self.assertEqual(worker.get_task(self.task_id)["state"], "done")
        self.assertEqual(self.browser.call("state")["saves"], 1)
        with self.assertRaises(ValueError):
            self.browser.call("save", task_id=self.task_id, approval=preview["approval"])
        self.assertEqual(self.browser.call("state")["saves"], 1)

    def test_recipe_change_invalidates_preview(self):
        preview = self.browser.call("fill", task_id=self.task_id)
        self.recipe["save"] = "button"
        with self.assertRaisesRegex(ValueError, "changed or expired"):
            self.browser.call("save", task_id=self.task_id, approval=preview["approval"])
        self.assertEqual(self.browser.call("state")["saves"], 0)

    def test_ambiguous_field_cannot_preview(self):
        self.recipe["fields"]["body"] = "input,textarea"
        with self.assertRaisesRegex(ValueError, "exactly one"):
            self.browser.call("fill", task_id=self.task_id)

    def test_session_survives_browser_restart(self):
        self.browser.call("cookie", set_value=True)
        self.browser.call("_stop")
        self.browser = FixtureBrowser()
        self.browser.call("fixture")
        cookies = self.browser.call("cookie")
        self.assertEqual(cookies[0]["name"], "session-test")

    def test_success_marker_already_visible_is_rejected(self):
        self.recipe["success"] = "#save"
        with self.assertRaisesRegex(ValueError, "already visible"):
            self.browser.call("fill", task_id=self.task_id)

    def test_save_without_confirmation_cannot_be_retried(self):
        self.recipe["success"] = "#never"
        preview = self.browser.call("fill", task_id=self.task_id)
        with self.assertRaises(ValueError):
            self.browser.call("save", task_id=self.task_id, approval=preview["approval"])
        self.assertEqual(worker.get_task(self.task_id)["state"], "uncertain")
        self.assertEqual(self.browser.call("state")["saves"], 1)
        with self.assertRaisesRegex(ValueError, "reconciliation"):
            self.browser.call("fill", task_id=self.task_id)
        self.assertEqual(self.browser.call("state")["saves"], 1)


if __name__ == "__main__":
    unittest.main()
