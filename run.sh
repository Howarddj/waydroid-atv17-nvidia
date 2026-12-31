#!/usr/bin/env bash
# Android TV 17 (LineageOS 24.0, WayDroid-ATV) images for waydroid-nvidia's nvidia-prolapse mode, in one tool.
#
#   ./run.sh                do everything: check, install build tools, build, then offer to install
#   ./run.sh build          everything up to finished images, no install
#   ./run.sh install        install the built images into Waydroid (asks first)
#   ./run.sh restore        go back to your Android 13 waydroid-nvidia setup (asks first)
#   ./run.sh report         collect the last build log + an Android boot log into one file to send for help
#   ./run.sh status         what has been done so far
#   ./run.sh slim           re-download a tree synced with full git history without it (asks first)
#
# Options: --yes (answer yes to every question)   --tree DIR (where the 300 GB source tree goes)
#          --jobs N   --resync (sync the source tree again)   --no-gapps
#
# Every step can be re-run: a stopped or failed run continues where it left off. Nothing is installed into
# Waydroid without asking, and the first install keeps your Android 13 system image and apps for `restore`.
set -o pipefail

KIT=$(cd "$(dirname "$(readlink -f "$0")")" && pwd)
ENGINE=$KIT/engine
STATE=$KIT/state
LOGS=$KIT/logs
OUTD=$KIT/output
WORKD=$KIT/work
R=${A17_TEST_ROOT:-}                    # test prefix for the system paths below; empty on a real machine
SUDO=${A17_TEST_SUDO-sudo}
WN=$R/usr/lib/waydroid-nvidia
BUNDLE=$WN/native/release
VTOOL=$WN/native/packaging/native/vendor_image.py
WCFG=$R/var/lib/waydroid/waydroid.cfg
INST=$R/var/lib/waydroid-atv17-nvidia   # our channels, the Android 13 backup and the install marker
WDATA=${A17_WDATA:-$HOME/.local/share/waydroid/data}
PRODUCT_DEVICE=waydroid_nvidia_tv_x86_64

YES=0 RESYNC=0 GAPPS="" CMD="" TREE_ARG="" JOBS_ARG=""

c_b=$'\e[1m' c_g=$'\e[32m' c_y=$'\e[33m' c_r=$'\e[31m' c_0=$'\e[0m'
[ -t 1 ] || { c_b="" c_g="" c_y="" c_r="" c_0=""; }
say()  { echo "${c_b}==>${c_0} $*"; }
ok()   { echo "${c_g}  ok${c_0} $*"; }
warn() { echo "${c_y}WARNING:${c_0} $*" >&2; }
die() {
    echo "${c_r}ERROR:${c_0} $*" >&2
    [ -n "${LOG:-}" ] && echo "Full log: $LOG   (./run.sh report makes a file to send for help)" >&2
    exit 1
}
ask() {   # ask "question" [default y|n]
    local q=$1 def=${2:-n} a
    [ "$YES" = 1 ] && { echo "$q [auto: yes]"; return 0; }
    [ -r /dev/tty ] || die "$q: no terminal to ask on (use --yes)"
    if [ "$def" = y ]; then printf '%s [Y/n] ' "$q" >/dev/tty; else printf '%s [y/N] ' "$q" >/dev/tty; fi
    read -r a </dev/tty || a=""
    a=${a:-$def}; [[ "$a" =~ ^[Yy] ]]
}
mark() { mkdir -p "$STATE"; date '+%F %T' > "$STATE/done.$1"; }
done_() { [ -f "$STATE/done.$1" ]; }

usage() { awk 'NR>1 && !/^#/{exit} NR>1' "$0" | sed 's/^# \{0,1\}//'; exit "${1:-0}"; }

while [ $# -gt 0 ]; do
    case "$1" in
        --yes|-y) YES=1 ;;
        --tree) TREE_ARG=${2:?--tree needs a directory}; shift ;;
        --jobs) JOBS_ARG=${2:?--jobs needs a number}; shift ;;
        --resync) RESYNC=1 ;;
        --no-gapps) GAPPS=false ;;
        -h|--help) usage 0 ;;
        all|build|install|restore|report|status|slim) [ -z "$CMD" ] || { echo "only one command at a time" >&2; usage 2; }; CMD=$1 ;;
        __root-install|__root-restore) CMD=$1; shift; break ;;
        *) echo "unknown argument: $1" >&2; usage 2 ;;
    esac
    shift
done
CMD=${CMD:-all}

# ------------------------------------------------------------------ root helpers (run through sudo by this script)
cfg_get() { python3 -I -c 'import configparser,sys; c=configparser.ConfigParser(); c.read(sys.argv[1]); print(c.get("waydroid",sys.argv[2],fallback=""))' "$WCFG" "$1"; }
cfg_set() {   # cfg_set key value [key value ...]
    python3 -I - "$WCFG" "$@" <<'PY'
import configparser, os, sys
path, kv = sys.argv[1], sys.argv[2:]
c = configparser.ConfigParser(); c.read(path)
for k, v in zip(kv[::2], kv[1::2]):
    c["waydroid"][k] = v
tmp = path + ".a17-tmp"
with open(tmp, "w") as f:
    c.write(f)
os.chmod(tmp, os.stat(path).st_mode & 0o777)
os.replace(tmp, path)
PY
}
container_stop() {
    systemctl stop waydroid-container.service 2>/dev/null || true
    local _i; for _i in $(seq 30); do systemctl is-active --quiet waydroid-container.service || return 0; sleep 1; done
    die "waydroid-container.service did not stop"
}

gpu_awake() {   # gpu_awake on|restore: keep NVIDIA GPUs at full power while the gate runs
    # A laptop dGPU idles in runtime D3; NVK then fails with RM status 0x11 (NV_ERR_GPU_NOT_FULL_POWER).
    local d f
    for d in "$R"/sys/bus/pci/devices/*; do
        [ "$(cat "$d/vendor" 2>/dev/null)" = 0x10de ] || continue
        case "$(cat "$d/class" 2>/dev/null)" in 0x03*) ;; *) continue ;; esac
        f=$d/power/control; [ -w "$f" ] || continue
        if [ "$1" = on ]; then
            cat "$f" > "$INST/.power-control.${d##*/}" 2>/dev/null && echo on > "$f"
        elif [ -f "$INST/.power-control.${d##*/}" ]; then
            cat "$INST/.power-control.${d##*/}" > "$f"; rm -f "$INST/.power-control.${d##*/}"
        fi
    done
    [ "$1" != on ] || sleep 1
}

vendor_install() {   # vendor_install IMAGES VENDOR_ZIP VENDOR_CHANNEL: waydroid-nvidia's installer, which gates first
    # The gate copies the image's bionic linker from the Android 13 (flattened APEX, VNDK) paths, which
    # Android 17 does not have. While it runs, system.img is a stand-in with those paths filled from the
    # Android 17 images (engine/tools/gate-shim.py); the real one goes back right after, pass or fail.
    local images=$1 vzip=$2 vchan=$3 shim=$INST/gate-system.img aside=$1/.system.img.a17-real rc swapped=0
    say "preparing Android 17's runtime for waydroid-nvidia's GPU test"
    rm -f "$shim"
    python3 -I "$KIT/engine/tools/gate-shim.py" "$images/system.img" "$vzip" "$shim"; rc=$?
    if [ "$rc" = 0 ]; then
        mv "$images/system.img" "$aside" && mv "$shim" "$images/system.img" || { rm -f "$shim"; return 1; }
        swapped=1
    elif [ "$rc" != 3 ]; then
        warn "could not prepare the stand-in system image (above)"; rm -f "$shim"; return 1
    fi
    gpu_awake on
    python3 "$VTOOL" install --zip "$vzip" --channel "$vchan"; rc=$?
    gpu_awake restore
    if [ "$swapped" = 1 ]; then
        rm -f "$images/system.img" && mv "$aside" "$images/system.img" || { warn "putting the Android 17 system.img back failed: it is $aside"; return 1; }
    fi
    return "$rc"
}

root_install() {   # __root-install SYSTEM_IMG VENDOR_ZIP VENDOR_CHANNEL SYSTEM_CHANNEL
    local sysimg=$1 vzip=$2 vchan=$3 schan=$4
    [ "$(id -u)" = 0 ] || [ -n "$R" ] || die "internal: __root-install must run as root"
    [ -f "$WCFG" ] || die "$WCFG missing: Waydroid is not initialized (run waydroid-nvidia-setup first)"
    [ -f "$VTOOL" ] || die "$VTOOL missing: waydroid-nvidia is not installed"
    local images; images=$(cfg_get images_path); images=$R${images:-/var/lib/waydroid/images}
    [ -f "$images/system.img" ] || die "$images/system.img missing"
    say "stopping the Waydroid container"
    container_stop
    mkdir -p "$INST/a13" && chmod 755 "$INST"
    local ours="file://${INST#"$R"}/"
    local cur_ota; cur_ota=$(cfg_get system_ota)
    if [ ! -f "$INST/a13/system.img" ]; then
        [[ "$cur_ota" == "$ours"* ]] && die "the current system image is already ours but there is no Android 13 backup in $INST/a13"
        say "keeping your Android 13 system image in $INST/a13 (for ./run.sh restore)"
        cp --sparse=always "$images/system.img" "$INST/a13/system.img.tmp" && mv "$INST/a13/system.img.tmp" "$INST/a13/system.img"
        printf 'system_ota=%s\nsystem_datetime=%s\n' "$cur_ota" "$(cfg_get system_datetime)" > "$INST/a13/system.cfg"
        cp "$WCFG" "$INST/a13/waydroid.cfg"
    fi
    local run; run=$INST/backup-$(date +%Y%m%d-%H%M%S); mkdir -p "$run"
    cp "$WCFG" "$run/waydroid.cfg"
    local prev=""
    if [[ "$cur_ota" == "$ours"* ]]; then prev=$INST/system.img.previous; mv "$images/system.img" "$prev"; fi
    cp "$vzip" "$vchan" "$schan" "$INST/"
    chmod 644 "$INST/$(basename "$vzip")" "$INST/$(basename "$vchan")" "$INST/$(basename "$schan")"
    say "installing the Android TV 17 system image into $images"
    cp --sparse=always "$sysimg" "$images/.system.img.a17-new" && chmod 644 "$images/.system.img.a17-new" &&
        mv "$images/.system.img.a17-new" "$images/system.img" || die "copying system.img failed"
    local sdt; sdt=$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["response"][0]["datetime"])' "$schan")
    cfg_set system_ota "${ours}$(basename "$schan")" system_datetime "$sdt"
    say "installing the vendor image with waydroid-nvidia's installer (it tests it on your GPU: a few minutes)"
    if ! vendor_install "$images" "$INST/$(basename "$vzip")" "$INST/$(basename "$vchan")"; then
        warn "the vendor image was not installed; putting the previous system image and settings back"
        if [ -n "$prev" ]; then mv "$prev" "$images/system.img"; else cp --sparse=always "$INST/a13/system.img" "$images/system.img"; fi
        local so sd; so=$(sed -n 's/^system_ota=//p' "$INST/a13/system.cfg"); sd=$(sed -n 's/^system_datetime=//p' "$INST/a13/system.cfg")
        [ -n "$prev" ] && { so=$(python3 -I -c 'import configparser,sys; c=configparser.ConfigParser(); c.read(sys.argv[1]); print(c["waydroid"]["system_ota"])' "$run/waydroid.cfg")
                             sd=$(python3 -I -c 'import configparser,sys; c=configparser.ConfigParser(); c.read(sys.argv[1]); print(c["waydroid"]["system_datetime"])' "$run/waydroid.cfg"); }
        cfg_set system_ota "$so" system_datetime "$sd"
        systemctl start waydroid-container.service 2>/dev/null || true
        die "vendor image install failed (reason above; gate logs are in /var/lib/waydroid-nvidia/gate-*)"
    fi
    rm -f "$prev"
    printf 'installed=%s\nsystem=%s\nvendor=%s\n' "$(date '+%F %T')" "$(basename "$schan")" "$(basename "$vzip")" > "$INST/installed"
    systemctl enable --now waydroid-container.service 2>/dev/null || true
    ok "installed"
}

root_restore() {
    [ "$(id -u)" = 0 ] || [ -n "$R" ] || die "internal: __root-restore must run as root"
    [ -f "$INST/a13/system.img" ] && [ -f "$INST/a13/system.cfg" ] || die "no Android 13 backup in $INST/a13: nothing to restore"
    local images; images=$(cfg_get images_path); images=$R${images:-/var/lib/waydroid/images}
    say "stopping the Waydroid container"
    container_stop
    say "putting the Android 13 system image back"
    cp --sparse=always "$INST/a13/system.img" "$images/.system.img.a13-new" && mv "$images/.system.img.a13-new" "$images/system.img" ||
        die "copying the Android 13 system image back failed"
    cfg_set system_ota "$(sed -n 's/^system_ota=//p' "$INST/a13/system.cfg")" \
            system_datetime "$(sed -n 's/^system_datetime=//p' "$INST/a13/system.cfg")"
    rm -f "$INST/installed"
    say "reinstalling waydroid-nvidia's own (Android 13) vendor image: waydroid-nvidia-setup"
    command -v waydroid-nvidia-setup >/dev/null || die "waydroid-nvidia-setup not found; the system image is back, run it yourself once it is"
    waydroid-nvidia-setup || die "waydroid-nvidia-setup failed (output above). The Android 13 system image is back in place."
    ok "restored. The Android 13 backup stays in $INST/a13 (delete it once you no longer need it)"
}

step_slim() {   # drop the git history of a tree synced before the kit used --depth=1
    [ -n "${TREE:-}" ] && [ -d "$TREE/.repo/manifests" ] || die "no source tree found (set one with --tree DIR)"
    local depth; depth=$(git -C "$TREE/.repo/manifests" config repo.depth 2>/dev/null)
    if [ "$depth" = 1 ]; then ok "$TREE already syncs without history"; return 0; fi
    say "slim the source tree: download it again without git history"
    echo "Tree: $TREE"
    echo "Measuring the git data (.repo) ..."
    du -sh "$TREE/.repo" 2>/dev/null | sed 's/^/  now: /'
    echo "This deletes the git data in .repo and the checked-out sources. It keeps the build output (out/),"
    echo "the compiler cache (.ccache) and the Google TV image cache (.a17-cache), then syncs the sources again"
    echo "without history: about 40 GB to download, after which .repo is typically 30-45 GB."
    echo "Every source file comes back new, so the next build recompiles most of Android (ccache helps)."
    ask "Delete the history and source checkout and download them again?" n || { echo "nothing changed"; return 0; }
    (
        set -e
        # shellcheck disable=SC1091
        . "$ENGINE/pins.env"
        [ -n "$LINEAGE_REPO_URL" ] && [ -n "$LINEAGE_BRANCH" ]
        cd "$TREE/.repo/manifests" && cd "$TREE"
        [ "$(pwd -P)" = "$(cd "$TREE" && pwd -P)" ] && [ -d .repo/manifests ]
        for e in .* *; do
            case "$e" in .|..|.repo|out|.ccache|.a17-cache) continue ;; esac
            rm -rf -- "$TREE/$e"
        done
        for e in "$TREE"/.repo/* "$TREE"/.repo/.*; do
            case "${e##*/}" in .|..|manifests|manifests.git|manifest.xml|repo|local_manifests) continue ;; esac
            rm -rf -- "$e"
        done
        repo init -u "$LINEAGE_REPO_URL" -b "$LINEAGE_BRANCH" --git-lfs --depth=1
    ) || die "slimming $TREE stopped; run ./run.sh build to sync it again"
    rm -f "$STATE/done.sync" "$STATE/done.build"
    ok "history and checkout removed; .repo is now $(du -sh "$TREE/.repo" 2>/dev/null | cut -f1)"
    echo "Next: ./run.sh build   (downloads the sources again, then builds)"
}

case "$CMD" in
    __root-install) root_install "$@"; exit $? ;;
    __root-restore) root_restore; exit $? ;;
esac

# ------------------------------------------------------------------ user side
[ "$(id -u)" != 0 ] || [ -n "$R" ] || die "run this as your normal user, not root (it asks for sudo when it needs it)"
mkdir -p "$STATE" "$LOGS" "$OUTD" "$WORKD"
LOG=$LOGS/run-$(date +%Y%m%d-%H%M%S)-$CMD.log
exec > >(tee -a "$LOG") 2>&1
ln -sfn "$(basename "$LOG")" "$LOGS/latest.log"

# settings remembered between runs
SETTINGS=$STATE/settings.env
# shellcheck disable=SC1090
[ -f "$SETTINGS" ] && . "$SETTINGS"
[ -n "$TREE_ARG" ] && TREE=$TREE_ARG
[ -n "$JOBS_ARG" ] && JOBS=$JOBS_ARG
save_settings() { printf 'TREE=%q\nJOBS=%q\n' "$TREE" "$JOBS" > "$SETTINGS"; }

free_gb() { local p=$1; while [ ! -d "$p" ]; do p=$(dirname "$p"); done; df -BG --output=avail "$p" | tail -1 | tr -dc 0-9; }

choose_tree() {
    if [ -z "${TREE:-}" ]; then
        local def=$HOME/android/lineage-24.0
        echo "The Android source tree needs about 300 GB (an SSD makes the build much faster)."
        echo "Default: $def ($(free_gb "$def") GB free there)"
        if [ "$YES" = 1 ] || [ ! -r /dev/tty ]; then TREE=$def
        else printf 'Where should it go? [Enter for the default] ' >/dev/tty; read -r TREE </dev/tty || TREE=""; TREE=${TREE:-$def}; fi
    fi
    TREE=$(realpath -m "${TREE/#\~/$HOME}")
    case "$TREE/" in "$KIT/"*) die "the source tree can't go inside this tool's folder ($KIT).
Choose a separate folder, e.g.: ./run.sh --tree $(dirname "$KIT")/lineage-24.0" ;; esac
    [[ "$TREE" != *[[:space:]]* ]] || die "the source tree path can't contain spaces (the Android build breaks on them): $TREE
Choose another with --tree DIR (this tool's own folder may keep its spaces)"
}

check_machine() {
    say "checking this machine"
    [ "$(uname -m)" = x86_64 ] || die "this needs an x86_64 machine"
    [ -f /etc/arch-release ] || warn "not Arch Linux: install the build tools yourself (the list is in engine/build-a17.sh host_tools)"
    [ -f "$BUNDLE/BUILD-RECORD.json" ] || die "waydroid-nvidia is not installed (no $BUNDLE). Install it and run waydroid-nvidia-setup first."
    local mem; mem=$(awk '/MemTotal/{print int($2/1048576+0.5)}' /proc/meminfo)
    local cpus; cpus=$(nproc)
    if [ -z "${JOBS:-}" ]; then JOBS=$(( mem / 2 )); [ "$JOBS" -gt "$cpus" ] && JOBS=$cpus; [ "$JOBS" -lt 1 ] && JOBS=1; fi
    [ "$mem" -ge 16 ] || warn "${mem} GB RAM: the build will be slow and may run out of memory (add swap or zram; 32 GB+ is comfortable)"
    choose_tree
    local fsp=$TREE; while [ ! -d "$fsp" ]; do fsp=$(dirname "$fsp"); done
    case "$(stat -f -c %T "$fsp")" in
        ntfs*|fuseblk|vfat|msdos|exfat|fuse*) die "$TREE is on a $(stat -f -c %T "$fsp") filesystem; the Android build needs a Linux one
(ext4, btrfs, xfs or f2fs: case-sensitive, with symlinks and permissions). Choose another with --tree DIR" ;;
    esac
    # a fresh tree needs ~300 GB; a synced one ~60 GB for its first build; after one finished build the rest is
    # incremental (a changed module or a repack): ~15 GB is plenty
    local need=300; [ -d "$TREE/.repo" ] && need=60; [ -d "$TREE/out/target/product/$PRODUCT_DEVICE" ] && need=15
    local free; free=$(free_gb "$TREE")
    [ "$free" -ge "$need" ] || die "only $free GB free for $TREE, need about $need GB (use --tree to put it on another disk)"
    MIN_FREE=$need   # the engine checks again with the same figure
    [ "$need" = 15 ] && [ "$free" -lt 60 ] && warn "$free GB free: enough to rebuild what changed, not a full rebuild"
    save_settings
    ok "$cpus CPUs, ${mem} GB RAM -> $JOBS build jobs; tree $TREE ($free GB free)"
}

PKGS=(base-devel git git-lfs patchelf python python-mako python-yaml python-packaging meson glslang ninja cmake lz4 rsync zip unzip
      curl e2fsprogs bc cpio gperf flex bison libxslt libxml2 squashfs-tools ccache repo lineageos-devel
      rust-bindgen cbindgen erofs-utils)   # bindgen and cbindgen: Mesa's NVK (nouveau) driver is part Rust; rustc: step_rust
step_deps() {
    say "build tools"
    if [ ! -f /etc/arch-release ] || ! command -v pacman >/dev/null; then
        warn "no pacman: skipping automatic install"; return 0
    fi
    local missing; mapfile -t missing < <(pacman -T "${PKGS[@]}" 2>/dev/null)
    if [ ${#missing[@]} -eq 0 ]; then ok "all installed"; return 0; fi
    pacman -Sl multilib >/dev/null 2>&1 || die "the multilib repository is not enabled (lineageos-devel needs 32-bit libraries).
Uncomment the [multilib] section in /etc/pacman.conf, run sudo pacman -Sy, then run this again."
    local repo_pk=() aur_pk=() p
    for p in "${missing[@]}"; do if pacman -Si "$p" >/dev/null 2>&1; then repo_pk+=("$p"); else aur_pk+=("$p"); fi; done
    echo "Missing: ${repo_pk[*]} ${aur_pk[*]:+(AUR: ${aur_pk[*]})}"
    ask "Install them now?" y || die "build tools missing: ${missing[*]}"
    if [ ${#repo_pk[@]} -gt 0 ]; then sudo pacman -S --needed --noconfirm "${repo_pk[@]}" || die "pacman failed"; fi
    if [ ${#aur_pk[@]} -gt 0 ]; then
        local helper=""; for p in yay paru; do command -v $p >/dev/null && { helper=$p; break; }; done
        [ -n "$helper" ] || die "${aur_pk[*]} come from the AUR and no AUR helper (yay or paru) is installed.
Install yay (https://github.com/Jguer/yay#installation), then run this again."
        $helper -S --needed --noconfirm "${aur_pk[@]}" || die "$helper failed to install ${aur_pk[*]}"
    fi
    mapfile -t missing < <(pacman -T "${PKGS[@]}" 2>/dev/null)
    [ ${#missing[@]} -eq 0 ] || die "still missing: ${missing[*]}"
    ok "installed"
}

RUST_TARGETS=(x86_64-linux-android i686-linux-android)
rust_has_targets() {
    command -v rustc >/dev/null || return 1
    local sr t; sr=$(rustc --print sysroot 2>/dev/null) || return 1
    for t in "${RUST_TARGETS[@]}"; do [ -d "$sr/lib/rustlib/$t/lib" ] || return 1; done
}
step_rust() {   # NVK's Rust code is compiled for Android: needs rustup's Android standard libraries
    say "Rust for Android (Mesa's NVK driver)"
    if rust_has_targets; then ok "rustc $(rustc --version | cut -d' ' -f2) with ${RUST_TARGETS[*]}"; return 0; fi
    if ! command -v rustup >/dev/null; then
        command -v pacman >/dev/null || die "install rustup, then: rustup target add ${RUST_TARGETS[*]}"
        echo "Arch's rust package has no Android standard library; rustup is needed (it replaces the rust package)."
        ask "Install rustup now?" y || die "rustup is needed: sudo pacman -S rustup && rustup target add ${RUST_TARGETS[*]}"
        if pacman -Qq rust >/dev/null 2>&1; then
            # pacman asks whether to remove the conflicting rust package; that question defaults to No
            yes | sudo pacman -S --needed rustup || die "installing rustup failed"
        else
            sudo pacman -S --needed --noconfirm rustup || die "installing rustup failed"
        fi
    fi
    rustup toolchain list 2>/dev/null | grep -q . || rustup default stable || die "rustup default stable failed"
    rustup target add "${RUST_TARGETS[@]}" || die "rustup target add ${RUST_TARGETS[*]} failed"
    hash -r
    rust_has_targets || die "rustc still has no ${RUST_TARGETS[*]} libraries (is another rustc earlier in PATH? $(command -v rustc))"
    ok "rustc $(rustc --version | cut -d' ' -f2) with ${RUST_TARGETS[*]}"
}

git_identity() {   # git am and repo need one; never touch the user's own config
    if git config user.email >/dev/null && git config user.name >/dev/null; then return 0; fi
    printf '[include]\n\tpath = %s/.gitconfig\n[user]\n\tname = waydroid-atv17 builder\n\temail = builder@localhost\n' "$HOME" > "$STATE/gitconfig"
    export GIT_CONFIG_GLOBAL=$STATE/gitconfig
    ok "no git identity set: using a local one for this build only"
}

step_inputs() {
    say "inputs from your installed waydroid-nvidia"
    local rec; rec=$(sha256sum "$BUNDLE/BUILD-RECORD.json" | cut -d' ' -f1)
    local rel; rel=$(python3 -I -c 'import json,sys; r=json.load(open(sys.argv[1])); print(r.get("release") or "git-"+r["commit"][:12])' "$BUNDLE/BUILD-RECORD.json")
    shopt -s nullglob; local zips=("$WN"/vendor/waydroid-nvidia-vendor-x86_64-*.zip); shopt -u nullglob
    [ ${#zips[@]} -eq 1 ] || die "expected one vendor image zip in $WN/vendor, found ${#zips[@]} (reinstall waydroid-nvidia)"
    ANGLE_DIR=$WORKD/angle-${rec:0:16}
    if [ ! -f "$ANGLE_DIR/vendor/lib64/egl/libGLESv2_angle.so" ] || [ ! -f "$ANGLE_DIR/vendor/lib/egl/libGLESv2_angle.so" ]; then
        local t=$WORKD/vimg; rm -rf "$t" "$ANGLE_DIR"; mkdir -p "$t" "$ANGLE_DIR/vendor/lib/egl" "$ANGLE_DIR/vendor/lib64/egl"
        echo "  extracting ANGLE from $(basename "${zips[0]}")"
        unzip -p "${zips[0]}" vendor.img > "$t/vendor.img" || die "cannot read vendor.img from ${zips[0]}"
        local prop; prop=$(debugfs -R "cat /build.prop" "$t/vendor.img" 2>/dev/null | sed -n 's/^ro.vendor.nvidia_prolapse.build_record=//p')
        [ "$prop" = "$rec" ] || die "the installed vendor image ($prop) and release bundle ($rec) differ: reinstall waydroid-nvidia"
        # debugfs takes its command as one string, so it dumps into a temp dir whose path has no spaces
        local l d dt; dt=$(mktemp -d /tmp/a17-angle.XXXXXX)
        for d in lib lib64; do
            for l in $(debugfs -R "ls -p /$d/egl" "$t/vendor.img" 2>/dev/null | awk -F/ '$6 ~ /_angle\.so$/ {print $6}'); do
                debugfs -R "dump /$d/egl/$l $dt/$d-$l" "$t/vendor.img" >/dev/null 2>&1
                [ -s "$dt/$d-$l" ] && mv "$dt/$d-$l" "$ANGLE_DIR/vendor/$d/egl/$l"
            done
        done
        rm -rf "$t" "$dt"
        [ -s "$ANGLE_DIR/vendor/lib64/egl/libGLESv2_angle.so" ] && [ -s "$ANGLE_DIR/vendor/lib/egl/libGLESv2_angle.so" ] ||
            die "no ANGLE libraries found in the installed vendor image"
    fi
    export NATIVE_BUNDLE=$BUNDLE ANGLE_DIR
    printf '%s\n' "$rec" > "$STATE/bundle.sha"
    ok "waydroid-nvidia $rel; ANGLE $(ls "$ANGLE_DIR"/vendor/lib64/egl | tr '\n' ' ')"
}

engine() {
    env TREE="$TREE" JOBS="$JOBS" STAGE_DIR="$OUTD/images" USE_CONTAINER=0 MIN_FREE_GB="${MIN_FREE:-60}" \
        ${GAPPS:+WITH_GAPPS="$GAPPS"} "$ENGINE/build-a17.sh" "$@"
}

step_build() {
    if command -v ccache >/dev/null; then
        CCACHE_EXEC=$(command -v ccache); export USE_CCACHE=1 CCACHE_EXEC CCACHE_DIR=$TREE/.ccache
        mkdir -p "$CCACHE_DIR"; ccache -M 50G >/dev/null 2>&1 || true
    fi
    git_identity
    engine preflight || die "preflight failed"
    if ! done_ sync || [ "$RESYNC" = 1 ]; then
        say "downloading the Android source (100+ GB, the first time takes hours; re-run to resume)"
        engine sync || die "source sync failed (re-run ./run.sh to resume)"
        mark sync
    else
        ok "source already synced (--resync to update it)"
    fi
    engine patches product || die "applying the nvidia changes failed"
    engine lunch || die "lunch failed"
    say "building (several hours the first time; re-running continues where it stopped)"
    engine build || die "the Android build failed. Run ./run.sh report and send the file it makes."
    engine collect || die "collecting the images failed"
    mark build
}

step_package() {
    say "packaging for waydroid-nvidia's installer"
    local po=$TREE/out/target/product/$PRODUCT_DEVICE img=$OUTD/images
    [ -f "$img/vendor.img" ] && [ -f "$img/system.img" ] || die "no built images in $img"
    [ -f "$po/system/build.prop" ] || die "$po/system/build.prop missing"
    rm -f "$OUTD"/waydroid-nvidia-vendor-*.zip "$OUTD"/waydroid-nvidia-vendor-ota-*.json "$OUTD"/system-ota-*.json
    python3 -I - "$img/vendor.img" "$po/system/build.prop" "$OUTD" "file://${INST#"$R"}" "$STATE/bundle.sha" <<'PY' || die "packaging failed"
import hashlib, json, os, subprocess, sys, zipfile
vimg, sysprop, out, base, bundle_sha_file = sys.argv[1:]
def props(text):
    return dict(l.split("=", 1) for l in text.splitlines() if "=" in l and not l.startswith("#"))
vp = props(subprocess.run(["debugfs", "-R", "cat /build.prop", vimg], capture_output=True, check=True).stdout.decode(errors="replace"))
sp = props(open(sysprop, errors="replace").read())
want = open(bundle_sha_file).read().strip()
if vp.get("ro.vendor.nvidia_prolapse.build_record") != want:
    sys.exit(f"vendor.img carries build_record {vp.get('ro.vendor.nvidia_prolapse.build_record')}, the installed bundle is {want}")
def sha(p):
    h = hashlib.sha256()
    with open(p, "rb") as f:
        for b in iter(lambda: f.read(1 << 20), b""): h.update(b)
    return h.hexdigest()
vstamp, sstamp = int(vp["ro.vendor.build.date.utc"]), int(sp["ro.build.date.utc"])
name = f"waydroid-nvidia-vendor-x86_64-a17tv-{vstamp}.zip"
zpath = os.path.join(out, name)
info = zipfile.ZipInfo("vendor.img", date_time=(1980, 1, 1, 0, 0, 0)); info.compress_type = zipfile.ZIP_STORED
info.external_attr = 0o644 << 16
with zipfile.ZipFile(zpath, "w", allowZip64=True) as z, open(vimg, "rb") as src, z.open(info, "w", force_zip64=True) as dst:
    while chunk := src.read(16 << 20): dst.write(chunk)
v = {"datetime": vstamp, "filename": name, "id": sha(zpath), "romtype": "MAINLINE", "size": os.path.getsize(zpath),
     "url": f"{base}/{name}", "version": "24.0"}
json.dump({"response": [v]}, open(os.path.join(out, f"waydroid-nvidia-vendor-ota-a17tv-{vstamp}.json"), "w"), indent=2)
s = {"datetime": sstamp, "filename": "system-a17tv.zip", "id": "0" * 64, "romtype": "MAINLINE", "size": 0,
     "url": f"{base}/system-a17tv.zip", "version": "24.0"}
json.dump({"response": [s]}, open(os.path.join(out, f"system-ota-a17tv-{sstamp}.json"), "w"), indent=2)
print(f"  {name}  ({vp.get('ro.vendor.nvidia_prolapse.version')}, vendor {vstamp}, system {sstamp})")
PY
    mark package
    ok "ready in $OUTD"
}

step_install() {
    shopt -s nullglob
    local vz=("$OUTD"/waydroid-nvidia-vendor-x86_64-a17tv-*.zip) vc=("$OUTD"/waydroid-nvidia-vendor-ota-a17tv-*.json) sc=("$OUTD"/system-ota-a17tv-*.json)
    shopt -u nullglob
    [ ${#vz[@]} -eq 1 ] && [ ${#vc[@]} -eq 1 ] && [ ${#sc[@]} -eq 1 ] && [ -f "$OUTD/images/system.img" ] ||
        die "nothing built to install yet (run ./run.sh build)"
    [ "$(cat "$STATE/bundle.sha" 2>/dev/null)" = "$(sha256sum "$BUNDLE/BUILD-RECORD.json" | cut -d' ' -f1)" ] ||
        die "waydroid-nvidia was updated since this build; run ./run.sh build again (it rebuilds only what changed)"
    [ -f "$WCFG" ] || die "Waydroid is not initialized; run waydroid-nvidia-setup once first"
    cat <<EOF

${c_b}Install Android TV 17 into Waydroid${c_0}
 - Your current Android 13 system image is kept (once, the first time) for ./run.sh restore.
 - The vendor image goes in through waydroid-nvidia's own installer, which tests it on your GPU first and
   puts everything back if that fails.
 - Android 17 TV can't use Android 13's app data, so your current Waydroid apps and data are moved aside
   (not deleted) and come back with ./run.sh restore.
EOF
    ask "Go ahead?" n || { echo "Not installed. Run ./run.sh install when you want to."; return 0; }
    if command -v pacman >/dev/null && [ -n "$(pacman -T erofs-utils 2>/dev/null)" ]; then   # the A17 system.img is erofs
        say "installing erofs-utils (needed to read the Android 17 system image)"
        sudo pacman -S --needed --noconfirm erofs-utils || die "could not install erofs-utils"
    fi
    waydroid session stop >/dev/null 2>&1 || true
    if [ -d "$WDATA" ] && [ ! -e "$WDATA.a13-backup" ] && [ ! -f "$STATE/data.a17" ]; then
        mv "$WDATA" "$WDATA.a13-backup" || die "could not move $WDATA aside"
        ok "Android 13 data moved to $WDATA.a13-backup"
    fi
    touch "$STATE/data.a17"
    $SUDO bash "$KIT/run.sh" __root-install "$OUTD/images/system.img" "${vz[0]}" "${vc[0]}" "${sc[0]}" || {
        if [ -d "$WDATA.a13-backup" ] && [ ! -d "$WDATA" ]; then mv "$WDATA.a13-backup" "$WDATA"; rm -f "$STATE/data.a17"; fi
        die "install failed; Waydroid is back as it was (see above)"; }
    mark install
    cat <<EOF

${c_g}Installed.${c_0} Start it with:
    waydroid session start &
    waydroid show-full-ui
If it doesn't come up, run ./run.sh report and send the file it makes.
Back to Android 13 at any time: ./run.sh restore
EOF
}

step_restore() {
    [ -f "$INST/a13/system.img" ] || die "no Android 13 backup in $INST/a13 (nothing was installed by this tool)"
    ask "Restore your Android 13 waydroid-nvidia setup (system image, vendor image and apps/data)?" n || return 0
    waydroid session stop >/dev/null 2>&1 || true
    $SUDO bash "$KIT/run.sh" __root-restore || die "restore failed (see above)"
    if [ -d "$WDATA.a13-backup" ]; then
        [ -d "$WDATA" ] && mv "$WDATA" "$WDATA.a17-$(date +%Y%m%d-%H%M%S)"
        mv "$WDATA.a13-backup" "$WDATA" && ok "Android 13 apps and data back"
    fi
    rm -f "$STATE/data.a17" "$STATE/done.install"
    ok "restored"
}

step_report() {
    local f last="" l
    f=$OUTD/report-$(date +%Y%m%d-%H%M%S).txt
    for l in "$LOGS"/run-*.log; do
        case $l in *-report.log|*-status.log) continue ;; esac
        [ -f "$l" ] && { [ -z "$last" ] || [ "$l" -nt "$last" ]; } && last=$l
    done
    # ask for the sudo password here, in the foreground: under `timeout` sudo can't turn off echo, so a
    # prompt inside the block below would show the password as it is typed
    if [ -f "$INST/installed" ] && command -v waydroid >/dev/null && [ -n "$SUDO" ]; then
        $SUDO -v || die "the report needs sudo to read Android's log"
    fi
    {
        echo "== waydroid-atv17-nvidia report $(date '+%F %T')"
        echo "kit: $(cat "$KIT/VERSION" 2>/dev/null)  kernel: $(uname -r)  nvidia: $(cat /sys/module/nvidia/version 2>/dev/null)"
        echo "steps done: $(cd "$STATE" 2>/dev/null && ls done.* 2>/dev/null | sed 's/done\.//' | tr '\n' ' ')"
        if [ -n "$last" ]; then
            echo; echo "== errors in $(basename "$last")"
            grep -n -iE -B3 -A12 '(^|[^a-z])error[: ]|FAILED:|fatal:|die |ERROR' "$last" | tail -400
            echo; echo "== last 60 lines"; tail -60 "$last"
        fi
        if [ -n "${TREE:-}" ] && [ -d "$TREE/out/target/product/$PRODUCT_DEVICE/vendor" ]; then
            echo; echo "== vendor library check"
            python3 -I "$ENGINE/tools/vendor-deps.py" "$TREE/out/target/product/$PRODUCT_DEVICE"
        fi
        if [ -f "$INST/installed" ] && command -v waydroid >/dev/null; then
            echo; echo "== crash log (Java exceptions and native crashes)"
            timeout --foreground 60 $SUDO -n waydroid shell -- logcat -b crash -d 2>/dev/null | grep -v '^.\{30\}F DEBUG   :       #[1-9][0-9]' | head -150
            echo; echo "== package scan failures"
            timeout --foreground 60 $SUDO -n waydroid shell -- logcat -d 2>/dev/null | grep -E 'PackageManager: Failed to (scan|parse)' | sort -u -k6 | head -40
            echo; echo "== why things fail to load"
            timeout --foreground 60 $SUDO -n waydroid shell -- logcat -b all -d 2>/dev/null |
                grep -iE 'dlopen|cannot locate|not found|Abort message|linker|libEGL|load_driver|namespace' | sort -u -k5 | tail -80
            echo; echo "== waydroid_base.prop (host) and what Android loaded"
            $SUDO -n cat /var/lib/waydroid/waydroid_base.prop 2>&1
            echo "-- /vendor/waydroid.prop inside Android:"
            timeout --foreground 30 $SUDO -n waydroid shell -- cat /vendor/waydroid.prop 2>&1 | head -60
            echo "-- gralloc triggers in init scripts:"
            timeout --foreground 30 $SUDO -n waydroid shell -- sh -c 'grep -rn "gralloc\|allocator" /system/etc/init /vendor/etc/init /system/etc/init/hw 2>/dev/null | head -30' 2>&1
            echo; echo "== vendor EGL/Vulkan drivers and properties"
            timeout --foreground 30 $SUDO -n waydroid shell -- sh -c 'ls -l /vendor/lib64/egl /vendor/lib64/hw; getprop | grep -iE "egl|vulkan|gralloc|angle|nvidia"' 2>&1
            echo; echo "== waydroid status"; waydroid status 2>&1
            echo; echo "== logcat (filtered)"
            timeout --foreground 60 $SUDO -n waydroid shell -- logcat -b all -d 2>/dev/null |
                grep -iE 'hwcomposer|composer|surfaceflinger|waydroid|gralloc|minigbm|nvidia|angle|vulkan|FATAL|crash|Abort message' | grep -v 'F DEBUG   :       #' | tail -300
        fi
    } > "$f" 2>&1
    ok "report: $f  (send this file)"
}

step_status() {
    echo "tree: ${TREE:-not chosen yet}   jobs: ${JOBS:-auto}"
    local s; for s in sync build package install; do
        if done_ "$s"; then echo "  ${c_g}done${c_0}  $s ($(cat "$STATE/done.$s"))"; else echo "  ----  $s"; fi
    done
    [ -f "$INST/installed" ] && echo "installed into Waydroid: $(tr '\n' ' ' < "$INST/installed")"
    [ -f "$INST/a13/system.img" ] && echo "Android 13 backup: $INST/a13"
    ls -1 "$OUTD" 2>/dev/null | sed 's/^/  output: /'
}

case "$CMD" in
    status) step_status ;;
    slim) step_slim ;;
    report) step_report ;;
    restore) step_restore ;;
    install) [ -f "$BUNDLE/BUILD-RECORD.json" ] || die "waydroid-nvidia is not installed"; step_install ;;
    build) check_machine; step_deps; step_rust; step_inputs; step_build; step_package ;;
    all)
        check_machine; step_deps; step_rust; step_inputs; step_build; step_package
        echo; step_install ;;
esac
