# Fixes to send upstream

Most of the kit's patches only make sense with waydroid-nvidia's vendor image. These four fix bugs that affect every
WayDroid-ATV Android 17 build, so they are worth offering upstream. If one is merged, delete the kit's copy (the build
also skips a patch whose commit subject is already in the tree).

Sent on 2026-12-29:

- 1: [WayDroid-ATV/android_device_waydroid_waydroid pull requests by Howarddj](https://github.com/WayDroid-ATV/android_device_waydroid_waydroid/pulls/Howarddj)
- 2: [WayDroid-ATV/android_system_core#1](https://github.com/WayDroid-ATV/android_system_core/pull/1)
- 3: [WayDroid-ATV/android_frameworks_base#1](https://github.com/WayDroid-ATV/android_frameworks_base/pull/1)
- 4: not sent (LineageOS Gerrit)

Each pull request needs a temporary fork of the target repository (GitHub's "Fork", then delete it after the merge).

## 1. Keyboard layout is never loaded: WayDroid-ATV/android_device_waydroid_waydroid

- Base branch: `lineage-24.0`
- Patch: [`upstream/0001-device-Install-the-TV-key-layout-under-the-Waydroid-.patch`](upstream/0001-device-Install-the-TV-key-layout-under-the-Waydroid-.patch)
  (one line in `device.mk`). This is the neutral fix; the kit's own patch, which also maps Esc to Back and F1 to Home,
  stays in the kit.
- Title: `device: Install the TV key layout under the Waydroid keyboard's name`
- Description:

  > Waydroid's keyboard reaches Android as the input device `wayland_keyboard` (vendor 0001, product 0001), so
  > Android looks for `Vendor_0001_Product_0001.kl` or `wayland_keyboard.kl` and falls back to `Generic.kl`.
  > `Generic_ATV.kl` is never loaded, so its Enter -> DPAD_CENTER mapping has no effect
  > (`dumpsys input` shows `Generic.kl` for the device). This installs it as `wayland_keyboard.kl`.

## 2. Apps that resolve the host name crash: WayDroid-ATV/android_system_core

- Base branch: `lineage-24.0`
- Patch: [`../engine/patches/system/core/0001-rootdir-resolve-the-Waydroid-container-s-hostname.patch`](../engine/patches/system/core/0001-rootdir-resolve-the-Waydroid-container-s-hostname.patch)
  (adds `waydroid` to the `127.0.0.1` line of `rootdir/etc/hosts`)
- Title: `rootdir: resolve the Waydroid container's hostname`
- Description:

  > The LXC container is named `waydroid` and that is the hostname Android sees, but nothing resolves it. Apps that
  > look up their own host name get `UnknownHostException`; Kodi aborts at start-up (CheckJNI on userdebug:
  > `No pending exception expected: java.net.UnknownHostException: Unable to resolve host "waydroid"`).

## 3. Developer options crash TV Settings: WayDroid-ATV/android_frameworks_base

- Base branch: `lineage-24.0`
- Patch: [`../engine/patches/frameworks/base/0002-usb-getCurrentFunctions-reports-none-without-a-USB-d.patch`](../engine/patches/frameworks/base/0002-usb-getCurrentFunctions-reports-none-without-a-USB-d.patch)
- Title: `usb: getCurrentFunctions reports none without a USB device port`
- Description:

  > Waydroid has no USB device port, so `UsbService.mDeviceManager` is null and `getCurrentFunctions()` throws
  > `IllegalStateException` (`Preconditions.checkState`). TV Settings calls it from
  > `DevelopmentFragment.updateUsbConfigurationValues` when Developer options open, and crashes. Return
  > `FUNCTION_NONE` instead.

## 4. Setup loops on Android TV without GApps: LineageOS packages_apps_SetupWizard

- WayDroid-ATV does not fork SetupWizard, so this one goes to LineageOS through Gerrit
  (`review.lineageos.org`, project `LineageOS/android_packages_apps_SetupWizard`, branch `lineage-24.0`), not a pull
  request. It may only matter for Waydroid; if in doubt, report it to WayDroid-ATV as an issue first.
- Patch: [`../engine/patches/packages/apps/SetupWizard/0001-SetupWizard-finish-setup-on-Android-TV-without-GMS.patch`](../engine/patches/packages/apps/SetupWizard/0001-SetupWizard-finish-setup-on-Android-TV-without-GMS.patch)
- What it fixes: on a leanback device without Google Mobile Services, SetupWizard's `com.android.wizard.LOAD` start
  fails and setup restarts in a loop, so the device never reaches the launcher. The patch marks setup complete
  (`DEVICE_PROVISIONED`, `USER_SETUP_COMPLETE`, `TV_USER_SETUP_COMPLETE`) and finishes.

## 5. Mouse clicks do nothing on the TV home screen: LineageOS packages_apps_Catapult

- Also LineageOS Gerrit (project `LineageOS/android_packages_apps_Catapult`, branch `lineage-24.0`). Affects any
  Catapult device with a mouse or touch screen, not only Waydroid.
- Patch: [`../engine/patches/packages/apps/Catapult/0001-Catapult-let-mouse-and-touch-clicks-reach-the-cards.patch`](../engine/patches/packages/apps/Catapult/0001-Catapult-let-mouse-and-touch-clicks-reach-the-cards.patch)
- Not sent.

## 6. SmartTube's in-app updater fails on x86_64: yuliskov/SharedModules

- Not part of the image: SmartTube's updater lives in [yuliskov/SharedModules](https://github.com/yuliskov/SharedModules)
  (`appupdatechecker2`), a submodule of SmartTubeNext. Issue goes to
  [yuliskov/SmartTubeNext](https://github.com/yuliskov/SmartTubeNext/issues), pull request to SharedModules, branch
  `Howarddj/SharedModules:fix-x86_64-update-abi`.
- Patches: [`upstream/0001-appupdatechecker2-pick-the-update-build-by-every-sup.patch`](upstream/0001-appupdatechecker2-pick-the-update-build-by-every-sup.patch),
  [`upstream/0002-appupdatechecker2-skip-empty-per-ABI-download-lists.patch`](upstream/0002-appupdatechecker2-skip-empty-per-ABI-download-lists.patch)
- Sent: issue [yuliskov/SmartTube#6774](https://github.com/yuliskov/SmartTube/issues/6774), pull request
  [yuliskov/SharedModules#24](https://github.com/yuliskov/SharedModules/pull/24). (SmartTubeNext is now named SmartTube.)
  An earlier pull request, [yuliskov/SharedModules#21](https://github.com/yuliskov/SharedModules/pull/21), fixes the same
  bug but tries ABIs in device order, so this image would get the translated arm64 build; #24 prefers x86.
- Until it is merged, update SmartTube by installing `smarttube_stable_x86.apk` from its GitHub releases.

Issue title: **In-app update fails on x86_64 devices (INSTALL_FAILED_NO_MATCHING_ABIS)**

> The in-app updater installs the armeabi-v7a build on x86_64 devices, and the install fails with
> `INSTALL_FAILED_NO_MATCHING_ABIS: Failed to extract native libraries, res=-113`.
>
> `AppVersionChecker` looks up `downloadUrlList_` + the primary ABI (`Build.SUPPORTED_ABIS[0]`). On an x86_64 device
> that is `x86_64`, and `smarttube_stable2.json` lists only `downloadUrlList_arm64-v8a` and `downloadUrlList_x86`, so
> it falls back to the default `downloadUrlList` (armeabi-v7a). Devices that cannot run 32-bit ARM apps then cannot
> update; ones that can get the slower translated build instead of x86.
>
> Seen on Waydroid (Android TV 17, x86_64): `ro.product.cpu.abilist=x86_64,arm64-v8a,x86`; the installed build is x86
> (`primaryCpuAbi=x86`, 32.99). Installing `smarttube_stable_x86.apk` by hand works.
>
> A fix in SharedModules: yuliskov/SharedModules#PR. Adding `downloadUrlList_x86_64` (pointing at the x86 APK) to the
> manifest would also fix it.

Pull request title: **appupdatechecker2: pick the update build by every supported ABI**

> Fixes yuliskov/SmartTubeNext#ISSUE.
>
> Only the primary ABI was looked up in the update manifest. x86_64 devices have no `downloadUrlList_x86_64`, so they
> got the default armeabi-v7a build, which fails with `INSTALL_FAILED_NO_MATCHING_ABIS` where 32-bit ARM is not
> supported.
>
> Now `findAbiKey` tries the primary ABI, then other supported ABIs of the same family (x86 for x86_64), then any
> other supported ABI, and uses the default list only when none is listed. Devices whose primary ABI is listed
> (arm64-v8a, x86) behave exactly as before. `DeviceHelpers.getSupportedAbis()` covers API 17 to 20 with
> `CPU_ABI`/`CPU_ABI2`.
>
> Checked the selection against the current `smarttube_stable2.json` keys:
>
> | Device ABIs | Before | After |
> |---|---|---|
> | x86_64, arm64-v8a, x86 (Waydroid) | armeabi-v7a (fails) | x86 |
> | x86_64, x86, arm64-v8a, armeabi-v7a (emulator, Android-x86) | armeabi-v7a | x86 |
> | x86_64, arm64-v8a | armeabi-v7a (fails) | arm64-v8a |
> | x86_64 | armeabi-v7a (fails) | default (same) |
> | arm64-v8a, armeabi-v7a | arm64-v8a | arm64-v8a |
> | armeabi-v7a | default | default |
> | x86 | x86 | x86 |

Patches 1 to 3 were checked with `git apply --check` against WayDroid-ATV's current `lineage-24.0` branches.
