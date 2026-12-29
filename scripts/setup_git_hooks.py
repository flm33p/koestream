#!/usr/bin/env python3
"""
Configures local Git hooks (`.githooks/`) for KoeStream so Conventional Commits
and pre-push sanity checks run automatically.
"""

import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


def main() -> int:
    if hasattr(sys.stdout, "reconfigure"):
        sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    res = subprocess.run(
        ["git", "config", "core.hooksPath", ".githooks"],
        cwd=str(ROOT),
        capture_output=True,
        text=True,
    )
    if res.returncode == 0:
        print("[OK] Git hooks path configured to '.githooks/'")
    else:
        print("[i] Hook files ready in '.githooks/'. Run 'git config core.hooksPath .githooks' in your terminal.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
