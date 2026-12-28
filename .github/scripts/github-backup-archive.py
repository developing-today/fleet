#!/usr/bin/env python3
"""Estate-wide GitHub backup archive worker (#34346).

Enumerates every repo of one owner via the GitHub API, applies the tier
rules from developing-today/code's infra/github-backup/config.json
(fetched live from the public repo; embedded defaults if the fetch
fails, recorded in the manifest), mirror-clones each included repo,
creates and verifies a git bundle, uploads it to the backup Drive, and
read-back-verifies the uploaded bytes (SHA-256), following the proven
2026-12-24 hosted publisher Drive leg (bundle_drive.py).

Drive layout (#34346 section 1):
  <drive_root>/<owner>/<repo>.bundle
  <drive_root>/<owner>/manifest.json

The rclone remote `backupdrive` must already be configured through its
RCLONE_CONFIG_BACKUPDRIVE_* environment variables; this script never
reads or prints credentials. GH_TOKEN carries the backup-App
installation token used for enumeration and clones.

One repo's failure does not stop the rest; the run exits non-zero if
any attempted repo failed. Skips (tier rules) never fail the run.

Environment:
  OWNER             (required) GitHub user or org to archive
  DRIVE_ROOT        default "github-backup"
  FORK_MAX_SIZE_MB  default 500 (fork inclusion cap; config value is
                    the fallback when this is unset)
  LIMIT             default 0 = all included repos (proof runs)
  SHARD             optional "k/n" 1-based slice of the included list
  RUN_ID            default "local"
  ARCHIVE_WORK_DIR  scratch dir (default: mkdtemp)
"""

import hashlib
import json
import os
import shutil
import subprocess
import sys
import tempfile
import urllib.request
from datetime import datetime, timezone

CONFIG_URL = (
    "https://raw.githubusercontent.com/developing-today/code/main/"
    "infra/github-backup/config.json"
)
API = "https://api.github.com"
RUN_TIMEOUT = 60 * 60  # per subprocess, seconds


def log(msg):
    print(f"github-backup-archive: {msg}", flush=True)


def run(argv, cwd=None, timeout=RUN_TIMEOUT):
    result = subprocess.run(
        argv, cwd=cwd, capture_output=True, text=True, timeout=timeout
    )
    if result.returncode != 0:
        detail = (result.stderr or result.stdout or "").strip()
        raise RuntimeError(
            f"{' '.join(argv[:4])} failed (rc={result.returncode}): "
            f"{detail[:400]}"
        )
    return result.stdout.strip()


def api_get(path, token):
    req = urllib.request.Request(
        API + path,
        headers={
            "Authorization": f"Bearer {token}",
            "Accept": "application/vnd.github+json",
            "X-GitHub-Api-Version": "2022-11-28",
            "User-Agent": "github-backup-archive",
        },
    )
    with urllib.request.urlopen(req, timeout=120) as resp:
        return json.loads(resp.read().decode("utf-8")), resp.headers


def api_paginate(path, token):
    items = []
    url_path = path
    while url_path:
        data, headers = api_get(url_path, token)
        if isinstance(data, list):
            items.extend(data)
        else:
            items.append(data)
        link = headers.get("Link") or ""
        url_path = None
        for part in link.split(","):
            if 'rel="next"' in part:
                url = part.split(";")[0].strip().strip("<>")
                if url.startswith(API):
                    url_path = url[len(API):]
        # safety: never follow a non-API next link
    return items


def load_config():
    try:
        req = urllib.request.Request(
            CONFIG_URL, headers={"User-Agent": "github-backup-archive"}
        )
        with urllib.request.urlopen(req, timeout=60) as resp:
            return json.loads(resp.read().decode("utf-8")), "live config.json"
    except Exception as exc:  # noqa: BLE001 - recorded, not hidden
        log(f"WARNING: config fetch failed ({exc}); using embedded defaults")
        return {}, "embedded defaults (config fetch failed)"


def sha256_file(path):
    digest = hashlib.sha256()
    with open(path, "rb") as fh:
        for chunk in iter(lambda: fh.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def rclone_copyto(src, dst):
    run(["rclone", "copyto", src, dst], timeout=RUN_TIMEOUT)


def archive_repo(repo, work_dir, drive_root, owner):
    full = repo["full_name"]
    name = repo["name"]
    mirror = os.path.join(work_dir, "mirror.git")
    bundle = os.path.join(work_dir, f"{name}.bundle")
    readback = os.path.join(work_dir, f"{name}.readback.bundle")
    try:
        run(["git", "clone", "--mirror", f"https://github.com/{full}.git", mirror])
        run(["git", "-C", mirror, "bundle", "create", bundle, "--all"])
        run(["git", "-C", mirror, "bundle", "verify", bundle])
        default_branch = repo.get("default_branch")
        head = None
        if default_branch:
            try:
                head = run(
                    ["git", "-C", mirror, "rev-parse", f"refs/heads/{default_branch}"]
                )
            except RuntimeError:
                head = None
        if not head:
            head = run(["git", "-C", mirror, "rev-parse", "HEAD"])
        bundle_sha = sha256_file(bundle)
        bundle_bytes = os.path.getsize(bundle)
        remote = f"backupdrive:{drive_root}/{owner}/{name}.bundle"
        rclone_copyto(bundle, remote)
        rclone_copyto(remote, readback)
        if sha256_file(readback) != bundle_sha:
            raise RuntimeError(f"Drive read-back SHA-256 mismatch for {remote}")
        return {
            "repo": full,
            "status": "ok",
            "head": head,
            "bundle_sha256": bundle_sha,
            "bytes": bundle_bytes,
            "remote": remote,
        }
    finally:
        shutil.rmtree(mirror, ignore_errors=True)
        for artifact in (bundle, readback):
            try:
                os.unlink(artifact)
            except FileNotFoundError:
                pass


def main():
    owner = os.environ.get("OWNER", "").strip()
    if not owner:
        print("github-backup-archive: OWNER is required", file=sys.stderr)
        return 2
    token = os.environ.get("GH_TOKEN", "")
    if not token:
        print("github-backup-archive: GH_TOKEN is required", file=sys.stderr)
        return 2
    drive_root = os.environ.get("DRIVE_ROOT", "github-backup").strip("/")
    run_id = os.environ.get("RUN_ID", "local")
    limit = int(os.environ.get("LIMIT", "0") or 0)
    shard = os.environ.get("SHARD", "").strip()

    config, config_source = load_config()
    tier = config.get("tier_rules", {}) if isinstance(config, dict) else {}
    fork_cap_mb = float(
        os.environ.get("FORK_MAX_SIZE_MB")
        or tier.get("fork_max_size_mb", 500)
    )
    include_nonforks = tier.get("include_nonforks", True)
    skip_zero = tier.get("skip_zero_commit_repos", True)
    force_include = set(tier.get("force_include", []))
    exclusions = {
        e.get("repo") for e in config.get("exclusions", []) if isinstance(e, dict)
    }

    owner_info, _ = api_get(f"/users/{owner}", token)
    if owner_info.get("type") == "Organization":
        repos = api_paginate(f"/orgs/{owner}/repos?type=all&per_page=100", token)
    else:
        repos = api_paginate(f"/users/{owner}/repos?type=owner&per_page=100", token)
    repos.sort(key=lambda r: r["full_name"].lower())

    entries = []
    included = []
    for repo in repos:
        full = repo["full_name"]
        size_mb = (repo.get("size") or 0) / 1024.0
        entry = {"repo": full, "status": "skipped", "reason": ""}
        if full in exclusions:
            entry["reason"] = "excluded in config.json"
        elif skip_zero and ((repo.get("size") or 0) == 0 or not repo.get("default_branch")):
            entry["reason"] = "zero-commit / empty repo"
        elif repo.get("fork") and full not in force_include and size_mb > fork_cap_mb:
            entry["reason"] = (
                f"pending-drew-review: fork {size_mb:.0f} MB over "
                f"{fork_cap_mb:.0f} MB cap, not force-included"
            )
        elif not repo.get("fork") and not include_nonforks and full not in force_include:
            entry["reason"] = "non-forks disabled by tier rules"
        else:
            entry = None
            included.append(repo)
        if entry is not None:
            entries.append(entry)

    if shard:
        try:
            k_str, n_str = shard.split("/", 1)
            k, n = int(k_str), int(n_str)
            if not (1 <= k <= n):
                raise ValueError
        except ValueError:
            print(
                f"github-backup-archive: malformed SHARD {shard!r} (want k/n)",
                file=sys.stderr,
            )
            return 2
        included = [r for i, r in enumerate(included) if i % n == k - 1]
    if limit > 0:
        included = included[:limit]

    log(
        f"owner={owner} enumerated={len(repos)} included={len(included)} "
        f"skipped={len(entries)} drive_root={drive_root} config={config_source}"
    )

    work_dir = os.environ.get("ARCHIVE_WORK_DIR") or tempfile.mkdtemp(
        prefix="github-backup-archive."
    )
    os.makedirs(work_dir, exist_ok=True)

    failed = 0
    for repo in included:
        try:
            result = archive_repo(repo, work_dir, drive_root, owner)
            log(f"{result['repo']}: verified Drive bundle ({result['head']})")
        except Exception as exc:  # noqa: BLE001 - per-repo isolation by design
            failed += 1
            result = {
                "repo": repo["full_name"],
                "status": "failed",
                "error": str(exc)[:500],
            }
            log(f"{repo['full_name']}: FAILED: {exc}")
        entries.append(result)

    entries.sort(key=lambda e: e["repo"].lower())
    manifest = {
        "owner": owner,
        "run_id": run_id,
        "timestamp": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "drive_root": drive_root,
        "config_source": config_source,
        "fork_max_size_mb": fork_cap_mb,
        "counts": {
            "enumerated": len(repos),
            "ok": sum(1 for e in entries if e["status"] == "ok"),
            "failed": sum(1 for e in entries if e["status"] == "failed"),
            "skipped": sum(1 for e in entries if e["status"] == "skipped"),
        },
        "repos": entries,
    }
    manifest_path = os.path.join(work_dir, "manifest.json")
    with open(manifest_path, "w", encoding="utf-8") as fh:
        json.dump(manifest, fh, indent=2)
        fh.write("\n")
    print(f"MANIFEST_PATH={manifest_path}")
    try:
        rclone_copyto(
            manifest_path, f"backupdrive:{drive_root}/{owner}/manifest.json"
        )
        log(f"manifest uploaded: {drive_root}/{owner}/manifest.json")
    except Exception as exc:  # noqa: BLE001
        log(f"FAILED to upload manifest: {exc}")
        failed += 1
    log(f"done: {manifest['counts']}")
    return 1 if failed else 0


if __name__ == "__main__":
    raise SystemExit(main())
