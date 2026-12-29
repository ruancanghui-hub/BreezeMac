"""Exercise the Flutter cleaner only on disposable projects."""

import contextlib
import io
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import time
import unittest
from unittest.mock import patch

if __package__:
    from . import flutter_space
else:
    import flutter_space


class FlutterSpaceTests(unittest.TestCase):
    payload = bytes.fromhex("90 ab cd ef") + bytes(8188)
    suffix = ".cache.dill.track.dill"

    def setUp(self):
        temp = tempfile.TemporaryDirectory(dir="/private/tmp", prefix="breeze-space-test-")
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.work = self.root / "work"
        self.derived = self.root / "DerivedData"
        self.dart = self.root / ".dartServer"
        self.derived.mkdir()
        self.dart.mkdir()
        self.project = self.work / "演示 App"
        self.build = self.project / "build"
        self.build.mkdir(parents=True)
        (self.project / "lib").mkdir()
        (self.project / "lib/main.dart").write_text("void main() {}\n")
        (self.project / "pubspec.yaml").write_text(
            "name: demo\ndependencies:\n  flutter:\n    sdk: flutter\n"
        )
        (self.project / ".gitignore").write_text("/build/\n.dart_tool/\n")
        self.git("init", "-q")
        self.target = self.build / ("ab12" * 8 + self.suffix)
        self.old = int(time.time()) - 8 * 3600
        self.write_old(self.target)
        busy = patch.object(flutter_space, "busy_paths", return_value=set())
        self.busy = busy.start()
        self.addCleanup(busy.stop)

    def git(self, *args):
        subprocess.run(
            ["/usr/bin/git", *args], cwd=self.project, check=True,
            env={"PATH": "/usr/bin:/bin", "HOME": str(self.root),
                 "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null"},
        )

    def write_old(self, path):
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(self.payload)
        os.utime(path, (self.old, self.old))

    def scan(self, excluded=()):
        return flutter_space.scan(self.work, self.derived, self.dart, excluded=excluded)

    def preview(self):
        items = self.scan()
        self.assertEqual([item.path for item in items], [self.target])
        self.assertEqual(self.target.read_bytes(), self.payload)
        return items

    def test_preview_clean_and_repeat_preserve_sources_and_deliverables(self):
        protected = [
            self.build / "ios/ipa/Demo.ipa",
            self.build / "ios/archive/Demo.xcarchive/Info.plist",
            self.build / "ios/Release-iphoneos/Demo.app.dSYM/Contents/Info.plist",
            self.build / "app/outputs/flutter-apk/app-release.apk",
            self.build / "app/outputs/bundle/release/app-release.aab",
            self.build / "upload.jks",
            self.build / "notes.txt",
            self.build / ("a" * 31 + self.suffix),
            self.build / "custom" / self.target.name,
        ]
        for path in protected:
            self.write_old(path)
        items = self.preview()
        removed = flutter_space.clean(items)
        self.assertEqual([item.path for item in removed], [self.target])
        self.assertFalse(self.target.exists())
        self.assertEqual(self.scan(), [])
        self.assertEqual(flutter_space.clean(items), [])
        for path in protected:
            self.assertEqual(path.read_bytes(), self.payload)
        self.assertEqual((self.project / "lib/main.dart").read_text(), "void main() {}\n")

    def test_git_tracked_file_is_protected_even_if_ignored(self):
        self.git("add", "-f", "--", str(self.target.relative_to(self.project)))
        self.assertEqual(self.scan(), [])
        self.assertEqual(self.target.read_bytes(), self.payload)

    def test_git_add_after_preview_blocks_removal(self):
        items = self.preview()
        self.git("add", "-f", "--", str(self.target.relative_to(self.project)))
        self.assertEqual(flutter_space.clean(items), [])
        self.assertEqual(self.target.read_bytes(), self.payload)

    def test_exclusions_apply_to_scan_and_removal(self):
        items = self.preview()
        for excluded in (self.project, self.build, self.target):
            with self.subTest(excluded=excluded):
                self.assertEqual(self.scan(excluded=[excluded]), [])
                self.assertEqual(flutter_space.clean(items, excluded=[excluded]), [])
                self.assertEqual(self.target.read_bytes(), self.payload)

    def test_file_opened_after_preview_is_kept(self):
        items = self.preview()
        self.busy.return_value = {self.target}
        self.assertEqual(flutter_space.clean(items), [])
        self.assertEqual(self.target.read_bytes(), self.payload)

    def test_recent_file_and_wrong_magic_are_kept(self):
        self.target.touch()
        other = self.build / ("c" * 32 + self.suffix)
        other.write_bytes(b"text" + self.payload[4:])
        os.utime(other, (self.old, self.old))
        self.assertEqual(self.scan(), [])
        self.assertTrue(self.target.exists())
        self.assertTrue(other.exists())

    def test_modified_file_is_not_removed(self):
        items = self.preview()
        self.target.write_bytes(self.payload + b"updated")
        self.assertEqual(flutter_space.clean(items), [])
        self.assertEqual(self.target.read_bytes(), self.payload + b"updated")

    def test_replacement_with_same_size_and_mtime_is_not_removed(self):
        items = self.preview()
        other = self.root / "replacement"
        self.write_old(other)
        other.replace(self.target)
        self.assertEqual(flutter_space.clean(items), [])
        self.assertEqual(self.target.read_bytes(), self.payload)

    def test_linked_file_and_swapped_build_directory_are_not_followed(self):
        items = self.preview()
        elsewhere = self.root / "outside"
        self.build.rename(elsewhere)
        self.build.symlink_to(elsewhere, target_is_directory=True)
        self.assertEqual(self.scan(), [])
        self.assertEqual(flutter_space.clean(items), [])
        self.build.unlink()
        self.build.mkdir()
        original = elsewhere / self.target.name
        self.target.symlink_to(original)
        self.assertEqual(self.scan(), [])
        self.assertEqual(flutter_space.clean(items), [])
        self.assertTrue(self.target.is_symlink())
        self.assertEqual(original.read_bytes(), self.payload)

    def test_hard_link_is_kept(self):
        os.link(self.target, self.root / "copy")
        self.assertEqual(self.scan(), [])
        self.assertEqual(self.target.read_bytes(), self.payload)

    def test_non_flutter_project_is_kept(self):
        (self.project / "pubspec.yaml").write_text("name: dart_only\n")
        self.assertEqual(self.scan(), [])
        self.assertEqual(self.target.read_bytes(), self.payload)



    def age_tree(self, root):
        for path in [root, *root.rglob("*")]:
            os.utime(path, (self.old, self.old), follow_symlinks=False)

    def debug(self):
        group = self.project / ".dart_tool/flutter_build" / ("af" * 16)
        for name in ("app.dill", "kernel_snapshot_program.d", ".filecache", "outputs.json",
                     "debug_unpack_ios.stamp", "App.framework/App"):
            self.write_old(group / name)
        self.age_tree(group)
        return group

    def test_debug_group_is_removed_and_release_or_unknown_group_is_kept(self):
        group = self.debug()
        for letter, filename in [("a", "release_unpack_ios.stamp"), ("b", "custom.txt")]:
            copy = group.with_name(letter * 32)
            shutil.copytree(group, copy)
            self.write_old(copy / filename)
            self.age_tree(copy)
        items = self.scan()
        self.assertEqual({x.path for x in items}, {group, self.target})
        self.assertEqual(len(flutter_space.clean(items)), 2)
        self.assertTrue((group.with_name("a" * 32) / "release_unpack_ios.stamp").is_file())
        self.assertTrue((group.with_name("b" * 32) / "custom.txt").is_file())
        self.assertEqual(self.scan(), [])

    def test_nested_mutation_and_open_file_protect_group(self):
        group = self.debug()
        items = [x for x in self.scan() if x.path == group]
        self.assertEqual(len(items), 1)
        self.busy.return_value = {group / "App.framework/App"}
        self.assertEqual(flutter_space.clean(items), [])
        self.busy.return_value = set()
        self.write_old(group / "App.framework/extra")
        self.age_tree(group)
        self.assertEqual(flutter_space.clean(items), [])
        self.assertTrue((group / "App.framework/extra").exists())

    def test_debug_bundles_keep_symbol_and_signed_outputs(self):
        config = self.build / "ios/Debug-dev-iphonesimulator"
        self.write_old(config / ".last_build_id")
        for name in ("Runner.app/Runner", "Runner.app/Frameworks/App.framework/flutter_assets/kernel_blob.bin",
                     "App.framework/App", "App.framework/flutter_assets/kernel_blob.bin",
                     "Runner.app.dSYM/file", "Runner.app/embedded.mobileprovision"):
            self.write_old(config / name)
        self.age_tree(config)
        self.assertEqual({i.path for i in self.scan()}, {self.target, config / "App.framework"})
        flutter_space.clean(self.scan())
        self.assertTrue((config / "Runner.app.dSYM/file").is_file())
        self.assertTrue((config / "Runner.app/embedded.mobileprovision").is_file())

    def test_unknown_or_linked_analysis_file_keeps_cache(self):
        self.dart = self.dart / ".analysis-driver"
        valid = self.dart / "01" / ("01" * 16 + ".linked.digest")
        self.write_old(valid)
        self.age_tree(self.dart)
        self.assertIn(self.dart, {x.path for x in self.scan()})
        bad = self.dart / "unknown"
        self.write_old(bad)
        self.age_tree(self.dart)
        self.preview()
        bad.unlink()
        valid.unlink()
        valid.symlink_to(self.target)
        self.age_tree(self.dart)
        self.preview()

    def test_xcode_index_and_intermediates_leave_packages_archives_and_symbols(self):
        base = self.derived / ("Runner-" + "a" * 28)
        cache = base / "Build/Intermediates.noindex/ExplicitPrecompiledModules"
        index = base / "Index.noindex/DataStore"
        kept = [base / "SourcePackages/checkouts/code", base / "Build/Products/demo.dSYM/foo",
                base / "Build/Intermediates.noindex/ArchiveIntermediates/app", base / "Logs/Test"]
        for path in [cache / "module.pcm", index / "index", *kept]:
            self.write_old(path)
        self.age_tree(base)
        items = self.scan()
        self.assertEqual({i.path for i in items}, {self.target, cache, index})
        self.assertEqual(len(flutter_space.clean(items)), 3)
        self.assertTrue(all(p.is_file() for p in kept))
        self.assertFalse(index.exists())
        self.assertFalse(cache.exists())

    def test_cancel_and_confirm_use_only_this_scan(self):
        (self.root / "Library/Logs").mkdir(parents=True)
        with patch.multiple(flutter_space, HOME=self.root, WORK=self.work,
                            DERIVED=self.derived, DART=self.dart), \
                patch.object(flutter_space, "settings", return_value=[]), \
                patch("sys.argv", ["flutter_space.py", "--ask"]), \
                patch("builtins.input", side_effect=["", "y"]), \
                contextlib.redirect_stdout(io.StringIO()):
            flutter_space.main()
            self.assertTrue(self.target.is_file())
            flutter_space.main()
            self.assertFalse(self.target.exists())
        logs = list((self.root / "Library/Logs").glob("Breeze-*/cleanup.tsv"))
        self.assertEqual(len(logs), 2)
        self.assertEqual(sum("已删除" in p.read_text() for p in logs), 1)

    def test_directory_changed_during_staging_is_restored(self):
        group = self.debug()
        items = [x for x in self.scan() if x.path == group]
        original = Path.rename

        def changed(path, dest):
            result = original(path, dest)
            if path == group:
                (dest / "new.txt").write_text("keep me")
            return result

        with patch.object(Path, "rename", changed), contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(flutter_space.clean(items), [])
        self.assertEqual((group / "new.txt").read_text(), "keep me")
        self.assertEqual((group / "app.dill").read_bytes(), self.payload)
        self.assertEqual(list(group.parent.glob(".breeze-check-*")), [])


if __name__ == "__main__":
    unittest.main()
