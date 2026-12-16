#!/usr/bin/env python3
"""Check ARTEX images on ghcr.io against packer/artex-<version>.digests.

For each pinned image: the tag still serves the pinned index digest, and the
image's BuildKit SLSA provenance says it was built by BaaRai/ARTEX's
release.yml on a GitHub-hosted runner from the protected tag at the pinned
commit. Then the GitHub API confirms the run, repo and owner IDs.

  python3 scripts/verify-artex-images.py 0.7.2     (or: make verify-artex-images)

Exit 0 only if every check passes. Standard library only.
"""
import json
import sys
import urllib.request
from pathlib import Path

REPO = "BaaRai/ARTEX"
ACCEPT = ",".join([
    "application/vnd.oci.image.index.v1+json",
    "application/vnd.docker.distribution.manifest.list.v2+json",
    "application/vnd.oci.image.manifest.v1+json",
])


def fetch(url, headers=None):
    req = urllib.request.Request(url, headers=headers or {})
    with urllib.request.urlopen(req, timeout=30) as r:
        return r.read(), r.headers


def ghcr(path, token, accept=ACCEPT):
    body, headers = fetch(f"https://ghcr.io/v2/{path}", {"Authorization": f"Bearer {token}", "Accept": accept})
    return body, headers.get("Docker-Content-Digest")


def github(path):
    body, _ = fetch(f"https://api.github.com/{path}", {"Accept": "application/vnd.github+json"})
    return json.loads(body)


def provenance(name, tag, token):
    """Return (index digest, amd64 manifest digest, provenance predicate)."""
    body, index_digest = ghcr(f"baarai/{name}/manifests/{tag}", token)
    index = json.loads(body)
    amd64 = next(m["digest"] for m in index["manifests"]
                 if m.get("platform", {}).get("os") == "linux" and m.get("platform", {}).get("architecture") == "amd64")
    att = next(m["digest"] for m in index["manifests"]
               if m.get("annotations", {}).get("vnd.docker.reference.type") == "attestation-manifest"
               and m["annotations"].get("vnd.docker.reference.digest") == amd64)
    att_manifest = json.loads(ghcr(f"baarai/{name}/manifests/{att}", token)[0])
    layer = next(l for l in att_manifest["layers"]
                 if "slsa.dev/provenance" in l.get("annotations", {}).get("in-toto.io/predicate-type", ""))
    statement = json.loads(ghcr(f"baarai/{name}/blobs/{layer['digest']}", token, accept="*/*")[0])
    return index_digest, amd64, statement


def main(version):
    pins = {}
    path = Path(__file__).resolve().parents[1] / "packer" / f"artex-{version}.digests"
    for line in path.read_text().splitlines():
        if line.strip() and not line.startswith("#"):
            key, ref = line.split()
            pins[key] = ref
    commit, tag = pins.pop("git-commit"), f"v{version}"
    failed = False

    def check(ok, msg):
        nonlocal failed
        print(("PASS  " if ok else "FAIL  ") + msg)
        failed |= not ok

    owner_id = github(f"users/{REPO.split('/')[0]}")["id"]
    repo_id = github(f"repos/{REPO}")["id"]
    runs = set()
    for name, ref in pins.items():
        if not ref.startswith("ghcr.io/baarai/"):
            continue  # postgres: pinned by ARTEX's own compose file
        token = json.loads(fetch(f"https://ghcr.io/token?scope=repository:baarai/{name}:pull")[0])["token"]
        index_digest, amd64, st = provenance(name, version, token)
        ip = st["predicate"]["buildDefinition"]["internalParameters"]
        check(index_digest == ref.split("@")[1], f"{name}: tag {version} still serves the pinned digest")
        check(any(s["digest"]["sha256"] == amd64.split(":")[1] for s in st["subject"]), f"{name}: provenance covers the amd64 image")
        # Provenance stores the IDs as strings, the API as numbers.
        check(ip["github_repository"] == REPO and str(ip["github_repository_id"]) == str(repo_id)
              and str(ip["github_repository_owner_id"]) == str(owner_id),
              f"{name}: built in {REPO} (repo and owner IDs match GitHub)")
        check(ip["github_workflow_ref"] == f"{REPO}/.github/workflows/release.yml@refs/tags/{tag}"
              and ip["github_ref"] == f"refs/tags/{tag}" and ip["github_ref_protected"] in (True, "true"),
              f"{name}: by release.yml from protected tag {tag}")
        check(ip["github_workflow_sha"] == commit, f"{name}: from commit {commit[:12]}")
        check(ip["github_runner_environment"] == "github-hosted", f"{name}: on a GitHub-hosted runner")
        runs.add(ip["github_run_id"])

    for run_id in runs:
        run = github(f"repos/{REPO}/actions/runs/{run_id}")
        check(run["path"] == ".github/workflows/release.yml" and run["head_branch"] == tag
              and run["head_sha"] == commit and run["conclusion"] == "success",
              f"GitHub confirms run {run_id}: release.yml on {tag} at {commit[:12]}, success")
    tag_commit = github(f"repos/{REPO}/commits/{tag}")["sha"]
    check(tag_commit == commit, f"tag {tag} points at {commit[:12]}")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1] if len(sys.argv) > 1 else "0.7.2"))
