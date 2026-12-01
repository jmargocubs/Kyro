#!/usr/bin/env python3
"""Reject private endpoints in the Northside client or host test's tracked history."""
from __future__ import annotations

import re
import subprocess
import sys
import argparse
from pathlib import Path

PATTERN = re.compile(rb"[A-Za-z0-9-]+\.tail[a-f0-9]+\.ts\.net", re.IGNORECASE)
SENSITIVE_PATHS = (
    "iosApp/iosApp/LiveTV/LiveTVTelemetry.swift",
    "scripts/northside/HostChecks.swift",
)


def run(root: Path, *args: str) -> bytes:
    return subprocess.run(args, cwd=root, check=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE).stdout


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--root", type=Path, default=Path.cwd())
    root = parser.parse_args().root.resolve()
    current_hits: list[str] = []
    for path in SENSITIVE_PATHS:
        try:
            content = (root / path).read_bytes()
        except OSError:
            continue
        if PATTERN.search(content):
            current_hits.append(path)

    history = run(root, "git", "log", "HEAD", "--format=%H", "-G", PATTERN.pattern.decode(), "--", *SENSITIVE_PATHS)
    history_hits = [line.decode() for line in history.splitlines()]
    if current_hits or history_hits:
        print("FAIL: personal endpoint pattern found in public source inputs/history", file=sys.stderr)
        for path in current_hits:
            print(f"  tracked file: {path}", file=sys.stderr)
        for commit in history_hits:
            print(f"  reachable commit: {commit}", file=sys.stderr)
        return 1
    print("PASS: no personal endpoint pattern in tracked source or reachable Git history")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
