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

## The forks

Three projects come from forks whose branches carry the kit's changes as commits:

| Fork | Branch | Based on (WayDroid-ATV) | Kit copy |
|---|---|---|---|
| Howarddj/android_hardware_waydroid | `lineage-23.0-nvidia` | `lineage-23.0` | `engine/patches/hardware/waydroid` |
| Howarddj/android_external_minigbm | `lineage-24.0-nvidia` | `lineage-24.0` | `engine/patches/external/minigbm` |
| Howarddj/android_device_waydroid_waydroid | `lineage-24.0-nvidia` | `lineage-24.0` | `engine/patches/device/waydroid/waydroid` |

When WayDroid-ATV moves (GitHub shows "This branch is N commits behind"), rebase the fork:

```sh
git clone -b lineage-24.0-nvidia https://github.com/Howarddj/android_external_minigbm
cd android_external_minigbm
git remote add atv https://github.com/WayDroid-ATV/android_external_minigbm
git fetch atv lineage-24.0
git rebase atv/lineage-24.0          # fix conflicts, git rebase --continue
git push --force-with-lease origin lineage-24.0-nvidia
```

Same for the other two (hardware: `lineage-23.0`). Then refresh the kit copy so `USE_FORKS=0` and
`engine/tools/check-patches.sh` match (delete the old patch files first):

```sh
git format-patch -o /path/to/kit/engine/patches/external/minigbm atv/lineage-24.0..HEAD
```

Watch WayDroid-ATV's manifest too: if `manifests-37/02-waydroid.xml` moves `hardware/waydroid` to a newer branch (for
example `lineage-24.0`), rebase the hardware fork onto it and update `engine/manifests/90-nvidia-forks.xml`.

In `hardware/waydroid`, commit 0001 replaces the whole `hwcomposer/` folder, so any WayDroid-ATV change under
`hwcomposer/` conflicts with it. Decide per ATV commit whether the nvidia hwcomposer needs the same fix (commits
0002-0005 are the ones carried over so far).

## Patches outside the forks

`engine/patches/<project path>/` for `external/mesa3d`, `frameworks/base`, `hardware/interfaces`,
`packages/apps/SetupWizard`, `system/core` and `vendor/waydroid/init` are applied to WayDroid-ATV's or LineageOS's
trees directly. To add or change one, make the commit in the tree and export it with `git format-patch` into the
matching directory, numbered after the existing ones. Give a changed patch a new number and subject rather than editing
an applied one: trees that already carry the old commit skip a patch by its subject.

## Google TV apps

The emulator image is pinned in `engine/build-a17.sh` (`GTV_IMG_URL`, `GTV_IMG_SHA1`, `GTV_IMG_SIZE`, and the app list
`GTV_APPS_LIST`). Newer images are listed in Google's repository index
`https://dl.google.com/android/repository/sys-img/google-tv/sys-img2-3.xml` (x86_64 entries); update all three values
together.
