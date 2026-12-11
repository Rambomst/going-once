"""Accept only completed preparation runs from this repository's main branch."""

import json
import re
import sys


def validate(run, repository):
    checks = [run.get("repository", {}).get("full_name") == repository,
              run.get("head_repository", {}).get("full_name") == repository,
              run.get("path") == ".github/workflows/prepare-release.yml",
              run.get("head_branch") == "main", run.get("event") in {"push", "workflow_dispatch"},
              run.get("status") == "completed", run.get("conclusion") == "success",
              not run.get("pull_requests"), bool(re.fullmatch(r"[0-9a-f]{40}", run.get("head_sha", "")))]
    if not all(checks):
        raise ValueError("Expected a successful Prepare release run on this repository's main branch")
    return run["head_sha"]


if __name__ == "__main__":
    try:
        with open(sys.argv[1]) as source:
            print(validate(json.load(source), sys.argv[2]))
    except ValueError as exc:
        sys.exit(str(exc))
