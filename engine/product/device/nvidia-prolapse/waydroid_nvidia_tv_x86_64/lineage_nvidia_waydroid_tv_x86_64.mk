# WayDroid-ATV's lineage_waydroid_tv_x86_64 product unchanged, plus vendor/nvidia-prolapse.
# The name keeps the _waydroid_tv_x86_64 suffix: device/waydroid/waydroid/device.mk selects the x86 packages
# (ffmpeg OMX, VNDK versions) by %_waydroid_tv_x86_64 against TARGET_PRODUCT.
$(call inherit-product, device/waydroid/waydroid/waydroid_tv_x86_64/lineage_waydroid_tv_x86_64.mk)
$(call inherit-product, vendor/nvidia-prolapse/prolapse.mk)

# Own device name only so that our BoardConfig.mk (vendor sepolicy) is the one the build picks.
PRODUCT_DEVICE := waydroid_nvidia_tv_x86_64
PRODUCT_NAME := lineage_nvidia_waydroid_tv_x86_64
PRODUCT_MODEL := WayDroid x86_64 Device (TV form factor, NVIDIA)
