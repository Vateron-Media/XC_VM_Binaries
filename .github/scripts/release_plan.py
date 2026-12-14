import json
import re
import subprocess
import sys
from pathlib import Path


TARGETS = ("debian_12", "debian_13", "ubuntu_20", "ubuntu_22", "ubuntu_24", "rocky_9")
COMPONENTS = ("nginx", "nginx_rtmp", "php", "network")
PHP_DEPS = {"php", "libssh2", "ioncube", "pecl_maxminddb", "pecl_ssh2", "pecl_igbinary", "pecl_redis"}
NGINX_DEPS = {"nginx", "openssl", "zlib"}
VERSIONED = NGINX_DEPS | (PHP_DEPS - {"ioncube"}) | {"pcre", "pcre2", "nginx_http_flv_module"}
TRACKED = VERSIONED | {"ioncube", "network_py"}
SHARED_RECIPES = {"build_all.sh", "build/components.sh", "docker/entrypoint.sh"}
DEBIAN_RECIPES = {"build/all.sh", "build/deps_debian.sh", "docker/debian/Dockerfile"}
ROCKY_RECIPES = {"build/rocky9.sh", "build/deps_rocky9.sh", "docker/rocky/Dockerfile"}


def plan(previous, old_versions, new_versions, paths):
    tag = previous["tag_name"]
    assets = {asset["name"] for asset in previous["assets"] if asset["state"] == "uploaded"}
    # Legacy tags can point to versions.json that differs from the uploaded binaries.
    managed = bool(re.fullmatch(r"[0-9]{8}-[0-9a-f]{12}", tag))
    reusable = managed and "hashes.md5" in assets
    changed = {
        key for key in TRACKED
        if any(old_versions.get(key, {}).get(field) != new_versions.get(key, {}).get(field)
               for field in ("version", "url"))
    }
    recipes = paths & (SHARED_RECIPES | DEBIAN_RECIPES | ROCKY_RECIPES)
    notes = [f"Previous release: `{tag}`.", ""]
    if managed:
        notes.append("### Dependency configuration changes")
        for key in sorted(changed):
            old = old_versions.get(key, {})
            new = new_versions.get(key, {})
            details = []
            if old.get("version") != new.get("version"):
                details.append(f"`{old.get('version') or 'unset'}` → `{new.get('version') or 'unset'}`")
            if old.get("url") != new.get("url"):
                details.append("source URLs updated")
            notes.append(f"- `{key}` — {', '.join(details)}")
        if not changed:
            notes.append("- No dependency configuration changes.")
    else:
        notes.append("### Build dependency versions")
        for key, version in published_versions(new_versions).items():
            notes.append(f"- `{key}` — `{version}`")
    if recipes:
        notes.extend(["", "### Build recipes changed", *(f"- `{path}`" for path in sorted(recipes))])
    if not reusable:
        notes.extend(["", "A full build establishes the baseline for selective rebuilds."])

    notes.extend(["", "### Rebuilt components by distribution"])
    matrix = []
    for target in TARGETS:
        rocky = target == "rocky_9"
        pcre = "pcre" if rocky or target == "ubuntu_20" else "pcre2"
        nginx_deps = NGINX_DEPS | {pcre}
        rtmp_deps = nginx_deps | {"nginx_http_flv_module"}
        if rocky:
            rtmp_deps.remove("zlib")  # The Rocky RTMP recipe links the distribution's zlib.
        dependencies = {
            "nginx": nginx_deps,
            "nginx_rtmp": rtmp_deps,
            "php": PHP_DEPS,
            "network": {"network_py"},
        }
        target_recipes = SHARED_RECIPES | (ROCKY_RECIPES if rocky else DEBIAN_RECIPES)
        archive = f"{target}.tar.gz"
        if not reusable or archive not in assets or paths & target_recipes:
            selected = COMPONENTS
        else:
            selected = tuple(component for component in COMPONENTS if dependencies[component] & changed)

        notes.append(f"- `{target}` — {', '.join(selected) or 'archive reused'}")
        matrix.append({
            "target": target,
            "components": " ".join(selected),
            "reuse": selected != COMPONENTS,
        })

    return {
        "previous": tag,
        "changed": any(row["components"] for row in matrix),
        "matrix": {"include": matrix},
        "notes": "\n".join(notes) + "\n",
    }


def git(*args):
    return subprocess.check_output(["git", *args], text=True)


def published_versions(versions):
    return {key: version for key in sorted(VERSIONED) if (version := versions.get(key, {}).get("version"))}


def main(source):
    if source == "--published-versions":
        print(json.dumps(published_versions(json.load(sys.stdin))))
        return

    previous = json.loads(Path(source).read_text())
    ref = f"refs/tags/{previous['tag_name']}"
    old_versions = json.loads(git("show", f"{ref}:versions.json"))
    new_versions = json.loads(Path("versions.json").read_text())
    paths = set(git("diff", "--name-only", "--no-renames", "-z", ref, "HEAD", "--").split("\0"))
    print(json.dumps(plan(previous, old_versions, new_versions, paths)))


if __name__ == "__main__":
    main(sys.argv[1])
