import copy
import importlib.util
import json
import io
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch
import zipfile

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "tools/releasekit"))
import release
import check_run

spec = importlib.util.spec_from_file_location("worker", ROOT / "tools/browser-worker/worker.py")
worker = importlib.util.module_from_spec(spec)
spec.loader.exec_module(worker)


class BundleTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.bundle = Path(self.tmp.name) / "bundle"
        self.git = patch.object(release, "git", side_effect=lambda root, *args: "a" * 40 if args[0] == "rev-parse" else "")
        self.git.start()
        self.addCleanup(self.git.stop)
        self.manifest, self.approval = release.prepare(ROOT, "release.toml", self.bundle)

    def test_real_package_load_list_and_distribution_metadata(self):
        manifest = release.verify(self.bundle, self.approval, "Rambomst/going-once", "a" * 40)
        with zipfile.ZipFile(self.bundle / manifest["artifact"]) as z:
            toc = z.read("GoingOnce/GoingOnce.toc").decode()
            self.assertIn("## Version: v1.6.0", toc)
            for line in toc.splitlines():
                if line and not line.startswith("#"):
                    self.assertIn("GoingOnce/" + line, z.namelist())
            self.assertFalse(any("tools/" in n or "docs/" in n for n in z.namelist()))
        metadata = json.loads((self.bundle / "release.json").read_text())
        self.assertEqual(metadata["releases"][0]["metadata"], [{"flavor": "forever", "interface": 16001}])
        self.assertNotIn("## Categories", (self.bundle / "description.md").read_text())
        self.assertNotIn("\n  ", (self.bundle / "description.md").read_text())
        self.assertIn("\n\nIt also keeps", (self.bundle / "description.md").read_text())

    def test_tampered_artifact_rejected(self):
        (self.bundle / self.manifest["artifact"]).write_bytes(b"changed")
        with self.assertRaisesRegex(release.ReleaseError, "file changed"):
            release.verify(self.bundle, self.approval)

    def test_changed_manifest_rejected(self):
        (self.bundle / "manifest.json").write_bytes(b"{}")
        with self.assertRaisesRegex(release.ReleaseError, "approved manifest"):
            release.verify(self.bundle, self.approval)

    def test_wrong_repository_and_commit_rejected(self):
        for kwargs in ({"repository": "other/repo"}, {"source_sha": "b" * 40}):
            with self.assertRaises(release.ReleaseError):
                release.verify(self.bundle, self.approval, **kwargs)

    def test_preview_cannot_publish(self):
        manifest = dict(self.manifest, dirty=True)
        raw = release.encoded(manifest)
        (self.bundle / "manifest.json").write_bytes(raw)
        with self.assertRaisesRegex(release.ReleaseError, "previews"):
            release.verify(self.bundle, release.digest(raw))

    def test_extra_file_rejected(self):
        (self.bundle / "extra").write_text("no")
        with self.assertRaisesRegex(release.ReleaseError, "Unexpected"):
            release.verify(self.bundle, self.approval)

    def test_deterministic_bundle(self):
        other = Path(self.tmp.name) / "again"
        _, checksum = release.prepare(ROOT, "release.toml", other)
        self.assertEqual(checksum, self.approval)

    def test_default_publish_is_offline(self):
        with patch.object(release, "request", side_effect=AssertionError("network")):
            release.publish(self.bundle, self.approval, "all")

    def test_preparation_refuses_dirty_by_default(self):
        with patch.object(release, "git", return_value=" M source.lua"):
            with self.assertRaisesRegex(release.ReleaseError, "uncommitted"):
                release.prepare(ROOT, "release.toml", Path(self.tmp.name) / "dirty")


class InputTests(unittest.TestCase):
    def test_notes_exact_version(self):
        self.assertEqual(release.notes("# Changes\n\n## v2.0.0\n\nNew.\n\n## v1.0.0\nOld.")[0], "v2.0.0")
        with self.assertRaises(release.ReleaseError):
            release.notes("## v2.0.0\nNew.", "v1.0.0")

    def test_prerelease_stability(self):
        self.assertEqual(release.stability("v1.0.0-alpha.1", "release"), "alpha")
        self.assertEqual(release.stability("v1.0.0-rc.1", "stable"), "beta")

    def test_paths_reject_escape(self):
        for name in ("../secret", "/etc/passwd", "foo/../../secret", "..\\secret"):
            with self.assertRaises(release.ReleaseError):
                release.safe_path(Path("/tmp/bundle"), name)

    def test_prepare_run_identity(self):
        run = {"repository": {"full_name": "me/mod"}, "head_repository": {"full_name": "me/mod"},
               "path": ".github/workflows/prepare-release.yml", "head_branch": "main", "event": "push",
               "status": "completed", "conclusion": "success", "pull_requests": [], "head_sha": "a" * 40}
        self.assertEqual(check_run.validate(run, "me/mod"), "a" * 40)
        for key, value in (("event", "pull_request"), ("head_branch", "feature"), ("conclusion", "failure"),
                           ("head_sha", "main"), ("path", ".github/workflows/unrelated.yml")):
            with self.assertRaises(ValueError):
                check_run.validate(dict(run, **{key: value}), "me/mod")

    def test_wago_refuses_unknown_patch(self):
        with patch.object(release, "request", return_value={"patches": {"forever": ["1.60.1"]}}):
            with self.assertRaisesRegex(release.ReleaseError, "recognise"):
                release.wago(Path("/tmp"), {}, {"patches": {"forever": ["9.9.9"]}}, "token")

    def test_curseforge_does_not_fall_back_to_wrong_client(self):
        with patch.object(release, "request", return_value=[{"id": 1, "name": "1.60.1", "gameVersionTypeID": 517}]):
            with self.assertRaisesRegex(release.ReleaseError, "exact matching"):
                release.curseforge(Path("/tmp"), {}, {"game_version": "1.60.1", "game_version_type": 88568}, "token")

    def test_nexus_upload_uses_v3_file_version_and_mod_changelog(self):
        with tempfile.TemporaryDirectory() as temp:
            bundle = Path(temp)
            (bundle / "mod.zip").write_bytes(b"abcdef")
            (bundle / "notes.md").write_text("Fixed a crash.")
            calls = []

            def api(url, method="GET", headers=None, data=None, json_body=None):
                calls.append((url, method, headers, json_body))
                if url.endswith("/uploads/multipart"):
                    return {"data": {"id": "upload1", "part_size_bytes": 3,
                                     "part_presigned_urls": ["https://storage.example/1", "https://storage.example/2"],
                                     "complete_presigned_url": "https://storage.example/complete"}}
                if url.endswith("/uploads/upload1"):
                    return {"data": {"state": "available"}}
                if url.endswith("/mod-files/12/versions"):
                    return {"data": {"version": {"id": "34"}}}
                return None

            class Response(io.BytesIO):
                headers = {"ETag": '"part"'}

            opener = unittest.mock.Mock()
            opener.open.side_effect = lambda *args, **kwargs: Response(b"")
            with patch.object(release, "request", side_effect=api), patch.object(release.urllib.request, "build_opener", return_value=opener):
                result = release.nexusmods(bundle, {"artifact": "mod.zip", "tag": "v1.2.0"},
                                          {"file_id": "12", "mod_id": "56", "url": "https://www.nexusmods.com/game/mods/78"}, "key")
            self.assertEqual(result["version_id"], "34")
            version = next(c[3] for c in calls if c[0].endswith("/mod-files/12/versions"))
            self.assertEqual(version["version"], "1.2.0")
            self.assertFalse(version["archive_existing_file"])
            self.assertEqual(calls[-1][0], "https://api.nexusmods.com/v3/mods/56/changelogs")
            self.assertEqual(opener.open.call_count, 2)
            for call in opener.open.call_args_list:
                self.assertNotIn("Apikey", call.args[0].headers)


class FakeGitHub:
    def __init__(self):
        self.data = {}
        self.patches = []

    def release(self, manifest):
        return {"id": 1, "html_url": "https://github.com/me/mod/releases/v1.0.0"}

    def assets(self, obj):
        return [{"name": name} for name in self.data]

    def asset(self, obj, name, data, new_only=False):
        if new_only and name in self.data:
            raise release.ReleaseError("another run started")
        if name in self.data and self.data[name] != data:
            raise release.ReleaseError("asset differs")
        self.data[name] = data

    def api(self, *args):
        self.patches.append(args)


class PublicationTests(unittest.TestCase):
    setUp = BundleTests.setUp
    def test_partial_failure_retry_skips_success_and_blocks_uncertain_write(self):
        gh = FakeGitHub()
        with patch.object(release, "GitHub", return_value=gh), patch.object(release, "secret", return_value="redacted"), \
                patch.object(release, "curseforge", return_value={"id": 123}) as cf, \
                patch.object(release, "wago", side_effect=release.ReleaseError("connection lost")) as wago:
            with self.assertRaises(release.ReleaseError):
                release.publish(self.bundle, self.approval, "all", True)
            self.assertIn("releasekit-curseforge-done.json", gh.data)
            self.assertIn("releasekit-wago-started.json", gh.data)
            self.assertNotIn("browser-tasks.json", gh.data)
            with self.assertRaisesRegex(release.ReleaseError, "reconciliation"):
                release.publish(self.bundle, self.approval, "all", True)
            self.assertEqual(cf.call_count, 1)
            self.assertEqual(wago.call_count, 1)
            self.assertEqual(gh.patches, [])

    def test_success_retries_do_not_reupload(self):
        gh = FakeGitHub()
        with patch.object(release, "GitHub", return_value=gh), patch.object(release, "secret", return_value="redacted"), \
                patch.object(release, "curseforge", return_value={"id": 123}) as cf, \
                patch.object(release, "wago", return_value={"status": "accepted"}) as wago, \
                patch.dict("os.environ", {}, clear=True):
            release.publish(self.bundle, self.approval, "all", True)
            release.publish(self.bundle, self.approval, "all", True)
            self.assertEqual(cf.call_count, 1)
            self.assertEqual(wago.call_count, 1)
            self.assertIn("browser-tasks.json", gh.data)
            self.assertEqual(gh.patches[-1][2]["draft"], False)


class QueueTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.patch = patch.object(worker, "DATA", Path(self.tmp.name))
        self.patch.start()
        self.addCleanup(self.patch.stop)
        self.config = patch.object(worker, "config", return_value={"recipes": {"test": {"repository": "me/mod"}}})
        self.config.start()
        self.addCleanup(self.config.stop)
        worker.initialize()
        self.document = {"schema": 1, "repository": "me/mod", "tag": "v1.0.0", "tasks": [
            {"id": "post", "key": "me/mod:v1.0.0:post", "recipe": "test", "title": "Release", "body": "Update"}]}

    def test_duplicate_sync_does_not_create_duplicate_post(self):
        worker.enqueue(self.document, "me/mod", "v1.0.0")
        worker.enqueue(self.document, "me/mod", "v1.0.0")
        with worker.db() as connection:
            self.assertEqual(connection.execute("SELECT count(*) FROM tasks").fetchone()[0], 1)

    def test_changed_same_version_is_rejected(self):
        worker.enqueue(self.document, "me/mod", "v1.0.0")
        changed = copy.deepcopy(self.document)
        changed["tasks"][0]["body"] = "different"
        with self.assertRaisesRegex(ValueError, "changed"):
            worker.enqueue(changed, "me/mod", "v1.0.0")

    def test_restart_after_save_requires_reconciliation(self):
        worker.enqueue(self.document, "me/mod", "v1.0.0")
        with worker.db() as connection:
            task_id = connection.execute("SELECT id FROM tasks").fetchone()[0]
        worker.record(task_id, "saving")
        worker.initialize()
        self.assertEqual(worker.get_task(task_id)["state"], "uncertain")

    def test_cross_project_recipe_is_rejected(self):
        with self.assertRaises(ValueError):
            worker.enqueue(dict(self.document, repository="other/mod"), "other/mod", "v1.0.0")


if __name__ == "__main__":
    unittest.main()
