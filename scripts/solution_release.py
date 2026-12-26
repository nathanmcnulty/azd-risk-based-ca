"""Generate the GUI release asset from reviewed changes and local stable tags."""
import json
import os
import re
import subprocess
import sys


def git(*args):
    return subprocess.check_output(["git", *args], text=True).strip()


def semver(value):
    if not re.fullmatch(r"(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)", value):
        raise ValueError("Expected a stable version")
    return tuple(map(int, value.split(".")))


def release(version, impact, notes):
    target = semver(version)
    if not notes.strip() or impact not in {"routine", "configuration", "permissions", "both", "review"}:
        raise ValueError("Describe the changes and select their impact")
    tags = [t for t in git("tag", "--list", "v*").splitlines()
            if re.fullmatch(r"v\d+\.\d+\.\d+", t)]
    transitions = []
    if tags:
        previous = max(tags, key=lambda tag: semver(tag[1:]))
        base = semver(previous[1:])
        if base >= target:
            raise ValueError("Bump metadata.template beyond the latest stable tag")
        git("merge-base", "--is-ancestor", previous, "HEAD")
        changed = set(git("diff", "--name-only", previous, "HEAD").splitlines())
        transitions.append({
            "from": previous[1:],
            "breaking": impact == "review" or target[0] != base[0],
            "permissionsChanged": impact in {"permissions", "both"} or "azd-permissions.json" in changed,
            "configurationChanged": impact in {"configuration", "both"} or bool(
                {"infra/main.parameters.json", "infra/main.bicep", "azd-gui.json"} & changed),
            "notes": notes,
        })
    # Earlier versions have no declared direct transition and require manual review.
    return {"schemaVersion": 1, "version": version, "transitions": transitions}


if __name__ == "__main__":
    print(json.dumps(release(*sys.argv[1:], os.environ["NOTES"])))
