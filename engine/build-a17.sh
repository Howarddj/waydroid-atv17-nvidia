#!/bin/bash
# Build Android TV 17 (LineageOS 24.0, WayDroid-ATV trees) system.img + vendor.img with the waydroid-nvidia
# "nvidia-prolapse" stack as vendor modules.
#
# Usage: ./build-a17.sh STAGE...      (run from the kit's root directory)
#   preflight  host tools, disk, git identity
#   sync       repo init/sync of LineageOS 24.0 + WayDroid-ATV manifests, then Waydroid's base patches
#   patches    this kit's verified patches (patches/<project path>/*.patch, git am -3, fail loudly)
#   product    install product/ into the tree and the prebuilts (NATIVE_BUNDLE, ANGLE_DIR), sha256-checked
#   lunch      print the product variables the build will use
#   build      m systemimage vendorimage
#   collect    images + sha256 + repo manifest -r + identity check into $STAGE_DIR, zipped
#   all        every stage above in order
#
# Environment (all optional except the two prebuilt directories for the product stage):
#   TREE            source tree, default ~/android/lineage-24.0
#   NATIVE_BUNDLE   output of waydroid-nvidia's packaging/native/collect.py (payload/ + BUILD-RECORD.json).
#                   MUST be the bundle of the installed waydroid-nvidia package: the host refuses a vendor image
#                   whose build_record differs from the package's.
#   ANGLE_DIR       ANGLE job output holding vendor/lib{,64}/egl/lib*_angle.so (waydroid-nvidia build/angle)
#   JOBS            default: all CPUs      MIN_FREE_GB  default 300      STAGE_DIR  default ./stage-a17
#   USE_CONTAINER   0 (default) builds on the host; preflight checks the host tools (Arch:
#                   yay -S lineageos-devel; pacman -S meson glslang python-mako python-yaml python-packaging).
#                   1 runs lunch/m in Containerfile's Docker image instead
#   BUILD_NETWORK   docker network for the build, default none; set bridge if the build needs to download
#   WITH_GAPPS      true/false -> ANDROID_USE_GAPPS (default: the product's own default, true)
# Nothing here pushes or uploads anything.
set -o pipefail   # no -u/-e: AOSP envsetup.sh and its shell functions are not set -u clean
HERE=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=pins.env
. "$HERE/pins.env"
TREE=$(realpath -m "${TREE:-$HOME/android/lineage-24.0}")
USE_CONTAINER=${USE_CONTAINER:-0}
JOBS=${JOBS:-$(nproc)}
MIN_FREE_GB=${MIN_FREE_GB:-300}
STAGE=${STAGE_DIR:-$PWD/stage-a17}
# OUT_DIR is handed to the build relative to the tree: Android 17's build passes "$OUT_DIR/siso_config" to Siso as
# --config_repo_dir, which Siso reads relative to the tree, so an absolute OUT_DIR fails at bootstrap with
# "failed to load @config//main.star". Default: the build's own "out".
OUT=$(realpath -m "${OUT_DIR:-$TREE/out}")
OUT_REL=$(realpath -m --relative-to="$TREE" "$OUT")
PRODUCT_OUT=$OUT/target/product/$PRODUCT_DEVICE
# Android 15+ lunch is <product>-<release>-<variant>. LUNCH_RELEASE empty: the release LineageOS records in
# vendor/lineage/vars/aosp_target_release (cp2a for lineage-24.0 at the time of writing), read once the tree exists.
resolve_lunch() {
    local rel=$LUNCH_RELEASE f=$TREE/vendor/lineage/vars/aosp_target_release
    if [ -z "$rel" ] && [ -f "$f" ]; then rel=$(sed -n 's/^aosp_target_release=//p' "$f" | head -1); fi
    LUNCH=$LUNCH_PRODUCT${rel:+-$rel}-$LUNCH_VARIANT
}
resolve_lunch
export WAYDROID_PATCH_SDK

die() { echo "ERROR: $*" >&2; exit 1; }
step() { echo "=== $(date '+%F %T') $*"; }

# Host build (USE_CONTAINER=0): what the Containerfile would otherwise provide. Mesa (NVK, built in-tree by the
# TV board config) needs meson, glslang, mako and, for NVK's Rust parts, rustc, bindgen and cbindgen on the host. (AOSP 17 needs no host ncurses 5: it uses prebuilts.)
host_tools() {
    local t miss=()
    for t in make gcc g++ bison flex gperf ninja cmake meson glslangValidator xmllint xsltproc lz4 zip pkg-config debugfs patchelf \
             rustc bindgen cbindgen; do
        command -v "$t" >/dev/null || miss+=("$t")
    done
    python3 -I -c 'import mako, yaml, packaging' 2>/dev/null || miss+=("python modules mako/yaml/packaging")
    [ ${#miss[@]} -eq 0 ] || die "host build tools missing: ${miss[*]}
  Arch:   yay -S --needed lineageos-devel
          sudo pacman -S --needed patchelf meson glslang python-mako python-yaml python-packaging ninja cmake lz4 rustup rust-bindgen cbindgen
          rustup default stable && rustup target add x86_64-linux-android i686-linux-android
  (or set USE_CONTAINER=1 to build in Docker)"
    local sr; sr=$(rustc --print sysroot)
    [ -d "$sr/lib/rustlib/x86_64-linux-android/lib" ] && [ -d "$sr/lib/rustlib/i686-linux-android/lib" ] ||
        die "rustc ($(command -v rustc)) has no Android standard library; Mesa's NVK needs it:
  rustup target add x86_64-linux-android i686-linux-android   (Arch: install rustup in place of rust first)"
    local mv; mv=$(meson --version)
    [ "$(printf '%s\n1.4.0\n' "$mv" | sort -V | head -1)" = 1.4.0 ] || die "meson $mv is older than 1.4"
    echo "host build: meson $mv, $(glslangValidator --version 2>/dev/null | head -1)"
}

preflight() {
    step preflight
    local t; for t in git python3 rsync sha256sum curl unzip zip; do command -v "$t" >/dev/null || die "missing tool $t"; done
    command -v repo >/dev/null || die "missing tool repo (Arch: yay -S lineageos-devel; Ubuntu: apt install repo)"
    git config user.email >/dev/null || [ -n "${GIT_COMMITTER_EMAIL:-}" ] || die "git identity missing: git am needs it (git config --global user.email/user.name)"
    mkdir -p "$(dirname "$TREE")"
    local probe=$TREE; [ -d "$probe" ] || probe=$(dirname "$TREE")
    local free; free=$(df -BG --output=avail "$probe" | tail -1 | tr -dc 0-9)
    [ "$free" -ge "$MIN_FREE_GB" ] || die "only ${free} GB free under $probe, need $MIN_FREE_GB (set MIN_FREE_GB to override)"
    if [ "$USE_CONTAINER" = 1 ]; then
        command -v docker >/dev/null && docker info >/dev/null 2>&1 || die "docker not usable; install it or set USE_CONTAINER=0"
    else
        host_tools
    fi
    echo "tree $TREE, ${free} GB free, jobs $JOBS, lunch $LUNCH"
}

sync() {
    step "sync $LINEAGE_BRANCH + WayDroid-ATV $ATV_VENDOR_BRANCH manifests (SDK $WAYDROID_PATCH_SDK)"
    mkdir -p "$TREE" && cd "$TREE" || die "cannot enter $TREE"
    # --depth=1: no git history (the build and the patches need none); saves tens of GB in .repo
    [ -d .repo ] || repo init -u "$LINEAGE_REPO_URL" -b "$LINEAGE_BRANCH" --git-lfs --depth=1 || die "repo init failed"
    repo sync build/make || die "repo sync build/make failed"
    # same as WayDroid-ATV's BUILDING.md: the generator drops 00-remotes/01-removes/02-waydroid.xml into local_manifests
    local gen="https://raw.githubusercontent.com/WayDroid-ATV/android_vendor_waydroid/$ATV_VENDOR_BRANCH/manifest_scripts/generate-manifest.sh"
    curl -fsSL "$gen" | bash || die "generate-manifest.sh failed"
    rm -f .repo/local_manifests/90-nvidia-forks.xml{,.old}   # left by kit versions that synced Howarddj's forks
    # --force-sync: a project whose source changed (those three, from the old forks to WayDroid-ATV) gets its git
    # metadata replaced instead of stopping the sync. None of the Waydroid base patches touch them.
    # a sync moves every project to its upstream and drops the Waydroid base patches committed on top, so they have
    # to be applied again after it (apply-waydroid-patches skips what is already there)
    rm -f .a17-base-patches-applied
    repo sync -c --no-tags --no-clone-bundle --force-sync -j"$JOBS" || die "repo sync failed (re-run sync; it resumes)"
    if [ ! -f .a17-base-patches-applied ]; then
        ( export TERM=dumb; . build/envsetup.sh >/dev/null && apply-waydroid-patches ) 2>&1 | tee .a17-base-patches.log |
            grep -E "Project|Applying|Conflicts|Already|INFO|WARNING|ALERT" || true
        grep -q "All patches applied fine" .a17-base-patches.log || base_patch_conflicts ||
            die "Waydroid base patches did not apply cleanly (see $TREE/.a17-base-patches.log)"
        touch .a17-base-patches-applied
    fi
}

# Some Waydroid base patches were written before LineageOS moved an app's sources under app/src/main (SetupWizard).
# The patch was written against the old layout, so it conflicts on current trees.
# Retry each conflicting patch with its paths moved under app/src/main and one line of context (upstream also
# reworded lines near the change); anything that still fails stops the build.
base_patch_conflicts() {
    local base=vendor/extra/waydroid-patches/base-patches-${SDK_LEVEL:-37} rel proj ok=0
    rel=$(grep -oE 'Conflicts +[^ ]+\.patch' .a17-base-patches.log | awk '{print $2}' | sort -u)
    [ -n "$rel" ] || return 1
    for rel in $rel; do
        proj=$(dirname "$rel")
        [ -f "$base/$rel" ] && [ -d "$proj/app/src/main" ] || return 1
        git -C "$proj" am --abort >/dev/null 2>&1 || true
        if git -C "$proj" log --format=%s -n 50 | grep -Fxq -- "$(git mailinfo /dev/null /dev/null < "$base/$rel" | sed -n 's/^Subject: //p')"; then
            echo "already applied: $rel"; continue
        fi
        echo "retrying under app/src/main: $rel"
        git -C "$proj" am -C1 --directory=app/src/main "$TREE/$base/$rel" >/dev/null 2>&1 || { git -C "$proj" am --abort >/dev/null 2>&1; return 1; }
        echo "applied under app/src/main: $rel"
    done
    return 0
}

patches() {
    step "kit patches"
    [ -f "$TREE/.a17-base-patches-applied" ] || die "run the sync stage first"
    drop_forks
    local dir proj p n=0
    while IFS= read -r dir; do
        proj=${dir#"$HERE"/patches/}
        [ -e "$TREE/$proj/.git" ] || die "no project $proj in $TREE for the patches in $dir"
        for p in "$dir"/*.patch; do
            # a patch is applied when its commit is there (a later patch of the series can change the lines an
            # earlier one touched, so its reverse no longer applies on its own) or when its reverse applies
            local subj
            subj=$(git mailinfo /dev/null /dev/null < "$p" 2>/dev/null | sed -n 's/^Subject: //p')
            if { [ -n "$subj" ] && git -C "$TREE/$proj" log --format=%s -n 300 2>/dev/null | grep -Fxq -- "$subj"; } ||
                git -C "$TREE/$proj" apply --reverse --check "$p" >/dev/null 2>&1; then
                echo "already applied: $proj $(basename "$p")"; continue
            fi
            [ -d "$(git -C "$TREE/$proj" rev-parse --git-path rebase-apply)" ] && git -C "$TREE/$proj" am --quit
            git -C "$TREE/$proj" am -q -3 "$p" || { git -C "$TREE/$proj" am --abort; die "$p does not apply to $proj"; }
            echo "applied: $proj $(basename "$p")"; n=$((n + 1))
        done
    done < <(find "$HERE/patches" -type f -name '*.patch' -printf '%h\n' | LC_ALL=C sort -u)
    echo "$n patch(es) applied"
    overlay_protocols
    mesa_tools_libs
}

# prebuilts/mesa-tools (mesa_clc, vtn_bindgen2, ...) keeps its big libraries as *.part.* chunks and its wrapper
# joins them into root/lib64 on first use. Android 17 builds with the source tree read-only, so that first use
# fails ("mktemp: ... Read-only file system"). Join them here, before the build, with the wrapper's own check.
mesa_tools_libs() {
    step "prebuilts/mesa-tools libraries"
    local libs="$TREE/prebuilts/mesa-tools/root/lib64" sum lib want n=0
    [ -d "$libs" ] || { echo "no $libs (nothing to do)"; return 0; }
    for sum in "$libs"/*.sha256; do
        [ -f "$sum" ] || continue
        lib=${sum%.sha256}; read -r want _ < "$sum" || die "unreadable $sum"
        [[ "$want" =~ ^[[:xdigit:]]{64}$ ]] || die "bad checksum file $sum"
        if [ -f "$lib" ] && [ "$(sha256sum "$lib" | cut -d' ' -f1)" = "$want" ]; then continue; fi
        compgen -G "$lib.part.*" >/dev/null || die "no chunks for $(basename "$lib") in $libs"
        cat "$lib".part.* > "$lib.tmp-a17" || die "joining $(basename "$lib") failed"
        [ "$(sha256sum "$lib.tmp-a17" | cut -d' ' -f1)" = "$want" ] || { rm -f "$lib.tmp-a17"; die "$(basename "$lib") failed its checksum after joining"; }
        mv -f "$lib.tmp-a17" "$lib"; n=$((n+1))
    done
    echo "$n librar$([ $n = 1 ] && echo y || echo ies) joined; all match their checksums"
}

# Kit versions before 2026.12.29.27 synced hardware/waydroid, external/minigbm and device/waydroid/waydroid from
# Howarddj's *-nvidia forks, which carried the same commits as patches/. A tree from then still has the forks
# manifest: drop it and re-sync those three projects from WayDroid-ATV, so patches/ applies to them like everywhere else.
OLD_FORK_PATHS="hardware/waydroid external/minigbm device/waydroid/waydroid"
drop_forks() {
    local m="$TREE/.repo/local_manifests/90-nvidia-forks.xml"
    [ -f "$m" ] || [ -f "$m.old" ] || return 0
    step "switch $OLD_FORK_PATHS from the old forks to WayDroid-ATV"
    [ -f "$m" ] && mv -f "$m" "$m.old"   # repo reads only *.xml; kept until the re-sync worked, so a failure retries
    # shellcheck disable=SC2086
    ( cd "$TREE" && repo sync -c --no-tags --no-clone-bundle --force-sync $OLD_FORK_PATHS ) ||
        die "re-syncing $OLD_FORK_PATHS from WayDroid-ATV failed (run the build again; it retries)"
    rm -f "$m.old"
}

# Newer Wayland protocol XMLs for hwcomposer.waydroid (overlays/external/wayland-protocols).
# The A17 contents of external/wayland-protocols are not known to this kit, so nothing is
# patched blind: a file is copied only where the tree's copy is missing or declares a lower
# version of some interface than the kit's, and never where the tree's copy is newer. Every
# file must already be listed in the project's Android.bp, or no header is generated for it.
overlay_protocols() {
    step "wayland-protocols overlay"
    local src="$HERE/overlays/external/wayland-protocols" dst="$TREE/external/wayland-protocols"
    [ -d "$dst" ] || die "no external/wayland-protocols in $TREE"
    python3 - "$src" "$dst" <<'PY' || die "wayland-protocols overlay failed (see above)"
import os, re, shutil, sys
src, dst = sys.argv[1], sys.argv[2]
bp = open(os.path.join(dst, "Android.bp")).read()
def versions(path):
    if not os.path.exists(path):
        return {}
    return {n: int(v) for n, v in re.findall(r'<interface name="([^"]+)" version="(\d+)"', open(path).read())}
bad = False
for root, _, files in os.walk(os.path.join(src, "freedesktop.org")):
    for f in files:
        rel = os.path.relpath(os.path.join(root, f), src)
        if rel not in bp:
            print(f"ERROR: {rel} is not listed in external/wayland-protocols/Android.bp; "
                  "hwcomposer.waydroid needs its header", file=sys.stderr)
            bad = True
            continue
        kit, tree = versions(os.path.join(src, rel)), versions(os.path.join(dst, rel))
        newer_in_tree = [n for n in tree if tree[n] > kit.get(n, 0)]
        older_in_tree = [n for n in kit if kit[n] > tree.get(n, 0)]
        if newer_in_tree:
            print(f"kept (tree is newer): {rel} {newer_in_tree}")
        elif older_in_tree:
            os.makedirs(os.path.dirname(os.path.join(dst, rel)), exist_ok=True)
            shutil.copyfile(os.path.join(src, rel), os.path.join(dst, rel))
            print(f"overlaid: {rel} (newer: {older_in_tree})")
        else:
            print(f"unchanged: {rel}")
sys.exit(1 if bad else 0)
PY
}

write_if_changed() {   # write_if_changed FILE (content on stdin): keeps the mtime of an unchanged file
    local tmp; tmp=$(mktemp) && cat > "$tmp"
    if cmp -s "$tmp" "$1"; then rm -f "$tmp"; else mv "$tmp" "$1" && chmod 0644 "$1"; fi
}

product() {
    step "product layer"
    local nb=${NATIVE_BUNDLE:-} ad=${ANGLE_DIR:-}
    [ -n "$nb" ] && [ -f "$nb/BUILD-RECORD.json" ] && [ -d "$nb/payload" ] || die "NATIVE_BUNDLE=$nb is not a native release bundle (payload/ + BUILD-RECORD.json from waydroid-nvidia packaging/native/collect.py)"
    [ -n "$ad" ] && [ -f "$ad/vendor/lib64/egl/libGLESv2_angle.so" ] && [ -f "$ad/vendor/lib/egl/libGLESv2_angle.so" ] || die "ANGLE_DIR=$ad has no vendor/lib{,64}/egl/libGLESv2_angle.so"
    python3 -I - "$nb" <<'PY' || die "native bundle $nb does not match its BUILD-RECORD.json"
import hashlib, json, os, sys
nb = sys.argv[1]
rec = json.load(open(os.path.join(nb, "BUILD-RECORD.json")))
want = {p: h for p, h in rec["files"].items() if p.startswith("payload/")}
want.update(rec.get("driver_files") or {})
bad = [p for p, h in want.items() if hashlib.sha256(open(os.path.join(nb, p), "rb").read()).hexdigest() != h]
if not any(p.startswith("driver/media/odm/") for p in want):
    sys.exit("the bundle carries no driver/media/odm files (BUILD-RECORD.json driver_files)")
print("bundle", rec.get("release") or "-", "commit", rec["commit"], "dirty", rec["dirty"], len(want), "files")
sys.exit(1 if bad else print("sha256 ok") or 0)
PY
    local d
    for d in $PRODUCT_DIRS; do
        mkdir -p "$TREE/$d"
        rsync -rlp --checksum --delete --exclude=/identity.mk --exclude=/prebuilts "$HERE/product/$d/" "$TREE/$d/"
    done
    local rec_sha version
    rec_sha=$(sha256sum "$nb/BUILD-RECORD.json" | cut -d' ' -f1)
    version=$(python3 -I -c 'import json,sys; r=json.load(open(sys.argv[1])); print(r.get("release") or "git-" + r["commit"][:12])' "$nb/BUILD-RECORD.json")
    [[ "$version" =~ ^[A-Za-z0-9._+-]+$ ]] || die "bundle version '$version' is not a property-safe string"
    printf '%s\n' "# Generated by build-a17.sh (product stage) from NATIVE_BUNDLE; not in the source tree." \
        'PRODUCT_VENDOR_PROPERTIES += \' \
        "    ro.vendor.nvidia_prolapse.version=$version \\" \
        "    ro.vendor.nvidia_prolapse.build_record=$rec_sha" | write_if_changed "$TREE/vendor/nvidia-prolapse/identity.mk"
    local pre=$TREE/vendor/nvidia-prolapse/prebuilts
    mkdir -p "$pre/native" "$pre/angle/vendor" "$pre/media/odm"
    rsync -rlp --checksum --delete "$nb/payload/" "$pre/native/payload/"
    rsync -rlp --checksum "$nb/BUILD-RECORD.json" "$pre/native/"
    rsync -rlp --checksum --delete "$nb/driver/media/odm/etc/" "$pre/media/odm/etc/"
    rsync -rlp --checksum --delete --include='*/' --include='lib*_angle.so' --exclude='*' "$ad/vendor/" "$pre/angle/vendor/"
    nvc2_sources "$nb" "$pre/nvc2"
    gtv_apps "$pre/gtv"
    echo "identity: ro.vendor.nvidia_prolapse.version=$version build_record=$rec_sha"
}

# The Codec2 NVDEC service for Android 17 (product/vendor/nvidia-prolapse/Android.bp): the C++ shim and the
# Rust codec2 core at the driver commit the bundle records, the core built here as an x86_64 Android staticlib
# (the driver's rust-toolchain.toml pins the toolchain; rustup installs it). The checkout lives in $OUT, which
# Soong does not scan (the driver repo has Android.bp files of its own).
nvc2_sources() {   # nvc2_sources NATIVE_BUNDLE DEST
    local nb=$1 dst=$2 src=$OUT/nvc2-src url commit
    read -r url commit < <(python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1]))["driver"]; print(d["url"], d["commit"])' "$nb/BUILD-RECORD.json") ||
        die "BUILD-RECORD.json has no driver url/commit"
    [[ "$commit" =~ ^[0-9a-f]{40}$ ]] || die "bad driver commit '$commit' in BUILD-RECORD.json"
    if [ "$(git -C "$src" rev-parse HEAD 2>/dev/null)" != "$commit" ]; then
        step "nvidia-prolapse driver $commit (Codec2 service sources)"
        mkdir -p "$src"
        [ -d "$src/.git" ] || git -C "$src" init -q || die "git init $src failed"
        git -C "$src" fetch -q --depth 1 "$url" "$commit" && git -C "$src" checkout -q --force FETCH_HEAD ||
            die "could not fetch $url $commit"
    fi
    command -v cargo >/dev/null || die "cargo missing (rustup: ./run.sh installs it)"
    step "Rust codec2 core for x86_64 Android"
    # the driver pins its toolchain (rust-toolchain.toml, with the Android targets); newer rustup no longer
    # installs it implicitly
    ( cd "$src" && rustup toolchain install >/dev/null 2>&1 ) || true
    ( cd "$src" && cargo build --quiet --profile release-staticlib --target x86_64-linux-android -p codec2 --lib \
        --target-dir "$src/target" ) || die "building the Rust codec2 core failed"
    mkdir -p "$dst/c2" "$dst/core" "$dst/video"
    local f
    for f in c2/service.cpp c2/NvC2Component.cpp c2/NvC2Component.h core/nv_c2_core.h; do
        cmp -s "$src/media/$f" "$dst/$f" || cp "$src/media/$f" "$dst/$f"
    done
    cmp -s "$src/rm/video/nv_video.h" "$dst/video/nv_video.h" || cp "$src/rm/video/nv_video.h" "$dst/video/nv_video.h"
    cmp -s "$src/target/x86_64-linux-android/release-staticlib/libcodec2.a" "$dst/libcodec2.a" ||
        cp "$src/target/x86_64-linux-android/release-staticlib/libcodec2.a" "$dst/libcodec2.a"
    # link-time copy of the bundle's libnv_bionic_native.so with a DT_SONAME: the bundle's file has none, so the
    # linker would record its build path as the service's NEEDED entry (the installed file stays byte-identical)
    local lib=$nb/payload/vendor_extra/lib64/libnv_bionic_native.so
    if ! cmp -s "$lib" "$dst/.libnv_bionic_native.src" || [ ! -f "$dst/libnv_bionic_native.so" ]; then
        cp "$lib" "$dst/libnv_bionic_native.so.tmp" && chmod u+w "$dst/libnv_bionic_native.so.tmp" &&
            patchelf --set-soname libnv_bionic_native.so "$dst/libnv_bionic_native.so.tmp" &&
            mv "$dst/libnv_bionic_native.so.tmp" "$dst/libnv_bionic_native.so" && cp "$lib" "$dst/.libnv_bionic_native.src" ||
            die "giving the link copy of libnv_bionic_native.so a SONAME failed (patchelf)"
    fi
    local rc=$src/media/odm/etc/init/android.hardware.media.c2@1.2-service-nvprolapse.rc
    [ -f "$rc" ] || die "$rc missing"
    sed -e 's|/odm/bin/hw/android.hardware.media.c2@1.2-service-nvprolapse$|/vendor/bin/hw/android.hardware.media.c2@1.2-service-nvprolapse-a17|' \
        -e '1i # Generated by build-a17.sh from the driver'"'"'s rc: the Android 17 rebuild of the service.' "$rc" |
        write_if_changed "$dst/android.hardware.media.c2@1.2-service-nvprolapse-a17.rc"
    grep -q 'nvprolapse-a17$' "$dst/android.hardware.media.c2@1.2-service-nvprolapse-a17.rc" ||
        die "the driver's service rc no longer names /odm/bin/hw/android.hardware.media.c2@1.2-service-nvprolapse"
    echo "Codec2 service sources: driver ${commit:0:12}"
}

# Google TV apps with x86_64 native code. vendor/gapps_tv ships Google TV Home (TVLauncherX), the screensaver
# (TVDreamX) and the TV keyboard (LatinIMEGoogleTv) as 32-bit ARM only, and Android 17's native bridge here is
# arm64-only, so they cannot run. Google's own Google TV emulator image (x86_64, Android 16) carries x86_64 builds
# of the launcher, keyboard, GMS Core and Play Store and an arm64 screensaver: take those from it, as override
# modules (vendor/gapps_tv itself is not touched). GTV_APPS=0 skips this; WITH_GAPPS=false never installs them.
GTV_IMG_URL=https://dl.google.com/android/repository/sys-img/google-tv/x86_64-36_r04.zip
GTV_IMG_SHA1=a2dce29124eeb4f3611efcfb23260dd6b40abd0d
GTV_IMG_SIZE=1010386331
# partition dir module bp-flags
GTV_APPS_LIST="
product priv-app/TVLauncherXPrebuilt privileged
product priv-app/TVDreamXPrebuilt privileged
product app/LatinIMEGoogleTvPrebuilt -
product priv-app/PrebuiltGmsCorePano privileged
product priv-app/Tubesky privileged
system_ext priv-app/GoogleServicesFramework privileged
"
gtv_apps() {   # gtv_apps DEST (vendor/nvidia-prolapse/prebuilts/gtv)
    local dst=$1 cache=$TREE/.a17-cache/gtv zip
    if [ "${WITH_GAPPS:-true}" = false ] || [ "${GTV_APPS:-1}" = 0 ]; then
        [ -d "$dst" ] && { step "Google TV x86_64 apps: off"; rm -rf "$dst"; }
        return 0
    fi
    zip=$cache/$(basename "$GTV_IMG_URL")
    local stamp="$GTV_IMG_SHA1 $(sha256sum "$HERE/tools/gtv-extract.py" | cut -c1-16) $(echo "$GTV_APPS_LIST" | sha256sum | cut -c1-16)"
    if [ "$(cat "$dst/.stamp" 2>/dev/null)" = "$stamp" ]; then
        echo "Google TV x86_64 apps: up to date"
        return 0
    fi
    step "Google TV x86_64 apps (from Google's Google TV emulator image)"
    command -v debugfs >/dev/null || die "debugfs missing (e2fsprogs)"
    mkdir -p "$cache"
    if [ "$(stat -c%s "$zip" 2>/dev/null)" != "$GTV_IMG_SIZE" ] || [ "$(sha1sum "$zip" | cut -d' ' -f1)" != "$GTV_IMG_SHA1" ]; then
        echo "downloading $GTV_IMG_URL (1.0 GB, kept in $cache)"
        curl -fL --retry 3 -C - -o "$zip.part" "$GTV_IMG_URL" || curl -fL --retry 3 -o "$zip.part" "$GTV_IMG_URL" ||
            die "download of $GTV_IMG_URL failed (GTV_APPS=0 builds without these apps)"
        [ "$(sha1sum "$zip.part" | cut -d' ' -f1)" = "$GTV_IMG_SHA1" ] || { rm -f "$zip.part"; die "$GTV_IMG_URL: sha1 mismatch"; }
        mv "$zip.part" "$zip"
    fi
    local tmp=$cache/parts
    rm -rf "$tmp" "$dst.new"
    python3 -I "$HERE/tools/gtv-extract.py" "$zip" "$tmp" product system_ext || die "extracting the emulator image failed"
    mkdir -p "$dst.new"
    local part dir flags mod mods=() bp="$dst.new/Android.bp"
    {
        echo "// Generated by build-a17.sh (gtv_apps) from $(basename "$GTV_IMG_URL"); not in the source tree."
        echo "// Each module replaces the vendor/gapps_tv module of the same app (32-bit ARM or 32-bit x86 there)."
    } > "$bp"
    while read -r part dir flags; do
        [ -n "$part" ] || continue
        mod=$(basename "$dir")
        mkdir -p "$dst.new/$mod"
        debugfs -R "dump /$dir/$mod.apk $dst.new/$mod/$mod.apk" "$tmp/$part.img" >/dev/null 2>&1
        [ -s "$dst.new/$mod/$mod.apk" ] || die "$dir/$mod.apk not in the emulator's $part image"
        {
            echo
            echo "android_app_import {"
            echo "    name: \"gtv_$mod\","
            echo "    apk: \"$mod/$mod.apk\","
            echo "    presigned: true,"
            echo "    preprocessed: true,"
            echo "    dex_preopt: { enabled: false },"
            [ "$flags" = privileged ] && echo "    privileged: true,"
            echo "    ${part}_specific: true,"
            echo "    overrides: [\"$mod\"],"
            echo "}"
        } >> "$bp"
        mods+=("gtv_$mod")
    done <<< "$GTV_APPS_LIST"
    # the newer apps' privileged permissions: the emulator's allowlists, installed under their own names
    # (SystemConfig merges every file's entries per package) so vendor/gapps_tv's stay as they are
    local f name
    for part in product system_ext; do
        for f in $(debugfs -R "ls /etc/permissions" "$tmp/$part.img" 2>/dev/null | tr -s ' \t' '\n' | grep -E '^privapp-permissions-(atv|google).*\.xml$') \
                 $(debugfs -R "ls /etc/default-permissions" "$tmp/$part.img" 2>/dev/null | tr -s ' \t' '\n' | grep -E '\.xml$' | sed 's|^|default-permissions/|'); do
            case $f in default-permissions/*) sub=default-permissions; f=${f#*/} ;; *) sub=permissions ;; esac
            name=gtv-$f
            mkdir -p "$dst.new/etc/$part/$sub"
            debugfs -R "dump /etc/$sub/$f $dst.new/etc/$part/$sub/$name" "$tmp/$part.img" >/dev/null 2>&1
            [ -s "$dst.new/etc/$part/$sub/$name" ] || continue
            {
                echo
                echo "prebuilt_etc {"
                echo "    name: \"${part}_$name\","
                echo "    src: \"etc/$part/$sub/$name\","
                echo "    filename: \"$name\","
                echo "    relative_install_path: \"$sub\","
                echo "    ${part}_specific: true,"
                echo "}"
            } >> "$bp"
            mods+=("${part}_$name")
        done
    done
    rm -rf "$tmp"
    {
        echo "# Generated by build-a17.sh (gtv_apps); included by vendor/nvidia-prolapse/prolapse.mk."
        echo 'ifeq ($(ANDROID_USE_GAPPS),true)'
        echo 'PRODUCT_PACKAGES += \'
        printf '    %s \\\n' "${mods[@]}" | sed '$ s/ \\$//'
        echo 'endif'
    } > "$dst.new/gtv.mk"
    echo "$stamp" > "$dst.new/.stamp"
    rm -rf "$dst" && mv "$dst.new" "$dst"
    echo "Google TV x86_64 apps: ${#mods[@]} modules ($(ls "$dst" | grep -vc -e etc -e '\.' ) apps)"
}

BUILDENV_IMAGE=a17-buildenv:$(sha256sum "$HERE/Containerfile" | cut -c1-12)

buildenv() {
    [ "$USE_CONTAINER" = 1 ] || return 0
    docker image inspect "$BUILDENV_IMAGE" >/dev/null 2>&1 || {
        step "build $BUILDENV_IMAGE"; docker build -q -t "$BUILDENV_IMAGE" - < "$HERE/Containerfile" || die "docker build failed"; }
}

in_env() {   # run $1 after envsetup + lunch, in the container (or on the host with USE_CONTAINER=0)
    resolve_lunch
    local genv=()
    [ -n "${WITH_GAPPS:-}" ] && genv=(-e "ANDROID_USE_GAPPS=$WITH_GAPPS")
    if [ "$USE_CONTAINER" = 1 ]; then
        buildenv
        docker run --rm --init --network "${BUILD_NETWORK:-none}" --hostname a17-buildenv --user "$(id -u):$(id -g)" \
            -v "$TREE:$TREE" -w "$TREE" -e HOME="$TREE/.buildenv-home" -e USER="$(id -un)" -e TERM=dumb \
            -e OUT_DIR="$OUT_REL" -e A17_LUNCH="$LUNCH" -e CMD="$1" "${genv[@]}" "$BUILDENV_IMAGE" \
            bash -c 'mkdir -p "$HOME"; source build/envsetup.sh >/dev/null && lunch "$A17_LUNCH" >/dev/null && eval "$CMD"'
    else
        ( cd "$TREE" && export TERM=dumb OUT_DIR="$OUT_REL" && [ -z "${WITH_GAPPS:-}" ] || export ANDROID_USE_GAPPS="$WITH_GAPPS"
          source build/envsetup.sh >/dev/null && lunch "$LUNCH" >/dev/null && eval "$1" )
    fi
}

lunch_stage() {
    step "lunch $LUNCH"
    in_env 'for v in TARGET_PRODUCT TARGET_BUILD_VARIANT TARGET_ARCH TARGET_2ND_ARCH PLATFORM_VERSION PLATFORM_SDK_VERSION PRODUCT_OUT; do echo "$v=$(get_build_var $v)"; done' \
        || die "lunch $LUNCH failed (if the release is the problem, set LUNCH_RELEASE in pins.env; the tree's releases are in vendor/lineage/release/release_configs/)"
}

build() {
    step "m systemimage vendorimage -j$JOBS (OUT_DIR=$OUT)"
    local t0=$SECONDS want mark="$OUT/.a17-gapps"
    # the Google TV app set counts as part of the setting: a new set must not leave the old apps in $OUT
    want="${WITH_GAPPS:-default}"
    [ -f "$TREE/vendor/nvidia-prolapse/prebuilts/gtv/.stamp" ] && want="$want gtv-$(sha1sum < "$TREE/vendor/nvidia-prolapse/prebuilts/gtv/.stamp" | cut -c1-8)"
    # switching GApps on/off leaves the other setting's apps installed in $OUT (and so in system.img)
    # unless the installed files are cleared first
    if [ "$(cat "$mark" 2>/dev/null || echo default)" != "$want" ]; then
        step "GApps setting changed ($(cat "$mark" 2>/dev/null || echo default) -> $want): m installclean"
        in_env "m installclean" || die "installclean failed"
    fi
    in_env "m -j$JOBS systemimage vendorimage" || die "build failed"
    echo "$want" > "$mark"
    echo "build time: $(( SECONDS - t0 )) s"
}

collect() {
    step "collect into $STAGE"
    local f; for f in system.img vendor.img; do [ -f "$PRODUCT_OUT/$f" ] || die "no $PRODUCT_OUT/$f (run the build stage)"; done
    mkdir -p "$STAGE"
    cp "$PRODUCT_OUT/system.img" "$PRODUCT_OUT/vendor.img" "$STAGE/"
    ( cd "$TREE" && repo manifest -r ) > "$STAGE/tree-manifest.xml" 2>/dev/null || echo "WARN: repo manifest -r failed; the build is not reproducible without it" >&2
    if command -v debugfs >/dev/null; then
        debugfs -R "cat /build.prop" "$STAGE/vendor.img" 2>/dev/null > "$STAGE/vendor-build.prop"
        local rec; rec=$(sha256sum "$TREE/vendor/nvidia-prolapse/prebuilts/native/BUILD-RECORD.json" | cut -d' ' -f1)
        grep -qx "ro.vendor.nvidia_prolapse.build_record=$rec" "$STAGE/vendor-build.prop" || die "vendor.img /build.prop lacks the nvidia_prolapse identity (identity.mk not built in?)"
        grep -q '^ro.vendor.nvidia_prolapse.version=' "$STAGE/vendor-build.prop" || die "vendor.img lacks ro.vendor.nvidia_prolapse.version"
    else
        echo "WARN: no debugfs, vendor.img identity not checked" >&2
    fi
    ( cd "$STAGE" && sha256sum system.img vendor.img > SHA256SUMS && cat SHA256SUMS &&
      zip -q -9 "lineage-24.0-$(date +%Y%m%d)-UNOFFICIAL-WayDroidATV-nvidia-prolapse_x86_64.zip" system.img vendor.img SHA256SUMS tree-manifest.xml )
    ls -l "$STAGE"
}

[ $# -gt 0 ] || { sed -n '2,25p' "$0"; exit 2; }
for s in "$@"; do
    case "$s" in
        preflight) preflight ;; sync) sync ;; patches) patches ;; product) product ;; lunch) lunch_stage ;;
        build) build ;; collect) collect ;;
        all) preflight; sync; patches; product; lunch_stage; build; collect ;;
        *) die "unknown stage $s" ;;
    esac
done
