# nvidia-prolapse on WayDroid-ATV (Android TV, LineageOS 24.0 / Android 17): the TV x86_64 product plus the NVIDIA
# stack as vendor modules (vendor/nvidia-prolapse). Installed into the tree by build-a17.sh (stage product).
# Adapted from Shiro836/waydroid-nvidia vendor-image/product (A13, non-TV).
PRODUCT_MAKEFILES := \
    lineage_nvidia_waydroid_tv_x86_64:$(LOCAL_DIR)/waydroid_nvidia_tv_x86_64/lineage_nvidia_waydroid_tv_x86_64.mk

COMMON_LUNCH_CHOICES := \
    lineage_nvidia_waydroid_tv_x86_64-userdebug
