# Keeping up with WayDroid-ATV and waydroid-nvidia

## Updating the sources

```sh
./run.sh build --resync && ./run.sh install
```

`--resync` updates LineageOS and WayDroid-ATV's trees. The kit's patches are applied with `git am -3` and recognised as
already applied by their commit subject, so a re-run on an existing tree is safe. If one no longer applies, the build
stops and names it.

After a **waydroid-nvidia** update, run `./run.sh` again: the vendor image must carry the exact driver bundle of the
installed package, and the Codec2 service is rebuilt from the driver commit that bundle records.

## The patches

Every change to the Android sources is a patch in `engine/patches/<project path>/`, applied in order to the synced
WayDroid-ATV or LineageOS project with `git am -3`. There are no forks to keep in step.

| Project | Branch it applies to | Patches |
|---|---|---|
| `hardware/waydroid` | WayDroid-ATV `lineage-23.0` | 7: the waydroid-nvidia hwcomposer and the fixes on it |
| `external/minigbm` | WayDroid-ATV `lineage-24.0` | 6: the gbm_mesa ports |
| `device/waydroid/waydroid` | WayDroid-ATV `lineage-24.0` | 2: seccomp, key layout |
| `frameworks/base`, `system/core` | WayDroid-ATV `lineage-24.0` | 2, 1 |
| `hardware/interfaces` | WayDroid-ATV `lineage-24.0` | 1 |
| `vendor/waydroid/init` | WayDroid-ATV `main` | 4 |
| `external/mesa3d` | WayDroid-ATV `lineage-18.1` (its Mesa branch) | 1 |
| `packages/apps/SetupWizard` | LineageOS `lineage-24.0` | 1 |
| `packages/apps/Catapult` | LineageOS `lineage-24.0` | 1 |

To check them against WayDroid-ATV's current branches without an Android tree:

```sh
engine/tools/check-patches.sh /tmp/check-work
```

When one stops applying, fix it in a clone of that project and export the series again:

```sh
git clone -b lineage-24.0 https://github.com/WayDroid-ATV/android_external_minigbm && cd android_external_minigbm
git am -3 /path/to/kit/engine/patches/external/minigbm/*.patch     # resolve, git am --continue
rm /path/to/kit/engine/patches/external/minigbm/*.patch
git format-patch -o /path/to/kit/engine/patches/external/minigbm origin/lineage-24.0..HEAD
```

To add a change, commit it in the tree and export it with `git format-patch` into the matching directory, numbered
after the existing ones. Give a changed patch a new subject rather than editing an applied one: a tree that already
carries the old commit skips a patch by its subject.

Watch WayDroid-ATV's manifest too: if `manifests-37/02-waydroid.xml` moves `hardware/waydroid` to a newer branch (for
example `lineage-24.0`), `hardware/waydroid` patch 0001 has to be redone on it. That patch replaces the whole
`hwcomposer/` folder, so any WayDroid-ATV change under `hwcomposer/` conflicts with it: decide per ATV commit whether
the nvidia hwcomposer needs the same fix (patches 0002-0005 are the ones carried over so far).

A tree built by a kit version that used Howarddj's forks is switched over automatically on the next build: the forks
manifest is removed and the three projects are re-synced from WayDroid-ATV before the patches are applied.

## Google TV apps

The emulator image is pinned in `engine/build-a17.sh` (`GTV_IMG_URL`, `GTV_IMG_SHA1`, `GTV_IMG_SIZE`, and the app list
`GTV_APPS_LIST`). Newer images are listed in Google's repository index
`https://dl.google.com/android/repository/sys-img/google-tv/sys-img2-3.xml` (x86_64 entries); update all three values
together.
