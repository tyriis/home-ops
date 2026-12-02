#!/usr/bin/env python3
"""Validate docker/.doco-cd.*.yaml stack manifests.

doco-cd deploys each document of these multi-document files as its own stack,
so a stale working_dir or env_files entry only surfaces in one host's deploy
log. Resolve them all here instead. Run from the repository root.
"""

from __future__ import annotations

import glob
import json
import os
import subprocess
import sys


def parse_documents(path: str) -> list:
    """Return the YAML documents of path, one entry per document.

    yq ea -o=json '[.]' folds the multi-doc stream into one JSON array.
    """
    result = subprocess.run(
        ["yq", "ea", "-o=json", "[.]", path], capture_output=True, text=True, timeout=60
    )
    if result.returncode != 0:
        raise ValueError(f"yq failed: {(result.stderr or result.stdout).strip()}")
    return json.loads(result.stdout or "[]")


def check_document(doc: object) -> list[str]:
    """Return the errors for one stack document."""
    if doc is None:
        return []
    if not isinstance(doc, dict):
        return [f"document is not a mapping: {doc!r}"]
    name = doc.get("name", "<unnamed>")
    working_dir = doc.get("working_dir")
    if not isinstance(working_dir, str) or not working_dir:
        return [f"{name}: working_dir missing or not a string: {working_dir!r}"]
    if not os.path.isdir(working_dir):
        return [f"{name}: working_dir not found: {working_dir}"]
    errors = []
    if not os.path.isfile(os.path.join(working_dir, "compose.yaml")):
        errors.append(f"{name}: no compose.yaml in {working_dir}")
    for env_file in doc.get("env_files") or []:
        if not isinstance(env_file, str):
            errors.append(f"{name}: env_files entry not a string: {env_file!r}")
            continue
        target = os.path.join(working_dir, env_file)
        if not os.path.isfile(target):
            errors.append(f"{name}: env_files entry not found: {target}")
    return errors


def main() -> int:
    checked = 0
    failed = 0
    for path in sorted(glob.glob("docker/.doco-cd.*.yaml")):
        checked += 1
        try:
            documents = parse_documents(path)
        except (ValueError, OSError, subprocess.TimeoutExpired) as exc:
            print(f"fail {path} (doco-cd): {exc}")
            failed += 1
            continue
        errors = [error for doc in documents for error in check_document(doc)]
        if errors:
            failed += 1
            for error in errors:
                print(f"fail {path} (doco-cd): {error}")
        else:
            print(f"ok {path} (doco-cd)")
    if checked == 0:
        print(
            "doco-cd: no docker/.doco-cd.*.yaml found; run from the repository root",
            file=sys.stderr,
        )
        return 1
    print(f"doco-cd: {checked} checked, {failed} failed")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
