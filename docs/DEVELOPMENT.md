# How it is put together

This kit combines two projects that had never met:

- **WayDroid-ATV** builds Android TV Waydroid images. Its Android 17 branches (`lineage-24.0`, manifest set
  `manifests-37`) provide the TV product `lineage_waydroid_tv_x86_64`, the TV GApps (`vendor/gapps_tv`) and its own forks
  of the Waydroid trees.
- **waydroid-nvidia** runs Waydroid on the proprietary NVIDIA kernel driver. Its nvidia-prolapse mode ships a vendor image
  for Android 13 with all NVIDIA pieces as vendor modules: NVK with a Rust RM backend (Vulkan), its own GLES driver `nvrm`
  (plus ANGLE), a minigbm `gbm_mesa` gralloc with a wrapper, its own hwcomposer, and a Codec2 NVDEC decoder service.

The result is an Android TV 17 system image from WayDroid-ATV's sources plus a vendor image carrying the nvidia-prolapse
stack, built from the same tree so the two match.

## Layout of a build

| Piece | Where it comes from |
|---|---|
| LineageOS 24.0 + WayDroid-ATV `manifests-37` | `repo sync` (`engine/pins.env`) |
| Waydroid base patches for SDK 37 | WayDroid-ATV `android_vendor_waydroid`, applied by `apply-waydroid-patches` |
| The kit's changes | `engine/patches/<project path>/*.patch`, applied with `git am -3` to the synced trees |
| Product `lineage_nvidia_waydroid_tv_x86_64` | `engine/product/device/nvidia-prolapse` (inherits WayDroid-ATV's TV product) |
| nvidia-prolapse vendor modules | `engine/product/vendor/nvidia-prolapse` |
| Driver bundle, ANGLE | the installed waydroid-nvidia package (`/usr/lib/waydroid-nvidia/native/release`) |
| Google TV apps (x86_64) | Google's Google TV emulator system image, extracted at build time |

`run.sh` drives everything and `engine/build-a17.sh` does the build stages: `preflight`, `sync`, `patches`,
`product`, `lunch`, `build`, `collect`. The build runs on the host (Arch packages, no container).

## The vendor image

### Product layer (`engine/product/vendor/nvidia-prolapse`)

Derived from waydroid-nvidia's `vendor-image/`. `prolapse.mk` adds the modules and `Android.mk` / `Android.bp`
declare them:

- **Driver bundle prebuilts.** The bundle's payload is installed byte-identical, because waydroid-nvidia's installer
  checks every file against the package's `BUILD-RECORD.json`. The `product` stage verifies the sha256 of every file
  first and writes `ro.vendor.nvidia_prolapse.version` and `ro.vendor.nvidia_prolapse.build_record` (`identity.mk`).
- **ANGLE in `/system`.** Android 17's libEGL loads ANGLE from `/system/lib64`, not from `/vendor/lib64/egl`, so the
  three ANGLE libraries are also installed as system modules (`nvprolapse_system_lib*_angle`, overriding
  `lib*_angle`).
- **Codec2 NVDEC service, rebuilt for Android 17.** The bundle's `android.hardware.media.c2@1.2-service-nvprolapse`
  is built against Android 13's `libcodec2_hidl` and does not run on 17. The `product` stage fetches the driver
  repository at the commit the bundle records, builds its Rust `codec2` core as an x86_64 Android staticlib (with the
  toolchain pinned by the driver's `rust-toolchain.toml`), and copies in the C++ service sources. `Android.bp` then
  builds `android.hardware.media.c2@1.2-service-nvprolapse-a17` against the tree's `libcodec2-hidl-defaults`, with its
  own init script. It links `libnv_bionic_native.so` from the bundle; that file has no `DT_SONAME`, so it links against a
  copy given one with `patchelf` (the installed file stays byte-identical). The decoders register with rank 16.
- **Google TV apps** (see below).

### minigbm (`external/minigbm`, on WayDroid-ATV `lineage-24.0`)

Android 17's `gbm_mesa_internals.cpp` was restructured (a fixed `supported_formats` list, `unmask64()`, lazy wrapper
import, LINEAR for hardware codec buffers on x86), so waydroid-nvidia's seven Android 13 patches were re-done as six:

1. CPU usage does not force LINEAR on GPU render targets.
2. The lock's access flags are passed to the wrapper.
3. FP16 and 1010102 render targets when the wrapper supports them.
4. P010 plus a GPU-writable NV12/P010 layout for decoder output (256-byte stride, wrapper layout ABI).
5. Map and import into the wrapper whatever the allocation usage (Android 17 already imports lazily).
6. CPU-cached memory for buffers the CPU reads often (wrapper alloc-flags ABI).

The Android 13 YV12-for-decoders patch is not needed: Android 17 already accepts YVU420 and sizes the carrier itself.

### hwcomposer (`hardware/waydroid`, on WayDroid-ATV `lineage-23.0`)

WayDroid-ATV's A17 manifest takes `hardware/waydroid` from its `lineage-23.0` branch. That hwcomposer has diverged far
from the upstream one waydroid-nvidia patches, so patch 0001 replaces `hwcomposer/` with waydroid-nvidia's (upstream
Waydroid `lineage-20` plus its 23 patches: dmabuf feedback and modifiers, prime copy to the compositor's GPU,
presentation timing, resize handling and so on) and keeps ATV's `interfaces/`:

| Patch | |
|---|---|
| 0001 | use the waydroid-nvidia hwcomposer |
| 0002 | BGRA8888 is treated as RGBA8888 for wl_shm (from ATV) |
| 0003 | no framebuffer target without a handle; reset single-window indices per frame (from ATV) |
| 0004 | layer metadata looked up by position, not z-order (from ATV) |
| 0005 | buffer creation failures handled (from ATV) |
| 0006 | the 64-bit gralloc usage is printed as such |
| 0007 | serves `vendor.waydroid.window@1.3`: Android 17's WayDroidService and the device manifests ask for 1.3. Its task events (multi-window task tracking) are accepted and ignored |

`engine/overlays/external/wayland-protocols` supplies the Wayland protocol XMLs this hwcomposer needs where the tree's
copies are older (copied only when the tree declares a lower interface version).

### Device tree (`device/waydroid/waydroid`, on WayDroid-ATV `lineage-24.0`)

- **seccomp**: the media codec processes may make the syscalls NVK and the Rust RM backend use when they lock a
  gralloc buffer (`eventfd2`, `poll`, `ppoll`, `getdents64`, `statx`, ...).
- **Keyboard layout**: Waydroid's keyboard reaches Android as the device `wayland_keyboard` (vendor 0001, product 0001),
  so Android looks for a layout by that name and never loads WayDroid-ATV's `Generic_ATV.kl`.
  `configs/wayland_keyboard.kl` is Android 17's `Generic.kl` with Esc as BACK (TV apps often consume Escape, and
  `Generic.kcm` only falls back to BACK when they don't) and F1 as HOME.

### Other vendor-side patches

- `hardware/interfaces`: a primary display reconnect is safe in the composer 2.1 HAL.
- `external/mesa3d`: Rust's `liblog` binding finds the vendor `liblog` (NVK's Rust code is built in-tree for Android).

## The system image

### Boot and GPU (`vendor/waydroid/init`)

WayDroid-ATV's `waydroid-init` maps an NVIDIA kernel driver to software rendering. The patches make it use the GPU
when the vendor image says it is nvidia-prolapse (`ro.vendor.nvidia_prolapse.version` is set):

- `ro.hardware.egl` = `nvrm` (from the host's waydroid-nvidia settings, else `angle`), `ro.hardware.vulkan=nvidia`,
  `ro.hardware.gralloc=minigbm_gbm_mesa` (Android 17's mapper only loads minigbm's mapper for that name).
- `debug.hwui.renderer=skiagl`: Android 17's HWUI on Vulkan requires more queues than NVK exposes.
- FFmpeg stays in software and behind the NVIDIA decoders: `media.sf.hwaccel=0`,
  `debug.ffmpeg-codec2.hwaccel.drm=0` and `debug.ffmpeg-codec2.rank.video=512`. FFmpeg's VA-API path would open the
  GPU from inside the FFmpeg Codec2 service, whose seccomp policy kills it; with rank 512 players pick
  `c2.nvprolapse.*` (rank 16) first.

Values already set in the host's `waydroid.cfg` `[properties]` take precedence over all of these.

### Framework and apps

| Patch | Why |
|---|---|
| `frameworks/base` 0001 | Android 15+ rejects multi-arch apps whose native libraries don't cover every ABI the device supports. Bundled system apps (the x86-only GMS Core in gapps_tv) are exempt again |
| `frameworks/base` 0002 | `UsbService.getCurrentFunctions` reports no functions when there is no USB device port, instead of throwing; TV Settings' Developer options read it when they open |
| `packages/apps/SetupWizard` 0001 | on Android TV without GMS, LineageOS SetupWizard loops on a Google intent; it now marks setup complete and finishes |
| `packages/apps/Catapult` 0001 | each LineageOS TV launcher card inflates a clickable layout into itself, which took every touch, so the card's click listeners never ran: a mouse could not open anything on the home screen |
| `system/core` 0001 | Waydroid's container hostname `waydroid` resolves to loopback; apps that look up their host name (Kodi) crash otherwise |

### Google TV apps

`vendor/gapps_tv` ships Google TV Home (`TVLauncherX`), its screensaver (`TVDreamX`) and the TV keyboard as 32-bit
ARM only, and this image's ARM translation is arm64 only. With GApps on, the `product` stage downloads Google's
Google TV emulator system image for x86_64 (`x86_64-36_r04.zip`, sha1-checked, cached in `<tree>/.a17-cache/gtv`).
`engine/tools/gtv-extract.py` streams the `product` and `system_ext` partitions out of its dynamic-partition disk image
without unpacking the 8 GB image, and the build installs these as override modules (`gtv_*`, `overrides:` the
gapps_tv modules of the same name):

| App | Build |
|---|---|
| Google TV Home | x86_64 |
| TV keyboard (`LatinIMEGoogleTvPrebuilt`) | x86_64 |
| Google Play services (`PrebuiltGmsCorePano`) | x86_64 + x86 |
| Play Store (`Tubesky`) | x86_64 |
| Google Services Framework | matching build |
| Screensaver (`TVDreamXPrebuilt`) | arm64 (runs through translation) |

The emulator's privileged-permission and default-permission files for them are installed under their own names
(`gtv-*.xml`). `vendor/gapps_tv` itself is not touched. Google TV setup, the Google app (voice search), the remote
service and TV recommendations come from gapps_tv's arm64 builds.

Google TV Home is installed off: WayDroid-ATV's `gapps.rc` enables it and disables the LineageOS launcher only when
`ro.waydroid.google_tv_mode=1`.

## Installing (`run.sh install`)

The vendor image goes through waydroid-nvidia's own installer (`vendor_image.py`), whose release gate runs GPU tests
using the system image's own linker and libraries. The gate reads the system image with `debugfs` and expects
Android 13's layout. `engine/tools/gate-shim.py` builds a stand-in ext4 image for the gate from the Android 17 image:
`/system/lib{,64}` (extracted from erofs), the runtime APEX unpacked flat, and the VNDK libraries from the vendor image.
The real system image is put back right after the gate. The kit's own update channels point at local OTA files.

`run.sh report` collects build errors, a vendor library check (`engine/tools/vendor-deps.py`: NEEDED libraries of
vendor ELFs that are neither in `/vendor` nor LLNDK), the crash buffer, package scan failures and filtered logcat.

## Builds after the first

- The source tree is synced without git history (`repo init --depth=1`); `./run.sh slim` converts a tree synced
  before that. Nothing in the build or the patches needs the history.
- Sources are re-synced only with `--resync`; the kit's patches are checked on every run and applied where missing.
- `m installclean` runs when the GApps setting or the Google TV app set changes, so no old APKs stay in `out/`.
- An incremental build needs about 15 GB free; the first one about 300 GB.
- `engine/tools/check-patches.sh` re-checks, without an Android tree, that the kit's patches still apply to
  WayDroid-ATV's current branches.

## Tested on

Lenovo LOQ 15APH8 (Ryzen 7 7840HS, RTX 4060 Laptop GPU), Arch Linux, kernel 7.3 zen, NVIDIA open kernel module
620.85.02, waydroid-nvidia v0.4.0, GNOME on Wayland. The waydroid-nvidia release gate passes 22 cases plus media
(64-bit and 32-bit GLES/Vulkan/interop/ANB/ASTC/ETC2/YUV).
