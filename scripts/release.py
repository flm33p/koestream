#!/usr/bin/env python3
"""
KoeStream — Unified Cross-Platform Build & GitHub Release Orchestrator

Features:
- Builds portable release artifacts for Windows (x64 ZIP), Linux (x64 tar.gz),
  and Android (APK), with optional WSL2 Linux cross-build support on Windows.
- Keeps `pubspec.yaml` (`X.Y.Z+Build`) and `rust/Cargo.toml` (`version = "X.Y.Z"`)
  synchronized on version bumps.
- Runs Rust (`cargo clippy`, `cargo test`) and Flutter (`flutter analyze`,
  `flutter test`) verification unless `--skip-tests` is passed.
- Generates `dist_release/SHA256SUMS.txt` and bilingual (EN/ES) release notes
  from Conventional Commits, updating `CHANGELOG.md`.
- Publishes releases and binary assets to GitHub Releases using:
  1. GitHub REST API v3 with `GITHUB_TOKEN` (Python stdlib, zero extra deps), or
  2. Automatic fallback to `gh` CLI (`gh release`) when `GITHUB_TOKEN` is unset.

Usage:
  # Standalone builds (no version bump or git/GitHub ops):
  python scripts/release.py --only-build
  python scripts/release.py --only-build --platform windows
  python scripts/release.py --only-build --platform android
  python scripts/release.py --only-build --platform linux
  python scripts/release.py --only-build --platform all

  # Release workflow:
  python scripts/release.py --dry-run --bump patch
  python scripts/release.py --bump minor
  python scripts/release.py --version 1.0.1
"""

from __future__ import annotations

import argparse
import datetime as dt
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import tarfile
import urllib.error
import urllib.parse
import urllib.request
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
PUBSPEC_PATH = ROOT / "pubspec.yaml"
CARGO_TOML_PATH = ROOT / "rust" / "Cargo.toml"
CHANGELOG_PATH = ROOT / "CHANGELOG.md"
DIST_DIR = ROOT / "dist_release"
GITHUB_API_BASE = "https://api.github.com"
GITHUB_UPLOADS_BASE = "https://uploads.github.com"
GITHUB_API_VERSION = "2022-11-28"


def run_cmd(cmd: list[str], check: bool = True) -> subprocess.CompletedProcess:
    return subprocess.run(
        cmd,
        cwd=str(ROOT),
        capture_output=True,
        text=True,
        encoding="utf-8",
        errors="replace",
        check=check,
    )


def run_streaming(cmd: list[str], label: str, cwd: Path | None = None) -> None:
    print(f"[*] Executing ({label}): {' '.join(cmd)}")
    proc = subprocess.Popen(
        cmd,
        cwd=str(cwd or ROOT),
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        text=True,
        encoding="utf-8",
        errors="replace",
    )
    if proc.stdout:
        for line in iter(proc.stdout.readline, ""):
            print(line, end="")
        proc.stdout.close()
    rc = proc.wait()
    if rc != 0:
        raise RuntimeError(f"{label} failed with exit code {rc}")


def find_flutter() -> str | None:
    fl = shutil.which("flutter") or shutil.which("flutter.bat")
    if fl:
        return fl

    if sys.platform == "win32":
        try:
            import winreg

            for root_key in (winreg.HKEY_CURRENT_USER, winreg.HKEY_LOCAL_MACHINE):
                sub = (
                    r"Environment"
                    if root_key == winreg.HKEY_CURRENT_USER
                    else r"SYSTEM\CurrentControlSet\Control\Session Manager\Environment"
                )
                try:
                    with winreg.OpenKey(root_key, sub) as key:
                        reg_path, _ = winreg.QueryValueEx(key, "Path")
                        for entry in reg_path.split(";"):
                            candidate = Path(entry.strip()) / "flutter.bat"
                            if candidate.is_file():
                                return str(candidate)
                except OSError:
                    continue
        except ImportError:
            pass

        for candidate in (
            Path.home() / "develop" / "flutter" / "bin" / "flutter.bat",
            Path(r"C:\develop\flutter\bin\flutter.bat"),
            Path(r"C:\flutter\bin\flutter.bat"),
            Path(r"C:\src\flutter\bin\flutter.bat"),
            Path(os.path.expandvars(r"%LOCALAPPDATA%\Flutter\bin\flutter.bat")),
        ):
            if candidate.is_file():
                return str(candidate)
    else:
        for candidate in (
            Path.home() / "flutter" / "bin" / "flutter",
            Path.home() / "development" / "flutter" / "bin" / "flutter",
            Path("/opt/flutter/bin/flutter"),
            Path("/usr/local/flutter/bin/flutter"),
            Path("/snap/bin/flutter"),
        ):
            if candidate.is_file() and os.access(candidate, os.X_OK):
                return str(candidate)

    return None


def ensure_flutter_env(custom_bin: str | None = None) -> str:
    flutter_bin = custom_bin or os.environ.get("FLUTTER_BIN") or find_flutter()
    if not flutter_bin:
        raise RuntimeError(
            "Flutter SDK was not found in PATH or standard directories. "
            "Pass --flutter-bin <path> or set FLUTTER_BIN."
        )
    flutter_dir = str(Path(flutter_bin).parent)
    cur_path = os.environ.get("PATH", "")
    if flutter_dir.lower() not in cur_path.lower():
        os.environ["PATH"] = flutter_dir + os.pathsep + cur_path
    return flutter_bin


def parse_pubspec_version() -> tuple[int, int, int, int]:
    content = PUBSPEC_PATH.read_text(encoding="utf-8")
    match = re.search(
        r"^version:\s*(\d+)\.(\d+)\.(\d+)(?:\+(\d+))?",
        content,
        re.MULTILINE,
    )
    if not match:
        raise RuntimeError("Could not find 'version: X.Y.Z+N' in pubspec.yaml")
    major, minor, patch = int(match.group(1)), int(match.group(2)), int(match.group(3))
    build = int(match.group(4)) if match.group(4) else 1
    return major, minor, patch, build


def compute_next_version(bump: str, explicit_version: str | None) -> tuple[str, int]:
    major, minor, patch, build = parse_pubspec_version()
    next_build = build + 1
    if explicit_version:
        clean = explicit_version.lstrip("v")
        if not re.match(r"^\d+\.\d+\.\d+(?:[-+][0-9A-Za-z.-]+)?$", clean):
            raise ValueError(f"Invalid SemVer version: {explicit_version}")
        return clean, next_build
    if bump == "major":
        return f"{major + 1}.0.0", next_build
    if bump == "minor":
        return f"{major}.{minor + 1}.0", next_build
    return f"{major}.{minor}.{patch + 1}", next_build


def write_version_files(version: str, build: int) -> None:
    pubspec = PUBSPEC_PATH.read_text(encoding="utf-8")
    updated_pubspec, count = re.subn(
        r"^version:\s*[^\r\n]+",
        f"version: {version}+{build}",
        pubspec,
        count=1,
        flags=re.MULTILINE,
    )
    if count != 1:
        raise RuntimeError("Failed to update version in pubspec.yaml")
    PUBSPEC_PATH.write_text(updated_pubspec, encoding="utf-8")

    cargo = CARGO_TOML_PATH.read_text(encoding="utf-8")
    updated_cargo, count = re.subn(
        r'(\[workspace\.package\][^\[]*?^version\s*=\s*")([^"]+)(")',
        rf"\g<1>{version}\g<3>",
        cargo,
        count=1,
        flags=re.MULTILINE | re.DOTALL,
    )
    if count != 1:
        raise RuntimeError("Failed to update [workspace.package] version in rust/Cargo.toml")
    CARGO_TOML_PATH.write_text(updated_cargo, encoding="utf-8")
    print(f"[+] Updated pubspec.yaml -> {version}+{build} and rust/Cargo.toml -> {version}")

    app_version_dart = ROOT / "lib" / "core" / "version" / "app_version.dart"
    if app_version_dart.exists():
        dart_text = app_version_dart.read_text(encoding="utf-8")
        dart_updated = re.sub(
            r"(const String kKoeStreamAppVersion = ')([^']+)(';)",
            rf"\g<1>{version}\g<3>",
            dart_text,
            count=1,
        )
        app_version_dart.write_text(dart_updated, encoding="utf-8")
        print(f"[+] Updated lib/core/version/app_version.dart -> {version}")

    for site_file in (ROOT / "site" / "index.html", ROOT / "site" / "engineering.html"):
        if not site_file.exists():
            continue
        html = site_file.read_text(encoding="utf-8")
        html = re.sub(
            r'(<span class="brand-ver">)v\d+\.\d+\.\d+(</span>)',
            rf"\g<1>v{version}\g<2>",
            html,
        )
        html = re.sub(
            r'(<strong id="stat-version">)v\d+\.\d+\.\d+(</strong>)',
            rf"\g<1>v{version}\g<2>",
            html,
        )
        html = re.sub(
            r"(<title>KoeStream )v\d+\.\d+\.\d+",
            rf"\g<1>v{version}",
            html,
        )
        html = re.sub(
            r"(KoeStream )v\d+\.\d+\.\d+(?=\.)",
            rf"\g<1>v{version}",
            html,
        )
        html = re.sub(
            r'((?:styles\.css|app\.js)\?v=)[^"\']+',
            rf"\g<1>{version}",
            html,
        )
        site_file.write_text(html, encoding="utf-8")
        print(f"[+] Synced {site_file.relative_to(ROOT)} -> v{version}")


def parse_github_remote() -> tuple[str, str]:
    """Extracts (owner, repo) from git remote origin; defaults to flm33p/koestream."""
    res = run_cmd(["git", "remote", "get-url", "origin"], check=False)
    raw = (res.stdout or "").strip()
    m_ssh = re.match(r"^git@github\.com:([^/]+)/(.+?)(?:\.git)?$", raw)
    if m_ssh:
        return m_ssh.group(1), m_ssh.group(2)
    m_https = re.match(r"^https?://(?:www\.)?github\.com/([^/]+)/(.+?)(?:\.git)?/?$", raw)
    if m_https:
        return m_https.group(1), m_https.group(2)
    return "flm33p", "koestream"


def collect_commits_since_last_tag() -> list[str]:
    tag_res = run_cmd(["git", "describe", "--tags", "--abbrev=0"], check=False)
    last_tag = (tag_res.stdout or "").strip()
    rev_range = f"{last_tag}..HEAD" if (tag_res.returncode == 0 and last_tag) else "HEAD"
    log_res = run_cmd(["git", "log", rev_range, "--pretty=format:%s (%h)"], check=False)
    return [line.strip() for line in (log_res.stdout or "").splitlines() if line.strip()]


def build_bilingual_release_notes(version: str, commits: list[str]) -> str:
    today = dt.date.today().isoformat()
    feats, fixes, others = [], [], []
    for commit in commits:
        low = commit.lower()
        if low.startswith("feat"):
            feats.append(commit)
        elif low.startswith("fix"):
            fixes.append(commit)
        else:
            others.append(commit)

    lines = [
        f"## [v{version}] — {today}",
        "",
        "### 🇬🇧 English Release Notes / 🇪🇸 Notas de la Versión",
        "",
    ]
    if feats:
        lines.append("#### ✨ Features / Nuevas Funcionalidades")
        lines.extend(f"- {item}" for item in feats)
        lines.append("")
    if fixes:
        lines.append("#### 🐛 Bug Fixes / Correcciones")
        lines.extend(f"- {item}" for item in fixes)
        lines.append("")
    if others:
        lines.append("#### 🔧 Engineering & Maintenance / Ingeniería y Mantenimiento")
        lines.extend(f"- {item}" for item in others)
        lines.append("")
    if not (feats or fixes or others):
        lines.append("- Maintenance release / Versión de mantenimiento.")
        lines.append("")
    return "\n".join(lines)


def update_changelog(notes: str) -> None:
    if CHANGELOG_PATH.exists():
        current = CHANGELOG_PATH.read_text(encoding="utf-8")
        marker = "\n## ["
        idx = current.find(marker)
        if idx != -1:
            updated = current[: idx + 1] + notes.rstrip() + "\n\n" + current[idx + 1 :]
        else:
            updated = current.rstrip() + "\n\n" + notes.rstrip() + "\n"
    else:
        updated = "# Changelog — KoeStream\n\n" + notes.rstrip() + "\n"
    CHANGELOG_PATH.write_text(updated, encoding="utf-8")
    print("[+] Updated CHANGELOG.md")


def run_verification_suite(flutter_bin: str) -> None:
    print("\n" + "=" * 68)
    print(" Running KoeStream Verification Suite (Rust + Flutter)")
    print("=" * 68)
    if shutil.which("cargo"):
        run_streaming(
            [
                "cargo",
                "clippy",
                "--manifest-path",
                "rust/Cargo.toml",
                "--workspace",
                "--all-targets",
                "--",
                "-D",
                "warnings",
            ],
            "cargo clippy",
        )
        run_streaming(
            ["cargo", "test", "--manifest-path", "rust/Cargo.toml", "--workspace"],
            "cargo test",
        )
    else:
        print("[!] cargo not found in PATH; skipping Rust verification.")

    run_streaming([flutter_bin, "analyze"], "flutter analyze")
    run_streaming([flutter_bin, "test"], "flutter test")


def resolve_adb_bundle_files(platform: str) -> list[tuple[Path, str]]:
    """Returns (local_path, archive_rel_path) for Android Platform-Tools (`tools/adb/*`).

    Reuses a local Android SDK install when present, or downloads Google's official
    Apache-2.0 Platform-Tools ZIP into `dist_release/.cache/` (never committed to Git).
    """
    if platform == "windows":
        names = ["adb.exe", "AdbWinApi.dll", "AdbWinUsbApi.dll"]
        optional = ["NOTICE.txt"]
        sdk_candidates = [
            Path(os.environ.get("ANDROID_HOME", "")) / "platform-tools"
            if os.environ.get("ANDROID_HOME")
            else None,
            Path(os.environ.get("ANDROID_SDK_ROOT", "")) / "platform-tools"
            if os.environ.get("ANDROID_SDK_ROOT")
            else None,
            Path(os.environ.get("LOCALAPPDATA", "")) / "Android" / "Sdk" / "platform-tools"
            if os.environ.get("LOCALAPPDATA")
            else None,
            Path.home() / "AppData" / "Local" / "Android" / "Sdk" / "platform-tools",
            Path(r"C:\Android\Sdk\platform-tools"),
        ]
        url = "https://dl.google.com/android/repository/platform-tools-latest-windows.zip"
    elif platform == "linux":
        names = ["adb"]
        optional = ["NOTICE.txt"]
        sdk_candidates = [
            Path(os.environ.get("ANDROID_HOME", "")) / "platform-tools"
            if os.environ.get("ANDROID_HOME")
            else None,
            Path(os.environ.get("ANDROID_SDK_ROOT", "")) / "platform-tools"
            if os.environ.get("ANDROID_SDK_ROOT")
            else None,
            Path.home() / "Android" / "Sdk" / "platform-tools",
        ]
        url = "https://dl.google.com/android/repository/platform-tools-latest-linux.zip"
    else:
        return []

    def _collect_from_dir(base: Path) -> list[tuple[Path, str]] | None:
        if not all((base / n).is_file() for n in names):
            return None
        out = [(base / n, f"tools/adb/{n}") for n in names]
        for opt in optional:
            if (base / opt).is_file():
                out.append((base / opt, f"tools/adb/{opt}"))
        return out

    for cand in sdk_candidates:
        if cand is not None:
            found = _collect_from_dir(cand)
            if found:
                print(f"[+] Bundling ADB Platform-Tools from local SDK: {cand}")
                return found

    cache_dir = DIST_DIR / ".cache" / f"platform-tools-{platform}"
    cached_base = cache_dir / "platform-tools"
    found = _collect_from_dir(cached_base)
    if found:
        print(f"[+] Bundling cached ADB Platform-Tools from: {cached_base}")
        return found

    try:
        cache_dir.mkdir(parents=True, exist_ok=True)
        zip_path = cache_dir / f"platform-tools-{platform}.zip"
        print(f"[*] Downloading official Android Platform-Tools ({platform})...")
        urllib.request.urlretrieve(url, zip_path)
        with zipfile.ZipFile(zip_path, "r") as zf:
            for member in zf.namelist():
                base_name = Path(member).name
                if base_name in names or base_name in optional:
                    zf.extract(member, cache_dir)
        zip_path.unlink(missing_ok=True)
        found = _collect_from_dir(cached_base)
        if found:
            print(f"[+] Bundled official ADB Platform-Tools ({len(found)} files)")
            return found
    except Exception as exc:
        print(f"[!] Could not fetch ADB Platform-Tools ({exc}); continuing without bundled adb.")

    return []


def find_inno_setup() -> str | None:
    """Finds Inno Setup 6 compiler (`ISCC.exe`) for building the Windows `.exe` installer."""
    iscc = shutil.which("iscc") or shutil.which("ISCC.exe")
    if iscc:
        return iscc
    for candidate in (
        Path(r"C:\Program Files (x86)\Inno Setup 6\ISCC.exe"),
        Path(r"C:\Program Files\Inno Setup 6\ISCC.exe"),
    ):
        if candidate.is_file():
            return str(candidate)
    return None


def stage_windows_release(release_dir: Path) -> Path:
    """Populates a clean staging directory with release binaries, vcam DLL, and bundled ADB."""
    staging = DIST_DIR / ".staging" / "windows"
    if staging.exists():
        shutil.rmtree(staging)
    staging.mkdir(parents=True, exist_ok=True)

    for file in release_dir.rglob("*"):
        if file.is_file() and file.suffix.lower() not in {".pdb", ".lib", ".exp"}:
            rel_path = file.relative_to(release_dir)
            dest = staging / rel_path
            dest.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(file, dest)

    vcam_dll = ROOT / "native" / "virtual_cam" / "filter" / "build" / "Release" / "koestream_vcam_filter.dll"
    if vcam_dll.is_file() and not (staging / "koestream_vcam_filter.dll").is_file():
        shutil.copy2(vcam_dll, staging / "koestream_vcam_filter.dll")

    for local_path, rel_arc in resolve_adb_bundle_files("windows"):
        dest = staging / rel_arc
        dest.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(local_path, dest)

    return staging


def package_windows_release(release_dir: Path, output_zip: Path) -> Path:
    output_zip.parent.mkdir(parents=True, exist_ok=True)
    if output_zip.exists():
        output_zip.unlink()

    print(f"[*] Packaging Windows release into {output_zip.name}...")
    file_count = 0
    with zipfile.ZipFile(output_zip, "w", zipfile.ZIP_DEFLATED, compresslevel=6) as zf:
        for file in release_dir.rglob("*"):
            if file.is_file() and file.suffix.lower() != ".pdb":
                rel_path = file.relative_to(release_dir)
                zf.write(file, (Path("koestream") / rel_path).as_posix())
                file_count += 1

    size_mb = output_zip.stat().st_size / (1024 * 1024)
    print(f"[+] Portable ZIP ready: {output_zip} ({size_mb:.2f} MB, {file_count} files)")
    return output_zip


def build_windows_installer(staging_dir: Path, version: str, output_exe: Path) -> Path | None:
    iscc = find_inno_setup()
    iss_path = ROOT / "windows" / "installer" / "koestream.iss"
    if not iscc or not iss_path.is_file():
        print("[i] Inno Setup (ISCC.exe) not found; skipping Windows .exe installer build.")
        return None
    if output_exe.exists():
        output_exe.unlink()
    run_streaming(
        [
            iscc,
            f"/DMyAppVersion={version}",
            f"/DSourceDir={staging_dir}",
            f"/DOutputDir={DIST_DIR}",
            str(iss_path),
        ],
        "inno setup windows installer",
    )
    if not output_exe.is_file():
        raise RuntimeError(f"Expected Windows installer not found: {output_exe}")
    size_mb = output_exe.stat().st_size / (1024 * 1024)
    print(f"[+] Windows installer ready: {output_exe} ({size_mb:.2f} MB)")
    return output_exe


def build_rust_ffi(target: str) -> Path:
    """Compiles `koestream-ffi` in release mode for the requested platform."""
    cargo_bin = shutil.which("cargo")
    if not cargo_bin:
        raise RuntimeError("cargo was not found in PATH; install Rust toolchain to build koestream-ffi.")

    manifest = str(ROOT / "rust" / "Cargo.toml")
    if target == "windows":
        run_streaming(
            [cargo_bin, "build", "--release", "--manifest-path", manifest, "-p", "koestream-ffi"],
            "cargo build koestream-ffi (windows)",
        )
        out = ROOT / "rust" / "target" / "release" / "koestream_ffi.dll"
        if not out.is_file():
            raise RuntimeError(f"Expected Rust DLL not found: {out}")
        return out

    if target == "linux":
        run_streaming(
            [cargo_bin, "build", "--release", "--manifest-path", manifest, "-p", "koestream-ffi"],
            "cargo build koestream-ffi (linux)",
        )
        out = ROOT / "rust" / "target" / "release" / "libkoestream_ffi.so"
        if not out.is_file():
            raise RuntimeError(f"Expected Rust .so not found: {out}")
        return out

    if target == "android":
        ndk_check = run_cmd([cargo_bin, "ndk", "--version"], check=False)
        if ndk_check.returncode != 0:
            raise RuntimeError(
                "cargo-ndk is required to build Android arm64-v8a libkoestream_ffi.so. "
                "Install it with: cargo install cargo-ndk"
            )
        jni_out = ROOT / "android" / "app" / "src" / "main" / "jniLibs"
        run_streaming(
            [
                cargo_bin,
                "ndk",
                "-t",
                "arm64-v8a",
                "-o",
                str(jni_out),
                "build",
                "-p",
                "koestream-ffi",
                "--release",
            ],
            "cargo ndk koestream-ffi (android arm64-v8a)",
            cwd=ROOT / "rust",
        )
        out = jni_out / "arm64-v8a" / "libkoestream_ffi.so"
        if not out.is_file():
            raise RuntimeError(f"Expected Android Rust .so not found: {out}")
        return out

    raise ValueError(f"Unsupported Rust FFI target: {target}")


def verify_android_release_signing() -> None:
    key_props = ROOT / "android" / "key.properties"
    file_ready = False
    if key_props.is_file():
        parsed: dict[str, str] = {}
        for raw_line in key_props.read_text(encoding="utf-8", errors="replace").splitlines():
            line = raw_line.strip()
            if not line or line.startswith("#") or "=" not in line:
                continue
            k, v = line.split("=", 1)
            parsed[k.strip()] = v.strip()
        required = ("storeFile", "storePassword", "keyAlias", "keyPassword")
        file_ready = all(
            parsed.get(k, "") and parsed.get(k, "") != "CHANGE_ME" for k in required
        )
        if file_ready and not Path(parsed["storeFile"]).expanduser().is_file():
            raise RuntimeError(
                f"Android keystore file listed in android/key.properties does not exist: {parsed['storeFile']}"
            )
    env_ready = all(
        os.environ.get(name, "").strip()
        for name in (
            "KOESTREAM_KEYSTORE_PATH",
            "KOESTREAM_KEYSTORE_PASSWORD",
            "KOESTREAM_KEY_ALIAS",
            "KOESTREAM_KEY_PASSWORD",
        )
    )
    if not file_ready and not env_ready:
        raise RuntimeError(
            "Android release signing is not configured.\n"
            "Fill storeFile, storePassword, keyAlias, and keyPassword in android/key.properties "
            "(see android/key.properties.example),\n"
            "or set KOESTREAM_KEYSTORE_PATH, KOESTREAM_KEYSTORE_PASSWORD, KOESTREAM_KEY_ALIAS, "
            "and KOESTREAM_KEY_PASSWORD."
        )


def build_windows_release(flutter_bin: str, version: str) -> list[Path]:
    print("\n" + "=" * 68)
    print(f" Building KoeStream Windows Release (x64) [v{version}]")
    print("=" * 68)
    build_rust_ffi("windows")
    run_streaming(
        [flutter_bin, "build", "windows", "--release", "--split-debug-info=build/windows/symbols"],
        "flutter build windows",
    )

    candidates = [
        ROOT / "build" / "windows" / "x64" / "runner" / "Release",
        ROOT / "build" / "windows" / "runner" / "Release",
    ]
    release_dir = next((c for c in candidates if (c / "koestream.exe").exists()), None)
    if not release_dir:
        raise RuntimeError(f"'koestream.exe' not found in: {[str(c) for c in candidates]}")

    staging_dir = stage_windows_release(release_dir)
    built: list[Path] = []
    try:
        built.append(package_windows_release(staging_dir, DIST_DIR / "koestream-windows-x64.zip"))
        installer = build_windows_installer(
            staging_dir, version, DIST_DIR / "koestream-windows-x64-setup.exe"
        )
        if installer:
            built.append(installer)
    finally:
        shutil.rmtree(staging_dir, ignore_errors=True)
    return built


def build_android_release(flutter_bin: str, version: str) -> Path:
    print("\n" + "=" * 68)
    print(f" Building KoeStream Android APK Release [v{version}]")
    print("=" * 68)
    verify_android_release_signing()
    build_rust_ffi("android")
    run_streaming(
        [
            flutter_bin,
            "build",
            "apk",
            "--release",
            "--target-platform",
            "android-arm64",
            "--split-debug-info=build/app/outputs/symbols",
        ],
        "flutter build apk",
    )

    raw_apk = ROOT / "build" / "app" / "outputs" / "flutter-apk" / "app-release.apk"
    if not raw_apk.exists():
        raise RuntimeError(f"APK not found at: {raw_apk}")

    DIST_DIR.mkdir(parents=True, exist_ok=True)
    target_apk = DIST_DIR / "koestream-android.apk"
    shutil.copy2(raw_apk, target_apk)
    size_mb = target_apk.stat().st_size / (1024 * 1024)
    print(f"[+] Android APK ready: {target_apk} ({size_mb:.2f} MB)")
    return target_apk


def package_linux_release(bundle_dir: Path, output_tar: Path) -> Path:
    output_tar.parent.mkdir(parents=True, exist_ok=True)
    if output_tar.exists():
        output_tar.unlink()

    print(f"[*] Packaging Linux release into {output_tar.name}...")
    file_count = 0
    with tarfile.open(output_tar, "w:gz") as tf:
        for file in sorted(bundle_dir.rglob("*")):
            rel_path = file.relative_to(bundle_dir)
            arcname = (Path("koestream") / rel_path).as_posix()
            tarinfo = tf.gettarinfo(str(file), arcname=arcname)
            if file.is_dir():
                tarinfo.mode = 0o755
            elif file.name == "koestream" or ".so" in file.name:
                tarinfo.mode = 0o755
            else:
                tarinfo.mode = 0o644
            tarinfo.uname = ""
            tarinfo.gname = ""
            tarinfo.uid = 0
            tarinfo.gid = 0
            if file.is_file():
                with open(file, "rb") as f:
                    tf.addfile(tarinfo, f)
                file_count += 1
            elif file.is_dir():
                tf.addfile(tarinfo)

        # Bundle official Apache-2.0 Android Platform-Tools (`tools/adb/*`).
        for local_path, rel_arc in resolve_adb_bundle_files("linux"):
            arcname = (Path("koestream") / rel_arc).as_posix()
            tarinfo = tf.gettarinfo(str(local_path), arcname=arcname)
            tarinfo.mode = 0o755 if local_path.name == "adb" else 0o644
            tarinfo.uname = ""
            tarinfo.gname = ""
            tarinfo.uid = 0
            tarinfo.gid = 0
            with open(local_path, "rb") as f:
                tf.addfile(tarinfo, f)
            file_count += 1

    size_mb = output_tar.stat().st_size / (1024 * 1024)
    print(f"[+] Portable tar.gz ready: {output_tar} ({size_mb:.2f} MB, {file_count} files)")
    return output_tar


def try_build_linux_via_wsl(version: str) -> Path | None:
    if shutil.which("wsl") is None:
        return None
    try:
        check_res = subprocess.run(
            ["wsl", "-e", "bash", "-lc", "which flutter"],
            capture_output=True,
            text=True,
            timeout=8,
        )
        if check_res.returncode != 0 or not check_res.stdout.strip():
            return None

        wslpath_res = subprocess.run(
            ["wsl", "wslpath", "-a", str(ROOT).replace("\\", "/")],
            capture_output=True,
            text=True,
            check=True,
            timeout=8,
        )
        wsl_root = wslpath_res.stdout.strip()
        run_streaming(
            [
                "wsl",
                "-e",
                "bash",
                "-lc",
                f"cd '{wsl_root}' && cargo build --release --manifest-path rust/Cargo.toml -p koestream-ffi && flutter build linux --release --split-debug-info=build/linux/symbols",
            ],
            "WSL cargo + flutter build linux",
        )
        for candidate in (
            ROOT / "build" / "linux" / "x64" / "release" / "bundle",
            ROOT / "build" / "linux" / "arm64" / "release" / "bundle",
            ROOT / "build" / "linux" / "release" / "bundle",
        ):
            if (candidate / "koestream").exists():
                return package_linux_release(
                    candidate, DIST_DIR / "koestream-linux-x64.tar.gz"
                )
    except Exception as exc:
        print(f"[i] WSL Linux build skipped: {exc}")
    return None


def build_linux_release(flutter_bin: str, version: str, strict: bool = True) -> Path | None:
    print("\n" + "=" * 68)
    print(f" Building KoeStream Linux Release (x64) [v{version}]")
    print("=" * 68)
    if sys.platform == "win32":
        artifact = try_build_linux_via_wsl(version)
        if artifact:
            return artifact
        print(
            "[!] Native Linux build requires a Linux host or WSL2 with Flutter and "
            "GTK3/CMake/Clang installed."
        )
        if strict:
            raise SystemExit(1)
        return None

    build_rust_ffi("linux")
    run_streaming(
        [flutter_bin, "build", "linux", "--release", "--split-debug-info=build/linux/symbols"],
        "flutter build linux",
    )
    candidates = [
        ROOT / "build" / "linux" / "x64" / "release" / "bundle",
        ROOT / "build" / "linux" / "arm64" / "release" / "bundle",
        ROOT / "build" / "linux" / "release" / "bundle",
    ]
    bundle_dir = next((c for c in candidates if (c / "koestream").exists()), None)
    if not bundle_dir:
        raise RuntimeError(f"'koestream' binary not found in: {[str(c) for c in candidates]}")

    return package_linux_release(bundle_dir, DIST_DIR / "koestream-linux-x64.tar.gz")


def write_sha256sums(files: list[Path]) -> Path:
    DIST_DIR.mkdir(parents=True, exist_ok=True)
    sums_path = DIST_DIR / "SHA256SUMS.txt"
    entries = []
    for file in files:
        if file.exists():
            digest = hashlib.sha256(file.read_bytes()).hexdigest()
            entries.append(f"{digest}  {file.name}")
    sums_path.write_text("\n".join(entries) + "\n", encoding="utf-8")
    print(f"[+] Wrote {sums_path}")
    return sums_path


def content_type_for(filename: str) -> str:
    if filename.endswith(".zip"):
        return "application/zip"
    if filename.endswith(".apk"):
        return "application/vnd.android.package-archive"
    if filename.endswith(".tar.gz") or filename.endswith(".tgz"):
        return "application/gzip"
    return "text/plain; charset=utf-8"


def _github_headers(token: str, content_type: str | None = "application/json") -> dict[str, str]:
    headers = {
        "Accept": "application/vnd.github+json",
        "Authorization": f"Bearer {token}",
        "X-GitHub-Api-Version": GITHUB_API_VERSION,
        "User-Agent": "KoeStream-Release-Orchestrator/1.0",
    }
    if content_type:
        headers["Content-Type"] = content_type
    return headers


def upload_github_asset(
    owner: str,
    repo: str,
    release_id: int,
    file_path: Path,
    token: str,
) -> bool:
    filename = file_path.name
    data = file_path.read_bytes()
    assets_url = f"{GITHUB_API_BASE}/repos/{owner}/{repo}/releases/{release_id}/assets"

    # Remove existing asset with the same filename to allow idempotent re-uploads.
    try:
        req_list = urllib.request.Request(
            assets_url,
            headers=_github_headers(token, content_type=None),
            method="GET",
        )
        with urllib.request.urlopen(req_list, timeout=20) as resp:
            existing = json.loads(resp.read().decode("utf-8"))
            for asset in existing:
                if asset.get("name") == filename:
                    del_req = urllib.request.Request(
                        f"{GITHUB_API_BASE}/repos/{owner}/{repo}/releases/assets/{asset['id']}",
                        headers=_github_headers(token, content_type=None),
                        method="DELETE",
                    )
                    with urllib.request.urlopen(del_req, timeout=20):
                        print(f"  [-] Replaced existing asset '{filename}' (ID: {asset['id']})")
    except Exception as exc:
        print(f"  [i] Could not check existing assets ({exc}); continuing upload...")

    upload_url = (
        f"{GITHUB_UPLOADS_BASE}/repos/{owner}/{repo}/releases/{release_id}/assets"
        f"?name={urllib.parse.quote(filename)}"
    )
    headers = _github_headers(token, content_type=content_type_for(filename))
    headers["Content-Length"] = str(len(data))
    req = urllib.request.Request(upload_url, data=data, headers=headers, method="POST")
    try:
        with urllib.request.urlopen(req, timeout=180) as resp:
            payload = json.loads(resp.read().decode("utf-8"))
            size_mb = len(data) / (1024 * 1024)
            print(f"  [+] Uploaded '{filename}' ({size_mb:.2f} MB, ID: {payload.get('id')})")
            return True
    except urllib.error.HTTPError as exc:
        detail = exc.read().decode("utf-8", errors="replace")
        print(f"  [!] Failed to upload '{filename}': HTTP {exc.code} — {detail}")
        return False
    except Exception as exc:
        print(f"  [!] Failed to upload '{filename}': {exc}")
        return False


def publish_to_github_rest(
    owner: str,
    repo: str,
    version: str,
    notes: str,
    token: str,
    artifacts: list[Path],
) -> None:
    tag_name = f"v{version}"
    releases_url = f"{GITHUB_API_BASE}/repos/{owner}/{repo}/releases"
    release_id: int | None = None

    try:
        req_get = urllib.request.Request(
            f"{releases_url}/tags/{urllib.parse.quote(tag_name)}",
            headers=_github_headers(token, content_type=None),
            method="GET",
        )
        with urllib.request.urlopen(req_get, timeout=20) as resp:
            data = json.loads(resp.read().decode("utf-8"))
            release_id = data.get("id")
            print(f"[i] Reusing existing GitHub Release ID {release_id} for tag {tag_name}")
    except urllib.error.HTTPError as exc:
        if exc.code != 404:
            print(f"[!] Error checking tag {tag_name}: HTTP {exc.code}")
            return

    if release_id is None:
        body = json.dumps(
            {
                "tag_name": tag_name,
                "target_commitish": "main",
                "name": f"KoeStream {tag_name}",
                "body": notes,
                "draft": False,
                "prerelease": False,
            }
        ).encode("utf-8")
        req_create = urllib.request.Request(
            releases_url,
            data=body,
            headers=_github_headers(token),
            method="POST",
        )
        try:
            with urllib.request.urlopen(req_create, timeout=20) as resp:
                data = json.loads(resp.read().decode("utf-8"))
                release_id = data.get("id")
                print(
                    f"[+] Created GitHub Release ID {release_id}: "
                    f"https://github.com/{owner}/{repo}/releases/tag/{tag_name}"
                )
        except urllib.error.HTTPError as exc:
            detail = exc.read().decode("utf-8", errors="replace")
            print(f"[!] Failed to create GitHub Release: HTTP {exc.code} — {detail}")
            return

    if release_id and artifacts:
        print(f"\n[*] Uploading {len(artifacts)} asset(s) to GitHub Release #{release_id}...")
        for artifact in artifacts:
            if artifact.exists():
                upload_github_asset(owner, repo, release_id, artifact, token)


def publish_to_github_cli(
    owner: str,
    repo: str,
    version: str,
    notes: str,
    artifacts: list[Path],
) -> None:
    tag_name = f"v{version}"
    repo_slug = f"{owner}/{repo}"
    notes_file = DIST_DIR / f"RELEASE_NOTES_{tag_name}.md"
    DIST_DIR.mkdir(parents=True, exist_ok=True)
    notes_file.write_text(notes, encoding="utf-8")

    existing = run_cmd(["gh", "release", "view", tag_name, "--repo", repo_slug], check=False)
    asset_args = [str(p) for p in artifacts if p.exists()]
    if existing.returncode == 0:
        print(f"[i] Reusing existing GitHub Release {tag_name} via gh CLI")
        if asset_args:
            run_streaming(
                ["gh", "release", "upload", tag_name, "--repo", repo_slug, "--clobber", *asset_args],
                "gh release upload",
            )
    else:
        run_streaming(
            [
                "gh",
                "release",
                "create",
                tag_name,
                "--repo",
                repo_slug,
                "--title",
                f"KoeStream {tag_name}",
                "--notes-file",
                str(notes_file),
                *asset_args,
            ],
            "gh release create",
        )


def publish_release(
    owner: str,
    repo: str,
    version: str,
    notes: str,
    artifacts: list[Path],
) -> None:
    token = os.environ.get("GITHUB_TOKEN") or os.environ.get("GH_TOKEN")
    if token:
        publish_to_github_rest(owner, repo, version, notes, token, artifacts)
        return

    if shutil.which("gh"):
        publish_to_github_cli(owner, repo, version, notes, artifacts)
        return

    print(
        "[!] Neither GITHUB_TOKEN nor 'gh' CLI is available. "
        "Skipping upload. Artifacts remain in dist_release/."
    )


def commit_and_tag(version: str, no_push: bool) -> None:
    tag_name = f"v{version}"
    print("\n[*] Git: Staging pubspec.yaml, rust/Cargo.toml, rust/Cargo.lock, CHANGELOG.md...")
    files_to_add = ["pubspec.yaml", "rust/Cargo.toml", "CHANGELOG.md"]
    if (ROOT / "rust" / "Cargo.lock").exists():
        files_to_add.append("rust/Cargo.lock")
    if (ROOT / "lib" / "core" / "version" / "app_version.dart").exists():
        files_to_add.append("lib/core/version/app_version.dart")
    for rel_site in ("site/index.html", "site/engineering.html"):
        if (ROOT / rel_site).exists():
            files_to_add.append(rel_site)
    run_cmd(["git", "add", *files_to_add], check=True)

    commit_msg = f"chore(release): {tag_name}"
    run_cmd(["git", "commit", "-m", commit_msg], check=True)
    run_cmd(["git", "tag", "-d", tag_name], check=False)
    run_cmd(["git", "tag", "-a", tag_name, "-m", f"KoeStream {tag_name}"], check=True)

    if no_push:
        print(f"[i] --no-push specified: commit and tag {tag_name} created locally.")
        return

    run_cmd(["git", "push", "origin", "main"], check=True)
    run_cmd(["git", "push", "origin", tag_name], check=True)
    print(f"[+] Pushed main and tag {tag_name} to origin.")


def resolve_build_targets(args: argparse.Namespace) -> list[str]:
    if args.skip_build:
        return []

    explicit = {
        t
        for t, flag in (
            ("windows", args.windows),
            ("linux", args.linux),
            ("android", args.android),
        )
        if flag
    }

    if explicit:
        selected = explicit
    elif args.platform == "all":
        selected = {"windows", "linux", "android"}
    elif args.platform in ("windows", "linux", "android"):
        selected = {args.platform}
    elif args.platform == "host":
        if sys.platform == "win32":
            selected = {"windows"}
        elif sys.platform.startswith("linux"):
            selected = {"linux"}
        else:
            selected = {"android"}
    else:  # auto
        if sys.platform == "win32":
            selected = {"windows", "android"}
        elif sys.platform.startswith("linux"):
            selected = {"linux", "android"}
        else:
            selected = {"android"}

    if args.skip_windows:
        selected.discard("windows")
    if args.skip_linux:
        selected.discard("linux")
    if args.skip_android:
        selected.discard("android")

    return [t for t in ("windows", "linux", "android") if t in selected]


def execute_build_targets(targets: list[str], flutter_bin: str, version: str) -> list[Path]:
    artifacts: list[Path] = []
    strict_linux = targets == ["linux"]
    for target in targets:
        if target == "windows":
            artifacts.extend(build_windows_release(flutter_bin, version))
        elif target == "linux":
            result = build_linux_release(flutter_bin, version, strict=strict_linux)
            if result:
                artifacts.append(result)
        elif target == "android":
            artifacts.append(build_android_release(flutter_bin, version))
    return artifacts


def main() -> int:
    if hasattr(sys.stdout, "reconfigure"):
        sys.stdout.reconfigure(encoding="utf-8", errors="replace")

    parser = argparse.ArgumentParser(
        description="KoeStream Unified Cross-Platform Build & GitHub Release Orchestrator"
    )
    parser.add_argument("--bump", choices=["patch", "minor", "major"], default="patch")
    parser.add_argument("--version", help="Explicit SemVer version (e.g. 1.0.1)")
    parser.add_argument("--dry-run", action="store_true", help="Preview release without modifying git or publishing")
    parser.add_argument(
        "--platform",
        choices=["all", "windows", "android", "linux", "host", "auto"],
        default="auto",
        help="Target platform(s) to build (default: auto)",
    )
    parser.add_argument("--windows", action="store_true", help="Build Windows desktop target (x64 ZIP)")
    parser.add_argument("--android", action="store_true", help="Build Android target (APK)")
    parser.add_argument("--linux", action="store_true", help="Build Linux desktop target (x64 tar.gz)")
    parser.add_argument("--skip-build", action="store_true", help="Skip compiling binaries")
    parser.add_argument("--skip-windows", action="store_true", help="Skip Windows build")
    parser.add_argument("--skip-android", action="store_true", help="Skip Android build")
    parser.add_argument("--skip-linux", action="store_true", help="Skip Linux build")
    parser.add_argument("--skip-tests", action="store_true", help="Skip Rust & Flutter verification checks")
    parser.add_argument("--no-push", action="store_true", help="Do not push commit/tag to origin")
    parser.add_argument("--skip-upload", action="store_true", help="Skip publishing to GitHub Releases")
    parser.add_argument("--only-build", action="store_true", help="Build and package only (no version bump, git, or upload)")
    parser.add_argument("--flutter-bin", help="Explicit path to flutter executable")
    args = parser.parse_args()

    owner, repo = parse_github_remote()
    cur_major, cur_minor, cur_patch, cur_build = parse_pubspec_version()
    current_version = f"{cur_major}.{cur_minor}.{cur_patch}"
    targets = resolve_build_targets(args)

    if args.only_build:
        flutter_bin = ensure_flutter_env(args.flutter_bin)
        print(f"[*] KoeStream v{current_version} — Build-only mode | targets: {targets}")
        artifacts = execute_build_targets(targets, flutter_bin, current_version)
        if artifacts:
            write_sha256sums(artifacts)
        return 0

    next_version, next_build = compute_next_version(args.bump, args.version)
    commits = collect_commits_since_last_tag()
    notes = build_bilingual_release_notes(next_version, commits)

    print(f"[*] Repository: https://github.com/{owner}/{repo}")
    print(f"[*] Version:    {current_version}+{cur_build} -> {next_version}+{next_build}")
    print(f"[*] Targets:    {targets or ['none (--skip-build)']}")

    if args.dry_run:
        print("\n--- DRY RUN: Generated Release Notes ---")
        print(notes)
        print("--- END DRY RUN ---")
        return 0

    flutter_bin = ensure_flutter_env(args.flutter_bin)
    if not args.skip_tests:
        run_verification_suite(flutter_bin)

    write_version_files(next_version, next_build)
    update_changelog(notes)

    artifacts = execute_build_targets(targets, flutter_bin, next_version) if targets else []
    if artifacts:
        artifacts.append(write_sha256sums(artifacts))

    commit_and_tag(next_version, args.no_push)

    if not args.skip_upload:
        publish_release(owner, repo, next_version, notes, artifacts)
    else:
        print("[i] --skip-upload specified: skipping GitHub Release publication.")

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
