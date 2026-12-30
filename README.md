# Android TV 17 for waydroid-nvidia

Builds Android TV 17 (LineageOS 24.0, from [WayDroid-ATV](https://github.com/WayDroid-ATV)) Waydroid images for
[waydroid-nvidia](https://github.com/Shiro836/waydroid-nvidia)'s nvidia-prolapse mode, and installs them, with one
command. Android draws and decodes video on the NVIDIA GPU through the proprietary kernel driver.

**Status: working.** Built and in daily use on Arch Linux with an RTX 4060 Laptop GPU (kernel module 620.85.02,
waydroid-nvidia v0.4.0): boots to the TV launcher, GLES on the NVIDIA GPU, hardware decode of AV1, H.264, HEVC and VP9,
Google apps and Play Store, Kodi and SmartTube playing video. See [Known limits](#known-limits).

## What works

- Android TV 17 boots straight to the home screen: setup completes on its own, with or without Google apps.
- Graphics: GLES through nvidia-prolapse's own driver (`nvrm`), Vulkan through NVK, gralloc through minigbm `gbm_mesa`.
  The UI renders with HWUI on GLES.
- Video: hardware decode by the nvidia-prolapse Codec2 service (`c2.nvprolapse.{av1,avc,hevc,vp9}.decoder`), rebuilt
  for Android 17. FFmpeg's decoders stay as the software fallback.
- Google apps: x86_64 builds of Google TV Home, the TV keyboard, Play services and Play Store, taken from Google's
  Google TV emulator image. Google TV setup and voice search run through arm64 translation.
- Storage, Developer options, the file picker, Cast, and apps that look up the host name (Kodi).
- Keyboard: Esc is Back in every app, F1 is Home.

## Before you start

- Arch Linux, x86_64, with waydroid-nvidia installed and working in its normal (Android 13) nvidia-prolapse mode.
- About 300 GB free on one disk (SSD strongly recommended), 16 GB RAM minimum (32 GB+ comfortable, add swap or zram
  below that).
- The `[multilib]` repository enabled in `/etc/pacman.conf`, and `yay` or `paru` (for the AUR package
  `lineageos-devel`).
- Time: the first source download is 100+ GB and the first build takes several hours. Later builds are incremental.

## Use

```sh
git clone https://github.com/Howarddj/waydroid-atv17-nvidia && cd waydroid-atv17-nvidia
./run.sh
```

It asks where to put the source tree, installs missing build tools (asks first), takes the NVIDIA driver bundle and
ANGLE from your installed waydroid-nvidia, downloads and patches the sources, builds on the host, packages, and asks
before installing into Waydroid. Run it in `tmux` or `screen` so closing the terminal doesn't stop it. If it stops,
run `./run.sh` again and it continues.

| Command | |
|---|---|
| `./run.sh` | everything |
| `./run.sh build` | everything except installing |
| `./run.sh install` | install the built images (asks first) |
| `./run.sh restore` | back to your Android 13 setup: system image, vendor image, apps and data |
| `./run.sh report` | one file with build errors and a filtered Android log, to send for help |
| `./run.sh status` | what's done |
| `./run.sh slim` | re-download a source tree that was synced with full git history, without it (keeps `out/`; asks first) |

Options: `--yes`, `--tree DIR`, `--jobs N`, `--resync` (update the sources), `--no-gapps`.
`GTV_APPS=0 ./run.sh build` keeps vendor/gapps_tv's own Google TV apps instead of the emulator-image ones.

Start it afterwards with `waydroid session start &` and `waydroid show-full-ui`.

## What install changes

- Your Android 13 system image and Waydroid settings are kept in `/var/lib/waydroid-atv17-nvidia/a13` (first time only),
  and your Android 13 apps and data are moved to `~/.local/share/waydroid/data.a13-backup`.
- The vendor image goes in through waydroid-nvidia's own installer, which tests it on your GPU (its release gate) and
  undoes everything if that fails. If it fails, this tool also puts the Android 13 system image and your data back.
- Both update channels point at local files, so `waydroid upgrade` won't replace the Android 17 images.

**After a waydroid-nvidia update**, run `./run.sh` again: the vendor image has to carry the exact driver bundle you
have installed. Only the changed parts are rebuilt. Running `waydroid-nvidia-setup` yourself puts its Android 13
vendor image back, which doesn't match the Android 17 system: use `./run.sh install` (or `./run.sh restore`).

## Known limits

- **Suspend**: after the laptop resumes, Android stays black; restart the session (`waydroid session stop`,
  `sudo waydroid container restart`). The driver has no resume handling yet.
- **Multi-window mode** is not supported: this hwcomposer accepts the framework's task events but does not track
  tasks. Full-screen Android TV (`show-full-ui`) is the intended mode.
- **32-bit ARM apps** cannot run: Android 17's ARM translation here is arm64 only. Install an x86, x86_64 or arm64
  build of an app (for example SmartTube's `x86` APK, not its in-app updater's `armeabi-v7a` one).
- Google TV Home is installed but off; WayDroid-ATV turns it on with `ro.waydroid.google_tv_mode = 1` in
  `waydroid.cfg` `[properties]` (which also fixes the display at 1920x1080). Any other launcher works too.

## Inside

- `run.sh` - the tool. `engine/build-a17.sh` - the build it drives. `engine/patches/` - source changes, one directory per
  tree project. `engine/product/` - the product layer (device and vendor). `engine/tools/` - helpers.
- [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md) - how it is put together and why each change is there.
- [docs/UPDATING.md](docs/UPDATING.md) - keeping the patches on top of WayDroid-ATV, and sending fixes upstream.
- [docs/UPSTREAM.md](docs/UPSTREAM.md) - the fixes worth sending to WayDroid-ATV and LineageOS.
- [docs/NOTICE.md](docs/NOTICE.md) - third-party sources and licences.
- Logs go to `logs/`, built images and packages to `output/`.
