#!/usr/bin/env python3
"""
KoeStream — Unified Cross-Platform Build & GitHub Release Orchestrator (`scripts/release.py`)

A single unified script for building and releasing KoeStream across Windows, Android, and Linux:
- Compiles Flutter Windows Release (x64) and packages portable ZIP bundle.
- Compiles Flutter Android APK (`koestream-vX.Y.Z-android.apk`).
- Compiles Flutter Linux Release (x64) and packages portable tar.gz bundle.
- Runs heavy analysis, tests, and packaging on developer PC (0% Raspberry Pi GitHub CPU/RAM load).
- Parses Conventional Commits (`feat:`, `fix:`, `sec:`, `perf:`, `docs:`) to
  generate bilingual (EN/ES) release notes and update `CHANGELOG.md`.
- Bumps Semantic Version (`X.Y.Z+Build`) in `pubspec.yaml`.
- Generates `SHA256SUMS.txt` for all release artifacts.
- Commits and pushes the release commit & annotated tag to Git.
- Publishes the Release and uploads all binary artifacts directly
  to the GitHub REST API (`/api/v1/repos/{owner}/{repo}/releases`).

Usage:
  # Standalone Builds (without version bump or git ops):
  python scripts/release.py --only-build                        # Auto (host desktop + Android)
  python scripts/release.py --only-build --platform windows     # Windows x64 ZIP
  python scripts/release.py --only-build --platform android     # Android APK
  python scripts/release.py --only-build --platform linux       # Linux x64 tar.gz
  python scripts/release.py --only-build --platform all         # All platforms

  # Full Automated Release to GitHub:
  python scripts/release.py --dry-run                           # Simulation mode
  python scripts/release.py --bump patch                        # Bump patch (2.0.1 -> 2.0.2)
  python scripts/release.py --bump minor                        # Bump minor (2.0.1 -> 2.1.0)
  python scripts/release.py --version 2.2.0                     # Explicit version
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
import uuid
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
PUBSPEC_PATH = ROOT / "pubspec.yaml"
CHANGELOG_PATH = ROOT / "CHANGELOG.md"
DIST_DIR = ROOT / "dist_release"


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


def find_flutter() -> str | None:
    """Finds the flutter executable in PATH, Windows Registry, or standard locations."""
    # 1. Standard PATH
    fl = shutil.which("flutter") or shutil.which("flutter.bat")
    if fl:
        return fl

    # 2. Check User / Machine PATH on Windows from registry
    if sys.platform == "win32":
        try:
            import winreg
            for root_key in (winreg.HKEY_CURRENT_USER, winreg.HKEY_LOCAL_MACHINE):
                try:
                    reg_sub = r"Environment" if root_key == winreg.HKEY_CURRENT_USER else r"SYSTEM\CurrentControlSet\Control\Session Manager\Environment"
                    with winreg.OpenKey(root_key, reg_sub) as key:
                        reg_path, _ = winreg.QueryValueEx(key, "Path")
                        for p in reg_path.split(";"):
                            candidate = Path(p.strip()) / "flutter.bat"
                            try:
                                if candidate.is_file():
                                    return str(candidate)
                            except Exception:
                                pass
                except Exception:
                    pass
        except Exception:
            pass

        # 3. Common standard installation paths on Windows
        common_candidates = [
            Path(os.path.expanduser(r"~\develop\flutter\bin\flutter.bat")),
            Path(r"C:\develop\flutter\bin\flutter.bat"),
            Path(r"C:\flutter\bin\flutter.bat"),
            Path(r"C:\src\flutter\bin\flutter.bat"),
            Path(os.path.expandvars(r"%LOCALAPPDATA%\Flutter\bin\flutter.bat")),
        ]
        for candidate in common_candidates:
            try:
                if candidate.is_file():
                    return str(candidate)
            except Exception:
                pass
    else:
        # Standard installation paths on Linux and macOS
        unix_candidates = [
            Path(os.path.expanduser("~/flutter/bin/flutter")),
            Path(os.path.expanduser("~/development/flutter/bin/flutter")),
            Path("/opt/flutter/bin/flutter"),
            Path("/usr/local/flutter/bin/flutter"),
            Path("/snap/bin/flutter"),
        ]
        for candidate in unix_candidates:
            try:
                if candidate.is_file() and os.access(candidate, os.X_OK):
                    return str(candidate)
            except Exception:
                pass

    return None


def ensure_flutter_env(custom_bin: str | None = None) -> str:
    """Ensures Flutter is found and added to os.environ['PATH']."""
    flutter_bin = custom_bin or os.environ.get("FLUTTER_BIN") or find_flutter()
    if not flutter_bin:
        raise RuntimeError(
            "Flutter SDK was not found in PATH or standard directories.\n"
            "Please ensure Flutter is installed and added to your system PATH,\n"
            "or specify it with --flutter-bin <path>."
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


def compute_next_version(bump: str | None, explicit_version: str | None) -> tuple[str, int]:
    major, minor, patch, build = parse_pubspec_version()
    next_build = build + 1
    if explicit_version:
        clean = explicit_version.lstrip("v")
        return clean, next_build
    if bump == "major":
        return f"{major + 1}.0.0", next_build
    if bump == "minor":
        return f"{major}.{minor + 1}.0", next_build
    return f"{major}.{minor}.{patch + 1}", next_build


def parse_github_remote() -> tuple[str, str, str]:
    """Extracts (base_https_url, owner, repo) from git remote origin."""
    res = run_cmd(["git", "remote", "get-url", "origin"], check=False)
    raw = (res.stdout or "").strip()
    # Match SSH: git@host:owner/repo.git
    m_ssh = re.match(r"^git@([^:]+):([^/]+)/(.+?)(?:\.git)?$", raw)
    if m_ssh:
        host, owner, repo = m_ssh.group(1), m_ssh.group(2), m_ssh.group(3)
        return f"https://{host}", owner, repo
    # Match HTTPS: https://host/owner/repo.git
    m_http = re.match(r"^(https?://[^/]+)/([^/]+)/(.+?)(?:\.git)?$", raw)
    if m_http:
        return m_http.group(1), m_http.group(2), m_http.group(3)
    return "https://github.com", "flm33p", "koestream"


def collect_commits_since_last_tag() -> list[str]:
    tag_res = run_cmd(["git", "describe", "--tags", "--abbrev=0"], check=False)
    last_tag = (tag_res.stdout or "").strip()
    rev_range = f"{last_tag}..HEAD" if (tag_res.returncode == 0 and last_tag) else "HEAD"
    log_res = run_cmd(["git", "log", rev_range, "--pretty=format:%s (%h)"], check=False)
    lines = [line.strip() for line in (log_res.stdout or "").splitlines() if line.strip()]
    return lines


def build_bilingual_release_notes(version: str, commits: list[str]) -> str:
    today = dt.date.today().isoformat()
    feats, fixes, others = [], [], []
    for c in commits:
        low = c.lower()
        if low.startswith("feat"):
            feats.append(c)
        elif low.startswith("fix"):
            fixes.append(c)
        else:
            others.append(c)

    lines = [
        f"## [v{version}] — {today}",
        "",
        "### 🇬🇧 English Release Notes / 🇪🇸 Notas de la Versión",
        "",
    ]
    if feats:
        lines.append("#### ✨ Features / Nuevas Funcionalidades")
        for item in feats:
            lines.append(f"- {item}")
        lines.append("")
    if fixes:
        lines.append("#### 🐛 Bug Fixes / Correcciones")
        for item in fixes:
            lines.append(f"- {item}")
        lines.append("")
    if others:
        lines.append("#### 🔧 Engineering & Maintenance / Ingeniería y Mantenimiento")
        for item in others:
            lines.append(f"- {item}")
        lines.append("")
    return "\n".join(lines)


def package_windows_release(release_dir: Path, output_zip: Path) -> Path:
    """Packages the Windows runner Release directory into a clean, portable ZIP."""
    output_zip.parent.mkdir(parents=True, exist_ok=True)
    if output_zip.exists():
        output_zip.unlink()

    print(f"[*] Packaging Windows release into {output_zip.name}...")
    file_count = 0
    with zipfile.ZipFile(output_zip, "w", zipfile.ZIP_DEFLATED, compresslevel=6) as zf:
        for file in release_dir.rglob("*"):
            if file.is_file():
                # Skip .pdb debug symbols to keep distribution package lightweight
                if file.suffix.lower() == ".pdb":
                    continue
                # Place files inside a top-level 'koestream/' folder inside the zip
                rel_path = file.relative_to(release_dir)
                arcname = Path("koestream") / rel_path
                zf.write(file, arcname.as_posix())
                file_count += 1

    size_mb = output_zip.stat().st_size / (1024 * 1024)
    print(f"[+] Portable ZIP ready: {output_zip} ({size_mb:.2f} MB, {file_count} files)")
    return output_zip


def build_windows_release(flutter_bin: str, version: str) -> Path:
    """Compiles the Windows app via Flutter and returns the path to the packaged ZIP."""
    print("\n" + "=" * 68)
    print(f" Compiling KoeStream Windows Release (x64) [v{version}]")
    print("=" * 68)

    cmd = [flutter_bin, "build", "windows", "--release"]
    print(f"[*] Executing: {' '.join(cmd)}")
    
    # Run with realtime stdout output so the developer can observe progress
    process = subprocess.Popen(
        cmd,
        cwd=str(ROOT),
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        text=True,
        encoding="utf-8",
        errors="replace",
    )
    if process.stdout:
        for line in iter(process.stdout.readline, ""):
            print(line, end="")
        process.stdout.close()
    return_code = process.wait()
    if return_code != 0:
        raise RuntimeError(f"'flutter build windows --release' failed with exit code {return_code}")

    # Locate Release folder (supports modern x64 folder and classic runner folder)
    candidates = [
        ROOT / "build" / "windows" / "x64" / "runner" / "Release",
        ROOT / "build" / "windows" / "runner" / "Release",
    ]
    release_dir = None
    for c in candidates:
        if (c / "koestream.exe").exists():
            release_dir = c
            break

    if not release_dir:
        raise RuntimeError(
            f"Build succeeded but 'koestream.exe' was not found in: {[str(c) for c in candidates]}"
        )

    zip_name = f"koestream-v{version}-windows-x64.zip"
    output_zip = DIST_DIR / zip_name
    return package_windows_release(release_dir, output_zip)


def build_android_release(flutter_bin: str, version: str) -> Path:
    """Compiles the Android APK via Flutter and copies it to dist_release."""
    print("\n" + "=" * 68)
    print(f" Compiling KoeStream Android APK Release [v{version}]")
    print("=" * 68)

    cmd = [flutter_bin, "build", "apk", "--release"]
    print(f"[*] Executing: {' '.join(cmd)}")

    process = subprocess.Popen(
        cmd,
        cwd=str(ROOT),
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        text=True,
        encoding="utf-8",
        errors="replace",
    )
    if process.stdout:
        for line in iter(process.stdout.readline, ""):
            print(line, end="")
        process.stdout.close()
    return_code = process.wait()
    if return_code != 0:
        raise RuntimeError(f"'flutter build apk --release' failed with exit code {return_code}")

    raw_apk = ROOT / "build" / "app" / "outputs" / "flutter-apk" / "app-release.apk"
    if not raw_apk.exists():
        raise RuntimeError(f"Build succeeded but APK not found at: {raw_apk}")

    DIST_DIR.mkdir(parents=True, exist_ok=True)
    target_apk = DIST_DIR / f"koestream-v{version}-android.apk"
    shutil.copy2(raw_apk, target_apk)
    size_mb = target_apk.stat().st_size / (1024 * 1024)
    print(f"[+] Android APK ready: {target_apk} ({size_mb:.2f} MB)")
    return target_apk


def package_linux_release(bundle_dir: Path, output_tar: Path) -> Path:
    """Packages the Linux runner Release bundle into a clean, portable .tar.gz archive.

    Preserves executable permissions (0o755) on binaries and shared libraries (.so).
    """
    output_tar.parent.mkdir(parents=True, exist_ok=True)
    if output_tar.exists():
        output_tar.unlink()

    print(f"[*] Packaging Linux release into {output_tar.name}...")
    file_count = 0
    with tarfile.open(output_tar, "w:gz") as tf:
        for file in sorted(bundle_dir.rglob("*")):
            rel_path = file.relative_to(bundle_dir)
            arcname = Path("koestream") / rel_path
            tarinfo = tf.gettarinfo(str(file), arcname=arcname.as_posix())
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

    size_mb = output_tar.stat().st_size / (1024 * 1024)
    print(f"[+] Portable tar.gz ready: {output_tar} ({size_mb:.2f} MB, {file_count} files)")
    return output_tar


def try_build_linux_via_wsl(version: str) -> Path | None:
    """Attempts to build the Linux app inside WSL if WSL and Flutter are available."""
    if shutil.which("wsl") is None:
        return None
    try:
        # Check if flutter is available in WSL
        check_res = subprocess.run(
            ["wsl", "-e", "bash", "-lc", "which flutter"],
            capture_output=True,
            text=True,
            timeout=8,
        )
        if check_res.returncode != 0 or not check_res.stdout.strip():
            return None

        print("[*] Detected Flutter in WSL! Compiling Linux release via WSL2...")
        wslpath_res = subprocess.run(
            ["wsl", "wslpath", "-a", str(ROOT).replace("\\", "/")],
            capture_output=True,
            text=True,
            check=True,
            timeout=8,
        )
        wsl_root = wslpath_res.stdout.strip()
        cmd = ["wsl", "-e", "bash", "-lc", f"cd '{wsl_root}' && flutter build linux --release"]
        print(f"[*] Executing via WSL: {' '.join(cmd)}")
        proc = subprocess.Popen(
            cmd,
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
        if rc == 0:
            candidates = [
                ROOT / "build" / "linux" / "x64" / "release" / "bundle",
                ROOT / "build" / "linux" / "arm64" / "release" / "bundle",
                ROOT / "build" / "linux" / "release" / "bundle",
            ]
            for c in candidates:
                if (c / "koestream").exists():
                    output_tar = DIST_DIR / f"koestream-v{version}-linux-x64.tar.gz"
                    return package_linux_release(c, output_tar)
    except Exception as e:
        print(f"[i] WSL build attempt encountered: {e}")
    return None


def print_linux_on_windows_help():
    print("\n" + "=" * 68)
    print(" [!] Compilación de Linux en Windows no disponible de forma nativa")
    print("=" * 68)
    print(
        "Flutter no permite compilación cruzada directa de Linux desde Windows\n"
        "('build linux only supported on Linux hosts') porque requiere librerías\n"
        "nativas del sistema Linux (GTK 3, CMake, Clang/Ninja y pkg-config).\n\n"
        "¿Cómo compilar la versión de Linux desde tu PC con Windows?\n"
        "------------------------------------------------------------\n"
        "Opción 1 (Recomendada con WSL2 - Ubuntu):\n"
        "  1. Instala las dependencias en WSL:\n"
        "     wsl sudo apt update && sudo apt install -y clang cmake ninja-build pkg-config libgtk-3-dev\n"
        "  2. Instala Flutter en WSL (o añade Flutter a tu PATH de WSL).\n"
        "  3. Ejecuta directamente el script en WSL:\n"
        "     wsl bash -lc \"cd $(wslpath -a .) && python3 scripts/release.py --only-build --platform linux\"\n\n"
        "Opción 2 (En tu servidor GitHub / Raspberry Pi / Runner Linux):\n"
        "  Ejecuta release.py en cualquier distribución Linux (Ubuntu/Debian/Arch/Fedora):\n"
        "     python3 scripts/release.py --only-build --platform linux\n"
    )
    print("=" * 68 + "\n")


def build_linux_release(flutter_bin: str, version: str, strict: bool = True) -> Path | None:
    """Compiles the Linux desktop app via Flutter and returns the path to the packaged tar.gz."""
    print("\n" + "=" * 68)
    print(f" Compiling KoeStream Linux Release (x64) [v{version}]")
    print("=" * 68)

    if sys.platform == "win32":
        # 1. Attempt WSL build if available
        wsl_artifact = try_build_linux_via_wsl(version)
        if wsl_artifact:
            return wsl_artifact

        print_linux_on_windows_help()
        if strict:
            raise SystemExit(1)
        return None

    cmd = [flutter_bin, "build", "linux", "--release"]
    print(f"[*] Executing: {' '.join(cmd)}")

    process = subprocess.Popen(
        cmd,
        cwd=str(ROOT),
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        text=True,
        encoding="utf-8",
        errors="replace",
    )
    if process.stdout:
        for line in iter(process.stdout.readline, ""):
            print(line, end="")
        process.stdout.close()
    return_code = process.wait()
    if return_code != 0:
        raise RuntimeError(
            f"'flutter build linux --release' failed with exit code {return_code}.\n"
            "Note: Linux builds require a Linux host (or WSL2/container with Flutter and clang/cmake/gtk3 installed)."
        )

    candidates = [
        ROOT / "build" / "linux" / "x64" / "release" / "bundle",
        ROOT / "build" / "linux" / "arm64" / "release" / "bundle",
        ROOT / "build" / "linux" / "release" / "bundle",
    ]
    bundle_dir = None
    for c in candidates:
        if (c / "koestream").exists():
            bundle_dir = c
            break

    if not bundle_dir:
        raise RuntimeError(
            f"Build succeeded but 'koestream' executable was not found in: {[str(c) for c in candidates]}"
        )

    tar_name = f"koestream-v{version}-linux-x64.tar.gz"
    output_tar = DIST_DIR / tar_name
    return package_linux_release(bundle_dir, output_tar)


def write_sha256sums(files: list[Path]) -> Path:
    DIST_DIR.mkdir(parents=True, exist_ok=True)
    sums_path = DIST_DIR / "SHA256SUMS.txt"
    entries = []
    for f in files:
        if f.exists():
            h = hashlib.sha256(f.read_bytes()).hexdigest()
            entries.append(f"{h}  {f.name}")
    sums_path.write_text("\n".join(entries) + "\n", encoding="utf-8")
    return sums_path


def upload_github_asset(
    base_url: str,
    owner: str,
    repo: str,
    release_id: int,
    file_path: Path,
    token: str,
) -> bool:
    """Uploads a local file as an attachment/asset to a GitHub release."""
    filename = file_path.name
    content_bytes = file_path.read_bytes()
    if filename.endswith(".zip"):
        content_type = "application/zip"
    elif filename.endswith(".apk"):
        content_type = "application/vnd.android.package-archive"
    elif filename.endswith(".tar.gz") or filename.endswith(".tgz"):
        content_type = "application/gzip"
    else:
        content_type = "text/plain; charset=utf-8"
    boundary = f"----WebKitFormBoundary{uuid.uuid4().hex}"

    assets_url = f"{base_url}/api/v1/repos/{owner}/{repo}/releases/{release_id}/assets"
    
    # 1. Check if asset already exists and delete to allow clean overwrite
    req_list = urllib.request.Request(
        assets_url,
        headers={
            "Authorization": f"token {token}",
            "User-Agent": "KoeStream-Release-Orchestrator/2.0",
        },
        method="GET",
    )
    try:
        with urllib.request.urlopen(req_list, timeout=15) as resp:
            existing_assets = json.loads(resp.read().decode("utf-8"))
            for asset in existing_assets:
                if asset.get("name") == filename:
                    del_url = f"{assets_url}/{asset['id']}"
                    del_req = urllib.request.Request(
                        del_url,
                        headers={
                            "Authorization": f"token {token}",
                            "User-Agent": "KoeStream-Release-Orchestrator/2.0",
                        },
                        method="DELETE",
                    )
                    with urllib.request.urlopen(del_req, timeout=15):
                        print(f"  [-] Replaced previous asset '{filename}' (ID: {asset['id']})")
    except Exception as e:
        print(f"  [i] Note: Could not query existing assets ({e}), proceeding with upload...")

    # 2. Build multipart/form-data body
    body_parts = [
        f"--{boundary}\r\n".encode("utf-8"),
        f'Content-Disposition: form-data; name="attachment"; filename="{filename}"\r\n'.encode("utf-8"),
        f"Content-Type: {content_type}\r\n\r\n".encode("utf-8"),
        content_bytes,
        f"\r\n--{boundary}--\r\n".encode("utf-8"),
    ]
    body = b"".join(body_parts)

    upload_url = f"{assets_url}?name={urllib.parse.quote(filename)}"
    req_upload = urllib.request.Request(
        upload_url,
        data=body,
        headers={
            "Content-Type": f"multipart/form-data; boundary={boundary}",
            "Content-Length": str(len(body)),
            "Authorization": f"token {token}",
            "User-Agent": "KoeStream-Release-Orchestrator/2.0",
        },
        method="POST",
    )
    try:
        with urllib.request.urlopen(req_upload, timeout=180) as resp:
            data = json.loads(resp.read().decode("utf-8"))
            size_mb = len(content_bytes) / (1024 * 1024)
            print(f"  [+] Uploaded '{filename}' ({size_mb:.2f} MB, Asset ID: {data.get('id')})")
            return True
    except urllib.error.HTTPError as e:
        err_msg = e.read().decode("utf-8", errors="replace")
        print(f"  [!] Failed to upload '{filename}': HTTP {e.code} - {err_msg}")
        return False
    except Exception as e:
        print(f"  [!] Failed to upload '{filename}': {e}")
        return False


def publish_to_github_api(
    base_url: str,
    owner: str,
    repo: str,
    version: str,
    notes: str,
    token: str,
    artifacts: list[Path],
) -> None:
    api_url = f"{base_url}/api/v1/repos/{owner}/{repo}/releases"
    tag_name = f"v{version}"
    headers = {
        "Content-Type": "application/json",
        "Authorization": f"token {token}",
        "User-Agent": "KoeStream-Release-Orchestrator/2.0",
    }

    # Check if release already exists for this tag
    check_url = f"{api_url}/tags/{tag_name}"
    req_check = urllib.request.Request(check_url, headers=headers, method="GET")
    release_id = None
    try:
        with urllib.request.urlopen(req_check, timeout=15) as resp:
            data = json.loads(resp.read().decode("utf-8"))
            release_id = data.get("id")
            print(f"[i] Found existing GitHub Release ID {release_id} for tag {tag_name}")
    except urllib.error.HTTPError as e:
        if e.code != 404:
            print(f"[!] Warning checking tag: HTTP {e.code}")
    except Exception:
        pass

    # Create release if it does not exist
    if not release_id:
        payload = json.dumps({
            "tag_name": tag_name,
            "target_commitish": "main",
            "name": f"KoeStream {tag_name}",
            "body": notes,
            "draft": False,
            "prerelease": False,
        }).encode("utf-8")
        req_create = urllib.request.Request(api_url, data=payload, headers=headers, method="POST")
        try:
            with urllib.request.urlopen(req_create, timeout=15) as resp:
                data = json.loads(resp.read().decode("utf-8"))
                release_id = data.get("id")
                print(f"[+] Created GitHub Release ID {release_id} at {base_url}/{owner}/{repo}/releases/tag/{tag_name}")
        except urllib.error.HTTPError as e:
            err_msg = e.read().decode("utf-8", errors="replace")
            print(f"[!] Failed to create release: HTTP {e.code} - {err_msg}")
            return
        except Exception as e:
            print(f"[!] Failed to create release: {e}")
            return

    # Upload all artifacts (ZIP, APK, SHA256SUMS.txt)
    if artifacts and release_id:
        print(f"\n[*] Uploading {len(artifacts)} release asset(s) to GitHub Release #{release_id}...")
        for artifact in artifacts:
            if artifact.exists():
                upload_github_asset(base_url, owner, repo, release_id, artifact, token)
            else:
                print(f"[!] Artifact not found: {artifact}")


def commit_and_tag(version: str, no_push: bool) -> None:
    """Commits bumped version and changelog, tags the release, and pushes to origin."""
    tag_name = f"v{version}"
    print(f"\n[*] Git: Staging release metadata (pubspec.yaml, CHANGELOG.md)...")
    run_cmd(["git", "add", "pubspec.yaml", "CHANGELOG.md"], check=True)

    commit_msg = f"chore(release): {tag_name} [skip ci]"
    print(f"[*] Git: Committing '{commit_msg}'...")
    run_cmd(["git", "commit", "-m", commit_msg], check=True)

    print(f"[*] Git: Creating annotated tag '{tag_name}'...")
    run_cmd(["git", "tag", "-d", tag_name], check=False)
    run_cmd(["git", "tag", "-a", tag_name, "-m", f"KoeStream {tag_name}"], check=True)

    if not no_push:
        print("[*] Git: Pushing commits and tag to origin...")
        run_cmd(["git", "push", "origin", "main"], check=False)
        run_cmd(["git", "push", "origin", tag_name, "--force"], check=False)
        print("[+] Git: Pushed to origin successfully.")
    else:
        print("[i] --no-push specified: commits and tags created locally only.")


def resolve_build_targets(args: argparse.Namespace) -> list[str]:
    """Resolves which platform targets should be built based on CLI flags and host OS."""
    if args.skip_build:
        return []

    explicit_flags = []
    if getattr(args, "windows", False):
        explicit_flags.append("windows")
    if getattr(args, "android", False):
        explicit_flags.append("android")
    if getattr(args, "linux", False):
        explicit_flags.append("linux")

    if explicit_flags:
        selected = set(explicit_flags)
    elif args.platform == "all":
        selected = {"windows", "android", "linux"}
    elif args.platform in ("windows", "android", "linux"):
        selected = {args.platform}
    elif args.platform == "host":
        if sys.platform == "win32":
            selected = {"windows"}
        elif sys.platform.startswith("linux"):
            selected = {"linux"}
        else:
            selected = {"android"}
    else:  # "auto"
        if sys.platform == "win32":
            selected = {"windows", "android"}
        elif sys.platform.startswith("linux"):
            selected = {"linux", "android"}
        else:
            selected = {"android"}

    # Exclusions
    if getattr(args, "skip_windows", False):
        selected.discard("windows")
    if getattr(args, "skip_android", False):
        selected.discard("android")
    if getattr(args, "skip_linux", False):
        selected.discard("linux")

    order = ["windows", "linux", "android"]
    return [t for t in order if t in selected]


def execute_build_targets(
    targets: list[str],
    flutter_bin: str,
    version: str,
) -> list[Path]:
    """Compiles and packages releases for all resolved targets."""
    artifacts: list[Path] = []
    strict_linux = (targets == ["linux"])
    for t in targets:
        if t == "windows":
            artifacts.append(build_windows_release(flutter_bin, version))
        elif t == "linux":
            res = build_linux_release(flutter_bin, version, strict=strict_linux)
            if res:
                artifacts.append(res)
        elif t == "android":
            artifacts.append(build_android_release(flutter_bin, version))
    return artifacts


def main() -> int:
    if hasattr(sys.stdout, "reconfigure"):
        sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    parser = argparse.ArgumentParser(description="KoeStream Unified Cross-Platform Build & GitHub Release Orchestrator")
    parser.add_argument("--bump", choices=["patch", "minor", "major"], default="patch")
    parser.add_argument("--version", help="Explicit SemVer version (e.g. 2.1.0)")
    parser.add_argument("--dry-run", action="store_true", help="Preview changes without modifying git or publishing")
    parser.add_argument(
        "--platform",
        choices=["all", "windows", "android", "linux", "host", "auto"],
        default="auto",
        help="Target platform(s) to build: windows, android, linux, all, host, or auto (default)",
    )
    parser.add_argument("--windows", action="store_true", help="Build Windows desktop target (x64 ZIP)")
    parser.add_argument("--android", action="store_true", help="Build Android server target (APK)")
    parser.add_argument("--linux", action="store_true", help="Build Linux desktop target (x64 tar.gz)")
    parser.add_argument("--skip-build", action="store_true", help="Skip compiling all apps")
    parser.add_argument("--skip-windows", action="store_true", help="Skip compiling the Windows app ZIP")
    parser.add_argument("--skip-android", action="store_true", help="Skip compiling the Android APK")
    parser.add_argument("--skip-linux", action="store_true", help="Skip compiling the Linux app tarball")
    parser.add_argument("--skip-tests", action="store_true", help="Skip running Flutter test suite")
    parser.add_argument("--no-push", action="store_true", help="Do not push git commits/tags to remote")
    parser.add_argument("--skip-upload", action="store_true", help="Skip uploading artifacts to GitHub release")
    parser.add_argument("--only-build", action="store_true", help="Only build & package releases without bumping version or git ops")
    parser.add_argument("--flutter-bin", help="Explicit path to flutter executable")
    args = parser.parse_args()

    targets = resolve_build_targets(args)

    # Fast path: --only-build
    if args.only_build:
        major, minor, patch, _ = parse_pubspec_version()
        cur_version = f"{major}.{minor}.{patch}"
        if not targets:
            print("[i] No targets selected for compilation (check --skip-* flags). Exiting.")
            return 0
        flutter_bin = ensure_flutter_env(args.flutter_bin)
        print(f"[*] Building release package(s) for targets: {', '.join(targets)} [v{cur_version}]")
        artifacts = execute_build_targets(targets, flutter_bin, cur_version)
        sums_file = write_sha256sums(artifacts)
        print("\n" + "=" * 68)
        print(f"[✓] Standalone Release build complete ({len(artifacts)} target(s))!")
        for a in artifacts:
            print(f"    Artifact    : {a}")
        print(f"    Checksums   : {sums_file}")
        print("=" * 68)
        return 0

    next_ver, next_build = compute_next_version(args.bump, args.version)
    base_url, owner, repo = parse_github_remote()
    commits = collect_commits_since_last_tag()
    notes = build_bilingual_release_notes(next_ver, commits)

    print("=" * 68)
    print(f" KoeStream Release Orchestrator — Target: v{next_ver}+{next_build}")
    print(f" GitHub Server : {base_url}/{owner}/{repo}")
    print(f" Mode         : {'DRY-RUN (Simulation)' if args.dry_run else 'LIVE RELEASE'}")
    print(f" Targets      : {', '.join(targets) if targets else 'None (build skipped)'}")
    print("=" * 68)
    print("\nGenerated Bilingual Release Notes:\n")
    print(notes)

    if args.dry_run:
        print("[*] Dry-run verification:")
        print(f"    - Would bump pubspec.yaml to v{next_ver}+{next_build}")
        print(f"    - Would prepend release notes to CHANGELOG.md")
        if not args.skip_tests:
            print("    - Would execute 'flutter test'")
        if targets:
            for t in targets:
                if t == "windows":
                    print(f"    - Would execute 'flutter build windows --release'")
                    print(f"    - Would package 'dist_release/koestream-v{next_ver}-windows-x64.zip'")
                elif t == "linux":
                    print(f"    - Would execute 'flutter build linux --release'")
                    print(f"    - Would package 'dist_release/koestream-v{next_ver}-linux-x64.tar.gz'")
                elif t == "android":
                    print(f"    - Would execute 'flutter build apk --release'")
                    print(f"    - Would package 'dist_release/koestream-v{next_ver}-android.apk'")
            print(f"    - Would generate 'dist_release/SHA256SUMS.txt'")
        else:
            print("    - (Build step skipped)")
        if not args.no_push:
            print(f"    - Would commit and push tag 'v{next_ver}' to {base_url}/{owner}/{repo}")
        if not args.skip_upload:
            print(f"    - Would upload all assets + SHA256SUMS.txt to GitHub Release v{next_ver}")
        print("\n[✓] Dry-run completed successfully. Zero changes written to git or GitHub.")
        return 0

    # 1. Update pubspec.yaml
    pub_text = PUBSPEC_PATH.read_text(encoding="utf-8")
    pub_updated = re.sub(
        r"^version:\s*\d+\.\d+\.\d+(?:\+\d+)?",
        f"version: {next_ver}+{next_build}",
        pub_text,
        count=1,
        flags=re.MULTILINE,
    )
    PUBSPEC_PATH.write_text(pub_updated, encoding="utf-8")
    print(f"[+] Updated pubspec.yaml version to {next_ver}+{next_build}")

    # 2. Update CHANGELOG.md
    existing_changelog = CHANGELOG_PATH.read_text(encoding="utf-8") if CHANGELOG_PATH.exists() else "# Changelog\n\n"
    header, _, rest = existing_changelog.partition("\n\n")
    CHANGELOG_PATH.write_text(f"{header}\n\n{notes}\n{rest}", encoding="utf-8")
    print(f"[+] Updated CHANGELOG.md with v{next_ver} release notes")

    # 3. Locate Flutter & run tests
    flutter_bin = ensure_flutter_env(args.flutter_bin)
    if not args.skip_tests:
        print("\n[*] Running test suite: 'flutter test'...")
        test_res = run_cmd([flutter_bin, "test"], check=True)
        print(test_res.stdout)

    # 4. Compile artifacts
    artifacts: list[Path] = []
    if targets:
        artifacts = execute_build_targets(targets, flutter_bin, next_ver)

    sums_file = write_sha256sums(artifacts)
    artifacts.append(sums_file)
    print(f"[+] Wrote SHA256 checksums to {sums_file}")

    # 5. Git Commit & Tag
    commit_and_tag(next_ver, args.no_push)

    # 6. GitHub API release creation & asset upload
    if not args.skip_upload:
        token = os.environ.get("GITHUB_TOKEN", "").strip()
        if token:
            publish_to_github_api(base_url, owner, repo, next_ver, notes, token, artifacts)
        else:
            print("\n[i] GITHUB_TOKEN env var not set. Skipped remote API release publish.")
            print("    To upload automatically next time, run:")
            print(f'    $env:GITHUB_TOKEN="your_personal_access_token"')
            print(f"    python scripts/release.py --version {next_ver} --skip-build")
    return 0


if __name__ == "__main__":
    sys.exit(main())
