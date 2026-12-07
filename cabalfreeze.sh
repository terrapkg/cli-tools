#!/usr/bin/env bash

# Attribution:
# cypress@fyralabs.com

set -euo pipefail

usage="Usage:    cabalfreeze [--help | -h] [--index-state <timestamp | HEAD>] [path/to/package.spec]"

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
    echo "Generates the cabal.project.freeze for a Haskell spec that uses Terra's cabal macros and saves it next to the spec. It runs the spec's %prep with rpmbuild, so the freeze is the same one a build would make."
    echo "$usage"
    echo "    --index-state <ts>    Hackage index-state to resolve against, like 2026-11-20T00:00:00Z (default: HEAD, the latest)"
    echo "Without a spec, it uses the only .spec in the current directory."
    exit 0
fi

index_state=HEAD
if [[ "${1:-}" == "--index-state" ]]; then
    if [[ -z "${2:-}" ]]; then
        echo "Error: --index-state needs a timestamp or HEAD" >&2
        exit 1
    fi
    index_state="$2"
    shift 2
fi

spec="${1:-}"
if [[ -z "$spec" ]]; then
    shopt -s nullglob
    specs=(*.spec)
    shopt -u nullglob
    if [[ ${#specs[@]} -ne 1 ]]; then
        echo "Error: found ${#specs[@]} .spec files here, pass the one to use" >&2
        echo "$usage" >&2
        exit 1
    fi
    spec="${specs[0]}"
fi

if [[ ! -f "$spec" ]]; then
    echo "Error: $spec doesn't exist" >&2
    exit 1
fi

for cmd in rpmbuild spectool cabal jq dnf5; do
    if ! command -v "$cmd" > /dev/null; then
        echo "Error: $cmd isn't installed" >&2
        exit 1
    fi
done

if [[ "$(rpm -E '%{?cabal_prep_online:yes}')" != yes ]]; then
    echo "Error: the cabal macros aren't installed, install anda-srpm-macros" >&2
    exit 1
fi

# rpmbuild runs with --nodeps, but cabal still needs the real GHC to resolve the plan
missing=()
while read -r dep _; do
    if ! rpm -q --whatprovides "$dep" > /dev/null 2>&1; then
        missing+=("$dep")
    fi
done < <(rpmspec -q --buildrequires "$spec" 2>/dev/null | grep -E '^ghc[0-9.]+( |$)')

if [[ ${#missing[@]} -gt 0 ]]; then
    echo "Error: cabal needs ${missing[*]} to resolve the plan, install it with: sudo dnf5 install ${missing[*]}" >&2
    exit 1
fi

spec_dir=$(cd "$(dirname "$spec")" && pwd)
spec_path="$spec_dir/$(basename "$spec")"

topdir=$(mktemp -d)
trap 'rm -rf "$topdir"' EXIT

mkdir -p "$topdir/SOURCES"
cp -a "$spec_dir/." "$topdir/SOURCES/"
if [[ ! -e "$topdir/SOURCES/cabal.project.freeze" ]]; then
    : > "$topdir/SOURCES/cabal.project.freeze"
fi

# cabal's solver checks pkg-config libraries, but installing every spec's BuildRequires makes updates way too slow.
# so cabal gets a fake pkg-config that answers from the repo metadata instead, with the newest version of each .pc.
# a library that's in the repos but not in BuildRequires can still end up in the plan. the real build fails on it then.
mkdir -p "$topdir/bin"
dnf5 -q repoquery --qf '%{provides}\n' --whatprovides 'pkgconfig(*)' 2> "$topdir/repoquery.log" |
    sed -nE 's/^pkgconfig\(([^)]+)\)( = ([0-9]+:)?(.*))?$/\1 \4/p' |
    sort -k1,1 -k2,2V |
    awk '{ version[$1] = $2 } END { for (name in version) print name, version[name] }' > "$topdir/pkg-config.db"
if [[ ! -s "$topdir/pkg-config.db" ]]; then
    cat "$topdir/repoquery.log" >&2
    echo "Error: couldn't read the pkg-config libraries from the repo metadata" >&2
    exit 1
fi

cat > "$topdir/bin/pkg-config" << SHIM
#!/usr/bin/env bash
db='$topdir/pkg-config.db'
case "\$1" in
    --version) echo 2.3.0 ;;
    --list-all) awk '{ print \$1, \$1 }' "\$db" ;;
    --modversion)
        shift
        printf '%s\n' "\$@" |
            awk 'NR == FNR { version[\$1] = \$2; next } !(\$1 in version) { exit 1 } { print version[\$1] }' "\$db" -
        ;;
    --variable) echo /usr/lib64/pkgconfig:/usr/share/pkgconfig ;;
    *) echo "cabalfreeze's pkg-config only answers cabal's solver, not: \$*" >&2; exit 1 ;;
esac
SHIM
chmod +x "$topdir/bin/pkg-config"

echo "Downloading sources..." >&2
if ! spectool -g -C "$topdir/SOURCES" "$spec_path" > "$topdir/spectool.log" 2>&1; then
    cat "$topdir/spectool.log" >&2
    echo "Error: couldn't download the sources" >&2
    exit 1
fi

echo "Running %prep against index-state $index_state..." >&2
if ! PATH="$topdir/bin:$PATH" rpmbuild -bp --nodeps \
    --define "_topdir $topdir" \
    --define "_sourcedir $topdir/SOURCES" \
    --define "cabal_regenerate_freeze $index_state" \
    --define "__tavro_bin /bin/true" \
    "$spec_path" > "$topdir/prep.log" 2>&1; then
    tail -n 40 "$topdir/prep.log" >&2
    echo "Error: %prep failed, the end of its log is above" >&2
    exit 1
fi

freeze=$(find "$topdir/BUILD" -mindepth 2 -maxdepth 3 -name cabal.project.freeze -print -quit)
if [[ -z "$freeze" ]]; then
    echo "Error: %prep finished but didn't make a cabal.project.freeze. Does the spec use %cabal_prep_online?" >&2
    exit 1
fi

cp "$freeze" "$spec_dir/cabal.project.freeze"
echo "Wrote $spec_dir/cabal.project.freeze ($(grep -o '^index-state:.*' "$freeze"))"
