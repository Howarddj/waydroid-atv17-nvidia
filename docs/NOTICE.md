# Notice

This kit adapts files from third-party projects. Licences stay with the originals.

- `engine/product/vendor/nvidia-prolapse/`, `engine/product/device/nvidia-prolapse/` (adapted) and the `product` stage
  of `engine/build-a17.sh` are derived from [Shiro836/waydroid-nvidia](https://github.com/Shiro836/waydroid-nvidia)
  `vendor-image/`. That repository's licence is per directory; check it before redistributing.
- `engine/patches/` inherit their projects' licences: hardware/waydroid and the AOSP / LineageOS projects Apache-2.0,
  minigbm BSD-3-Clause, Waydroid GPL-3.0. The minigbm and hwcomposer changes are ports of waydroid-nvidia's patches.
- `engine/overlays/external/wayland-protocols` are files from wayland-protocols (MIT, see `COPYRIGHT-wayland-protocols` there).
- The build fetches LineageOS, WayDroid-ATV, waydroid-nvidia's driver sources and Google's Google TV emulator image
  at build time; nothing from them is included here.
- No NVIDIA or Google binaries are included.
