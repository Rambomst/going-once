import importlib.util
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch
import zipfile

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("release", ROOT / ".github/release.py")
release = importlib.util.module_from_spec(spec)
spec.loader.exec_module(release)
spec = importlib.util.spec_from_file_location("check_run", ROOT / ".github/check_run.py")
check_run = importlib.util.module_from_spec(spec)
spec.loader.exec_module(check_run)


class ReleaseTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.bundle = Path(self.temp.name) / "bundle"
        mock = patch.object(release, "git", side_effect=lambda root, *args: "a" * 40 if args[0] == "rev-parse" else "")
        mock.start()
        self.addCleanup(mock.stop)
        self.manifest, self.approval = release.prepare(ROOT, self.bundle)

    def test_only_addon_files_and_metadata_are_prepared(self):
        manifest = release.verify(self.bundle, self.approval, self.manifest["repository"], "a" * 40)
        self.assertEqual({p.name for p in self.bundle.iterdir()}, {manifest["artifact"], "release.json", "notes.md", "manifest.json"})
        with zipfile.ZipFile(self.bundle / manifest["artifact"]) as archive:
            toc_name = next(n for n in archive.namelist() if n.endswith(".toc"))
            toc = archive.read(toc_name).decode()
            self.assertIn("## Version: " + manifest["tag"], toc)
            for line in toc.splitlines():
                if line.strip() and not line.startswith("#"):
                    self.assertIn(toc_name.split("/")[0] + "/" + line.strip(), archive.namelist())
            self.assertFalse(any("docs/" in n or "tools/" in n or "announcement" in n for n in archive.namelist()))
        metadata = json.loads((self.bundle / "release.json").read_text())
        self.assertEqual(metadata["releases"][0]["metadata"], [{"flavor": "forever", "interface": 16001}])

    def test_tampering_is_rejected(self):
        (self.bundle / self.manifest["artifact"]).write_bytes(b"changed")
        with self.assertRaisesRegex(release.ReleaseError, "file changed"):
            release.verify(self.bundle, self.approval)

    def test_added_publishing_material_is_rejected(self):
        (self.bundle / "announcement.md").write_text("private")
        with self.assertRaisesRegex(release.ReleaseError, "Unexpected"):
            release.verify(self.bundle, self.approval)

    def test_legacy_mixed_bundle_is_rejected(self):
        value = dict(self.manifest, schema=1)
        raw = release.encoded(value)
        (self.bundle / "manifest.json").write_bytes(raw)
        with self.assertRaisesRegex(release.ReleaseError, "addon-only"):
            release.verify(self.bundle, release.digest(raw))

    def test_wrong_source_or_repository_is_rejected(self):
        for kwargs in ({"repository": "other/mod"}, {"source_sha": "b" * 40}):
            with self.assertRaises(release.ReleaseError):
                release.verify(self.bundle, self.approval, **kwargs)

    def test_dirty_source_and_preview_are_rejected(self):
        with patch.object(release, "git", return_value=" M source.lua"):
            with self.assertRaisesRegex(release.ReleaseError, "uncommitted"):
                release.prepare(ROOT, Path(self.temp.name) / "dirty")
        raw = release.encoded(dict(self.manifest, dirty=True))
        (self.bundle / "manifest.json").write_bytes(raw)
        with self.assertRaisesRegex(release.ReleaseError, "previews"):
            release.verify(self.bundle, release.digest(raw))

    def test_deterministic_package(self):
        _, checksum = release.prepare(ROOT, Path(self.temp.name) / "again")
        self.assertEqual(checksum, self.approval)

    def test_default_publish_is_offline(self):
        with patch.object(release, "request", side_effect=AssertionError("network")):
            release.publish(self.bundle, self.approval)

    def test_publication_uploads_only_install_assets(self):
        with patch.object(release, "GitHub") as cls:
            client = cls.return_value
            client.release.return_value = {"id": 1, "html_url": "https://github.com/me/mod/releases/tag/v1.0.0"}
            client.assets.return_value = []
            release.publish(self.bundle, self.approval, True)
            self.assertEqual({call.args[1] for call in client.asset.call_args_list}, {self.manifest["artifact"], "release.json"})
            self.assertEqual(client.api.call_args.args[2], {"body": (self.bundle / "notes.md").read_text(), "draft": False})

    def test_unexpected_existing_assets_block_publication(self):
        with patch.object(release, "GitHub") as cls:
            cls.return_value.assets.return_value = [{"name": "browser-tasks.json"}]
            with self.assertRaisesRegex(release.ReleaseError, "unexpected attachments"):
                release.publish(self.bundle, self.approval, True)
            cls.return_value.asset.assert_not_called()

    def test_preparation_run_must_be_successful_main(self):
        run = {"repository": {"full_name": "me/mod"}, "head_repository": {"full_name": "me/mod"},
               "path": ".github/workflows/prepare-release.yml", "head_branch": "main", "event": "push",
               "status": "completed", "conclusion": "success", "pull_requests": [], "head_sha": "a" * 40}
        self.assertEqual(check_run.validate(run, "me/mod"), "a" * 40)
        for key, value in (("event", "pull_request"), ("head_branch", "feature"), ("conclusion", "failure"), ("head_sha", "main")):
            with self.assertRaises(ValueError):
                check_run.validate(dict(run, **{key: value}), "me/mod")

    def test_escape_paths_rejected(self):
        for name in ("../secret", "/etc/passwd", "foo/../../secret", "..\\secret"):
            with self.assertRaises(release.ReleaseError):
                release.safe_path(Path("/tmp/bundle"), name)


if __name__ == "__main__":
    unittest.main()
