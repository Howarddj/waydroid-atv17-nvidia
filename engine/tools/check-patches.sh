#!/bin/bash
# Re-check that this kit's patches (engine/patches, applied by build-a17.sh) still apply to the current WayDroid-ATV
# A17 branches. Shallow, read-only clones into $WORK; no Android tree needed.
# Usage: tools/check-patches.sh [WORKDIR]      (default ./check-work)
set -o pipefail
HERE=$(cd "$(dirname "$0")/.." && pwd)
WORK=$(realpath -m "${1:-check-work}"); mkdir -p "$WORK"; cd "$WORK" || exit 1
ATV=https://github.com/WayDroid-ATV
clone() {   # clone NAME REPO BRANCH
    [ -d "$1/.git" ] || GIT_LFS_SKIP_SMUDGE=1 git clone -q --depth 1 --single-branch -b "$3" "$ATV/$2.git" "$1" || { echo "clone of $2 failed" >&2; exit 1; }
}
sequential() {   # sequential DIR PATCHDIR: apply in order on a throwaway copy, as the build does (git am), report each
    local tmp ok=0 bad=0 p; tmp=$(mktemp -d); cp -a "$1" "$tmp/r"
    for p in $(ls "$2"/*.patch | LC_ALL=C sort); do
        if git -C "$tmp/r" -c user.email=t@t -c user.name=t am -q "$p" >/dev/null 2>&1; then ok=$((ok+1)); echo "  ok    $(basename "$p")"
        else bad=$((bad+1)); echo "  FAIL  $(basename "$p")"; git -C "$tmp/r" am --abort >/dev/null 2>&1; fi
    done
    echo "  => $ok applied, $bad failed"; rm -rf "$tmp"
}
clone device android_device_waydroid_waydroid lineage-24.0
clone minigbm android_external_minigbm lineage-24.0
clone hwwaydroid android_hardware_waydroid lineage-23.0
echo "== patches/ (applied by build-a17.sh)"
echo "device/waydroid/waydroid (lineage-24.0):"; sequential device "$HERE/patches/device/waydroid/waydroid"
# hardware/interfaces is large: blobless clone, only the two touched files are fetched
if [ ! -d interfaces/.git ]; then
    GIT_LFS_SKIP_SMUDGE=1 git clone -q --depth 1 --single-branch -b lineage-24.0 --filter=blob:none --no-checkout "$ATV/android_hardware_interfaces.git" interfaces || exit 1
fi
rm -rf ifc; for f in $(grep -h '^diff --git' "$HERE"/patches/hardware/interfaces/*.patch | sed 's#.* a/\([^ ]*\) b/.*#\1#'); do
    mkdir -p "ifc/$(dirname "$f")"; git -C interfaces show "HEAD:$f" > "ifc/$f" || { echo "cannot read $f"; exit 1; }; done
echo "hardware/interfaces (lineage-24.0), files only:"
for p in "$HERE"/patches/hardware/interfaces/*.patch; do
    ( cd ifc && git apply --check "$p" ) 2>/dev/null && echo "  ok    $(basename "$p")" || echo "  FAIL  $(basename "$p")"; done
echo "external/minigbm (lineage-24.0):"; sequential minigbm "$HERE/patches/external/minigbm"
echo "hardware/waydroid (lineage-23.0, the branch the A17 manifest uses):"; sequential hwwaydroid "$HERE/patches/hardware/waydroid"
