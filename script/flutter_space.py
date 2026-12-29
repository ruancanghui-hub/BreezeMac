#!/usr/bin/python3
"""Local developer cache audit. No arguments means preview only."""
import argparse
import collections
import dataclasses
import hashlib
import os
from pathlib import Path
import plistlib
import re
import shutil
import stat
import subprocess
import tempfile
import time
import unicodedata


HOME = Path.home()
WORK = HOME / "Documents/work"
DERIVED = HOME / "Library/Developer/Xcode/DerivedData"
DART = HOME / ".dartServer/.analysis-driver"
AGE = 6 * 3600
DILL = re.compile(r"[a-f0-9]{32}\.cache\.dill\.track\.dill")
ANALYSIS = re.compile(r"[a-f0-9]{32}\.(?:unlinked2|linked|resolved2?)(?:\.digest)?(?:-temp-\d+)?")
PRIVATE = (".ipa", ".apk", ".aab", ".dsym", ".xcarchive", ".xcresult", ".p8",
           ".p12", ".key", ".pem", ".jks", ".keystore", ".provisionprofile",
           ".mobileprovision", ".dart", ".swift", ".xcodeproj", ".zip", ".sql")
DEBUG_FILES = set("""
.filecache outputs.json app.dill App.framework IssueLaunchRootViewControllerAccess.stamp
debug_unpack_ios.stamp debug_ios_bundle_flutter_assets.stamp debug_ios_lldb_init.stamp
debug_universal_framework.stamp debug_android_application.stamp dart_build.d dart_build.stamp
dart_build_result.json build_hooks.d build_hooks.stamp build_hooks_result.json link_hooks.d
link_hooks.stamp link_hooks_result.json recorded_uses.json flutter_assets.d
gen_dart_plugin_registrant.stamp gen_l10n_inputs_and_outputs.json gen_localizations.d
gen_localizations.stamp install_code_assets.d install_code_assets.stamp
kernel_snapshot_program.d kernel_snapshot_program.stamp native_assets.json
""".split())


@dataclasses.dataclass(frozen=True)
class Item:
    path: Path
    kind: str
    project: Path
    size: int
    stamp: bytes


def key(path):
    return unicodedata.normalize("NFD", str(path)).casefold().rstrip("/") + "/"


def settings():
    out = subprocess.run(["/usr/bin/defaults", "export", "app.breezemac.cleaner", "-"],
                         capture_output=True)
    if out.returncode:
        if (HOME / "Library/Preferences/app.breezemac.cleaner.plist").exists():
            raise RuntimeError("无法读取轻风的排除设置")
        return []
    prefs = plistlib.loads(out.stdout)
    return [Path(p) for k in ("excluded", "dev.protected") for p in prefs.get(k, [])]


def busy_paths():
    programs = subprocess.check_output(["/bin/ps", "-A", "-o", "comm="], text=True)
    for program in programs.splitlines():
        if re.fullmatch(r"dart(?:vm|aotruntime)?|flutter|xcodebuild|Xcode|swift(?:c|-frontend|-build)?"
                        r"|clang(?:\+\+)?|XCBBuildService|gradle|java|gen_snapshot", Path(program).name):
            raise RuntimeError("检测到开发进程 " + Path(program).name + "，本次暂停清理")
    files = subprocess.run(["/usr/sbin/lsof", "-nP", "-u", str(os.getuid()), "-Fn0"],
                           capture_output=True, timeout=45, check=True)
    if files.stderr or b"n/" not in files.stdout:
        raise RuntimeError("无法核对打开的文件")
    return {Path(os.fsdecode(s[1:])) for s in files.stdout.split(b"\0") if s.startswith(b"n/")}


def ordinary(path):
    return (path.is_absolute() and path.resolve(strict=True) == path
            and path.stat().st_dev == HOME.stat().st_dev and path.stat().st_uid == os.getuid())


def ignored_roots(project):
    """Require Git to ignore the directory, with no tracked descendants."""
    def git(*args):
        return subprocess.run(["/usr/bin/git", "--no-optional-locks", "-c", "core.fsmonitor=false",
                               "-C", project, *args], capture_output=True, timeout=12,
                              env={k: v for k, v in os.environ.items() if not k.startswith("GIT_")})
    roots = set()
    for name in ("build", ".dart_tool/flutter_build"):
        root = project / name
        if not root.is_dir() or not ordinary(root):
            continue
        if git("check-ignore", "-q", "--", name + "/").returncode:
            continue
        tracked = git("ls-files", "-z", "--", name)
        if tracked.returncode == 0 and not tracked.stdout and not tracked.stderr:
            roots.add(root)
    return roots


def kernel(path):
    if not path.is_file() or path.is_symlink():
        return False
    with path.open("rb") as f:
        return f.read(4) == bytes.fromhex("90abcdef")


def flutter_targets(project):
    pub = project / "pubspec.yaml"
    main = project / "lib/main.dart"
    if not (ordinary(project) and main.is_file() and ordinary(main) and ordinary(pub)):
        return
    if not re.search(r"(?m)^\s+sdk:\s*flutter\s*(?:#.*)?$", pub.read_text()):
        return
    for root in ignored_roots(project):
        if root.name == "flutter_build":
            for group in root.iterdir():
                if not re.fullmatch("[0-9a-f]{32}", group.name) or not group.is_dir() or not ordinary(group):
                    continue
                names = set(os.listdir(group))
                if not (names <= DEBUG_FILES and {".filecache", "outputs.json", "kernel_snapshot_program.d",
                                                  "app.dill"} <= names and
                        names.intersection({"debug_unpack_ios.stamp", "debug_android_application.stamp"})):
                    continue
                if not kernel(group / "app.dill"):
                    continue
                if any(not (group / name).is_file() for name in names - {"App.framework"}):
                    continue
                if "App.framework" in names and (
                        set(os.listdir(group / "App.framework")) != {"App"}
                        or not (group / "App.framework/App").is_file()):
                    continue
                yield group, "Flutter 调试编译缓存"
            continue
        for folder in (root, root / "test_cache/build"):
            if folder.is_dir() and ordinary(folder):
                for file in folder.iterdir():
                    if DILL.fullmatch(file.name) and kernel(file):
                        yield file, "Flutter 增量与测试缓存"
        ios = root / "ios"
        if not ios.is_dir() or not ordinary(ios):
            continue
        for config in ios.iterdir():
            if not re.fullmatch(r"Debug(?:-[a-zA-Z0-9_]+)*-iphone(?:simulator|os)", config.name):
                continue
            if not config.is_dir() or not ordinary(config) or not (config / ".last_build_id").is_file():
                continue
            for name, anchors in [
                ("App.framework", ["App", "flutter_assets/kernel_blob.bin"]),
                ("Runner.app", ["Runner", "Frameworks/App.framework/flutter_assets/kernel_blob.bin"]),
                ("Flutter.framework", ["Flutter", "Info.plist", "Headers/Flutter.h"]),
            ]:
                bundle = config / name
                if all((bundle / marker).is_file() for marker in anchors):
                    yield bundle, "Flutter iOS Debug 构建"


def xcode_targets(derived):
    for name in ("ModuleCache.noindex", "SDKExplicitPrecompiledModules"):
        folder = derived / name
        if folder.is_dir() and any(folder.glob("**/*.pcm")):
            yield folder, "Xcode 预编译模块"
    for project in derived.iterdir():
        if not re.fullmatch(r".+-[a-z]{28}", project.name) or not ordinary(project):
            continue
        index = project / "Index.noindex"
        if (index / "DataStore").is_dir() and set(os.listdir(index)) <= {
                "DataStore", "Build", "UniDB", "build-description.json"}:
            for name in ("DataStore", "UniDB"):
                if (index / name).is_dir():
                    yield index / name, "Xcode 索引"
        base = project / "Build/Intermediates.noindex"
        for name in ("ExplicitPrecompiledModules", "SwiftExplicitPrecompiledModules", "XCBuildData"):
            folder = base / name
            if folder.is_dir() and ((folder / "build.db").is_file() if name == "XCBuildData"
                                    else any(folder.glob("*.pcm")) or any(folder.glob("*.swiftmodule"))):
                yield folder, "Xcode 编译中间文件"


def snapshot(path, kind):
    """Measure allocated blocks and fingerprint every entry without following links."""
    device = HOME.stat().st_dev
    cutoff = time.time() - AGE
    digest = hashlib.blake2b()
    size = 0

    def visit(name, full, st, depth):
        nonlocal size
        directory = stat.S_ISDIR(st.st_mode)
        if (st.st_dev != device or st.st_uid != os.getuid() or st.st_mtime > cutoff
                or (not directory and (not stat.S_ISREG(st.st_mode) or st.st_nlink != 1))
                or st.st_flags & (stat.UF_IMMUTABLE | stat.SF_IMMUTABLE | 0x40000000)
                or name.lower() in (".git", ".env", "pubspec.yaml", "sourcepackages")
                or name.lower().endswith(PRIVATE)):
            raise ValueError("受保护、链接或近期变动")
        if kind == "Dart 分析缓存" and depth:
            if not (re.fullmatch("[0-9a-f]{2}", name) if directory else ANALYSIS.fullmatch(name)):
                raise ValueError("未知分析文件")
        digest.update(os.fsencode(name) + b"\0")
        digest.update(str((depth, st.st_ino, st.st_mode, st.st_size, st.st_mtime_ns,
                           st.st_ctime_ns if depth else None)).encode())
        size += st.st_blocks * 512
        if directory:
            with os.scandir(full) as entries:
                for entry in sorted(entries, key=lambda e: e.name):
                    visit(entry.name, entry.path, entry.stat(follow_symlinks=False), depth + 1)

    if not ordinary(path):
        raise ValueError("路径无法确认")
    visit("", path, path.lstat(), 0)
    return size, digest.digest()


def scan(work, derived, dart, excluded=(), progress=lambda message: None):
    items = []
    skip = tuple(map(key, excluded))

    def add(path, kind, project=None):
        if key(path).startswith(skip) or any(s.startswith(key(path)) for s in skip):
            return
        try:
            size, stamp = snapshot(path, kind)
            if size:
                items.append(Item(path, kind, project, size, stamp))
        except (OSError, ValueError):
            pass

    if work.is_dir() and ordinary(work):
        progress("正在核对 Flutter 项目…")
        for folder, dirs, names in os.walk(work, followlinks=False):
            here = Path(folder)
            dirs[:] = [d for d in dirs if not d.startswith(".") and d not in {
                "build", "node_modules", "Pods", "Library", "venv", "vendor", "output",
                "dist", "backups", "third_party", "SourcePackages", "DerivedData"
            } and not d.endswith((".app", ".framework", ".xcarchive", ".bundle"))
                and not any(t in d.lower() for t in ("backup", "备份", ".bak", ".old-"))]
            if key(here).startswith(skip) or len(here.relative_to(work).parts) > 8:
                dirs.clear()
                continue
            if "pubspec.yaml" in names:
                try:
                    for path, kind in flutter_targets(here):
                        add(path, kind, here)
                except (OSError, ValueError, subprocess.SubprocessError):
                    continue
    if derived.is_dir() and ordinary(derived):
        progress("正在核对 Xcode 模块和索引…")
        for path, kind in xcode_targets(derived):
            add(path, kind)
    if dart.is_dir() and dart.name == ".analysis-driver":
        progress("正在核对 Dart 分析缓存…")
        add(dart, "Dart 分析缓存")
    return items


def remove_if_unchanged(item, still_idle):
    # Move to a private sibling first. A newly-created build at the old path must
    # never get swept up by recursive deletion. Re-check every entry after moving.
    path = item.path
    expected = (item.size, item.stamp)
    if snapshot(path, item.kind) != expected or not still_idle():
        return False
    stage = Path(tempfile.mkdtemp(prefix=".breeze-check-", dir=path.parent))
    staged = stage / path.name
    try:
        path.rename(staged)
        if snapshot(staged, item.kind) != expected:
            return False
        if staged.is_dir():
            shutil.rmtree(staged)
        else:
            staged.unlink()
        return True
    finally:
        if os.path.lexists(staged):
            if os.path.lexists(path):
                raise RuntimeError(f"原位置已重新生成，保留待复核内容 {staged}")
            staged.rename(path)
        stage.rmdir()


def clean(items, excluded=(), on_delete=None, progress=lambda message: None):
    if not shutil.rmtree.avoids_symlink_attacks or os.geteuid() == 0:
        raise RuntimeError("请使用当前用户和系统 Python 3")
    done = []
    blocked = tuple(map(key, excluded))
    refresh = 0
    project = active = parents = None

    def idle(item):
        nonlocal refresh, active, parents, project
        path = item.path
        if time.monotonic() >= refresh:
            active = {key(p) for p in busy_paths()}
            parents = {s[:i + 1] for s in active for i, ch in enumerate(s) if ch == "/"}
            refresh = time.monotonic() + 4
            project = None
        return (key(path) not in parents and key(path.parent) not in active
                and (not item.project or key(item.project) not in active))

    for number, item in enumerate(items, 1):
        path = item.path
        if number % 50 == 1 or number == len(items) or item.size >= 1_000_000_000:
            progress(f"正在复核 {number}/{len(items)}  {item.kind}")
        if key(path).startswith(blocked) or any(s.startswith(key(path)) for s in blocked):
            continue
        if not idle(item):
            continue
        try:
            if item.project:
                if item.project != project:
                    targets = set(flutter_targets(item.project))
                    project = item.project
                if (path, item.kind) not in targets:
                    continue
            if remove_if_unchanged(item, lambda: idle(item)):
                done.append(item)
                if on_delete:
                    on_delete(item)
        except (OSError, ValueError, subprocess.SubprocessError) as error:
            print(f"已跳过 {path}（{error}）")
    return done


def free_bytes():
    return shutil.disk_usage(HOME).free


def summary(items):
    groups = collections.Counter()
    projects = collections.Counter()
    for item in items:
        groups[item.kind] += item.size
        if item.project:
            projects[item.project] += item.size
    for kind, size in groups.most_common():
        print(f"  {size / 1e9:7.2f} GB  {kind}")
    print(f"共 {len(items)} 项，目录估算 {sum(x.size for x in items) / 1e9:.2f} GB。共享块只会释放一次。")
    if projects:
        print(f"其中 {len(projects)} 个 Flutter 项目，按缓存大小列出前五项")
        for path, size in projects.most_common(5):
            print(f"  {size / 1e9:7.2f} GB  {path.relative_to(WORK)}")


def main():
    parser = argparse.ArgumentParser(description="预览当前用户的 Flutter、Xcode、Dart 缓存")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--apply", action="store_true", help="永久清理本次扫描并复核通过的缓存")
    mode.add_argument("--ask", action="store_true", help="扫描后先确认")
    args = parser.parse_args()
    print(f"正在检查 {WORK}、Xcode 和 Dart 缓存。保留近 6 小时改动的项目缓存项。", flush=True)
    items = scan(WORK, DERIVED, DART, settings(), lambda s: print(s, flush=True))
    summary(items)
    if not items:
        return
    log = Path(tempfile.mkdtemp(prefix="Breeze-", dir=HOME / "Library/Logs")) / "cleanup.tsv"
    with log.open("x", encoding="utf-8") as stream:
        def record(status, item):
            print(status, item.size, item.kind, item.path, sep="\t", file=stream, flush=True)
        print("状态\t字节\t分类\t路径", file=stream)
        for item in items:
            record("预览", item)
        print(f"本机明细 {log}", flush=True)
        if args.ask:
            print("仅永久删除复核通过的缓存，不经过废纸篓。下次构建、索引会变慢。")
            if input("按回车取消，输入 y 并回车清理  ").strip().lower() != "y":
                return
        elif not args.apply:
            print("只读预览完成。")
            return
        before = free_bytes()
        print(f"清理前可用 {before / 1e9:.2f} GB，正在复核并清理。", flush=True)
        try:
            done = clean(items, settings(), lambda item: record("已删除", item),
                         lambda s: print(s, flush=True))
            removed = set(done)
            for item in items:
                if item not in removed:
                    record("已跳过", item)
            print(f"已清理 {len(done)} 项，跳过 {len(items) - len(done)} 项。")
            summary(done)
        finally:
            after = free_bytes()
            print(f"当前可用 {after / 1e9:.2f} GB，本次变化 {(after - before) / 1e9:+.2f} GB。")


if __name__ == "__main__":
    try:
        main()
    except (RuntimeError, OSError, subprocess.SubprocessError, KeyboardInterrupt, EOFError) as error:
        raise SystemExit(f"已停止。{error}")
