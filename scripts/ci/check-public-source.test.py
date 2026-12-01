#!/usr/bin/env python3
"""Exercise the public source/history endpoint gate without exposing test data."""
import os
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[2]
checker = ROOT / "scripts/ci/check-public-source.py"
with tempfile.TemporaryDirectory() as directory:
    repo = Path(directory)
    env = {**os.environ, "GIT_AUTHOR_NAME": "Test", "GIT_AUTHOR_EMAIL": "test@example.invalid",
           "GIT_COMMITTER_NAME": "Test", "GIT_COMMITTER_EMAIL": "test@example.invalid"}
    def git(*args: str) -> None:
        subprocess.run(["git", *args], cwd=repo, env=env, check=True,
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    git("init", "-q")
    source = repo / "iosApp/iosApp/LiveTV/LiveTVTelemetry.swift"
    source.parent.mkdir(parents=True)
    source.write_text("clean public source\n")
    git("add", str(source.relative_to(repo)))
    git("commit", "-qm", "clean baseline")
    pass_result = subprocess.run(["python3", str(checker)], cwd=repo, capture_output=True, text=True)
    assert pass_result.returncode == 0, pass_result.stderr
    source.write_text("private.test.tail1234abcd.ts.net\n")
    git("commit", "-qam", "personal endpoint")
    source.write_text("cleaned current source\n")
    git("commit", "-qam", "remove endpoint")
    fail_result = subprocess.run(["python3", str(checker)], cwd=repo, capture_output=True, text=True)
    assert fail_result.returncode != 0, "history containing a private endpoint must fail"
    assert "private.test" not in fail_result.stdout + fail_result.stderr
print("PASS: public source gate accepts clean history and rejects prior endpoint exposure")
