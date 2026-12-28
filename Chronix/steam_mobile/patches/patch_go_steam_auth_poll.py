#!/usr/bin/env python3
"""Patch the pinned go-steam auth-session polling limit for Android CI.

The upstream helper polls only ten times by default. Steam Mobile push
confirmation can take longer, so let the existing eight-minute context be the
actual upper bound instead of failing after ten server polling intervals.
"""
from pathlib import Path
import subprocess
import sys


def main() -> int:
    result = subprocess.run(
        ["go", "list", "-m", "-f", "{{.Dir}}", "github.com/paralin/go-steam"],
        check=True,
        capture_output=True,
        text=True,
    )
    module_dir = Path(result.stdout.strip())
    source = module_dir / "auth_session.go"
    if not source.is_file():
        raise SystemExit(f"go-steam auth source was not found: {source}")

    content = source.read_text(encoding="utf-8")
    old = "maxPollAttempts           = 10"
    new = "maxPollAttempts           = 480"
    if new in content:
        print("go-steam Steam Guard polling is already patched to 480 attempts.")
        return 0
    if content.count(old) != 1:
        raise SystemExit(
            "Unexpected go-steam auth_session.go version; "
            "refusing to apply an unverified Steam Guard polling patch."
        )

    source.write_text(content.replace(old, new), encoding="utf-8")
    print("Patched go-steam Steam Guard polling limit to 480 attempts (8-minute context bound).")
    return 0


if __name__ == "__main__":
    sys.exit(main())
