# WayDroid-ATV's TV x86_64 board (which itself pulls in device/waydroid/waydroid/BoardConfig.mk), plus the vendor
# sepolicy of vendor/nvidia-prolapse (file labels of our vendor modules).
include device/waydroid/waydroid/waydroid_tv_x86_64/BoardConfig.mk

BOARD_VENDOR_SEPOLICY_DIRS += vendor/nvidia-prolapse/sepolicy/vendor
