#!/usr/bin/env python3
"""Copy the pinned go-steam dependency, extend Guard polling, and use the copy in CI."""
from pathlib import Path
import shutil
import subprocess
import sys


def main() -> int:
    project_root = Path(__file__).resolve().parents[1]
    module_copy = project_root / ".go-steam"
    if not module_copy.exists():
        result = subprocess.run(
            ["go", "list", "-m", "-f", "{{.Dir}}", "github.com/paralin/go-steam"],
            check=True,
            capture_output=True,
            text=True,
        )
        module_source = Path(result.stdout.strip())
        if not (module_source / "go.mod").is_file():
            raise SystemExit(f"Unexpected go-steam module directory: {module_source}")
        shutil.copytree(
            module_source,
            module_copy,
            ignore=shutil.ignore_patterns(".git"),
        )

    source = module_copy / "auth_session.go"
    if not source.is_file():
        raise SystemExit(f"go-steam auth source was not found: {source}")

    # Go's module cache marks downloaded sources read-only; the copied source
    # may preserve those mode bits, so explicitly make this one file writable.
    source.chmod(source.stat().st_mode | 0o200)
    content = source.read_text(encoding="utf-8")
    old = "maxPollAttempts           = 10"
    new = "maxPollAttempts           = 480"
    if new not in content:
        if content.count(old) != 1:
            raise SystemExit(
                "Unexpected go-steam auth_session.go version; "
                "refusing to apply an unverified Steam Guard polling patch."
            )
        source.write_text(content.replace(old, new), encoding="utf-8")

    subprocess.run(
        [
            "go",
            "mod",
            "edit",
            "-replace=github.com/paralin/go-steam=./.go-steam",
        ],
        cwd=project_root,
        check=True,
    )
    print("Using a local go-steam copy with up to 480 Steam Guard polls (8-minute context bound).")
    return 0


if __name__ == "__main__":
    sys.exit(main())
