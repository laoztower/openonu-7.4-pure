#!/usr/bin/env bash
set -euo pipefail

if [ $# -lt 2 ]; then
    echo "Usage: $0 <openwrt_dir> <variant>" >&2
    exit 1
fi

OPENWRT_DIR="$(cd "$1" && pwd)"
VARIANT="$2"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OVERLAY_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

case "$VARIANT" in
    hg5585f-cu-router)
        SUBTARGET="an7581"
        DEVICE="fiberhome_hg5585f-cu"
        LAN_IP="192.168.6.1"
        IS_PON="0"
        HAS_WIFI="1"
        ;;
    hg5585f-cu-pon)
        SUBTARGET="an7581"
        DEVICE="fiberhome_hg5585f-cu"
        LAN_IP="192.168.1.1"
        IS_PON="1"
        HAS_WIFI="1"
        ;;
    xg-040g-md-pon)
        SUBTARGET="an7581"
        DEVICE="nokia_xg-040g-md-ubi"
        LAN_IP="192.168.1.1"
        IS_PON="1"
        HAS_WIFI="0"
        ;;
    xg-040g-mf-pon)
        SUBTARGET="an7583"
        DEVICE="nokia_xg-040g-mf-ubi"
        LAN_IP="192.168.1.1"
        IS_PON="1"
        HAS_WIFI="0"
        ;;
    *)
        echo "Error: Unknown variant '$VARIANT'" >&2
        exit 1
        ;;
esac

echo "=== [OpenONU 7.4 Pure] Preparing variant: $VARIANT (SUBTARGET=$SUBTARGET, DEVICE=$DEVICE, IP=$LAN_IP, PON=$IS_PON, WIFI=$HAS_WIFI) ==="
cd "$OPENWRT_DIR"

# 1. 仅编译 UBI FIT .itb 固件，剥离 U-Boot ARTIFACTS（与上游 workflow 一致）
IMAGE_MK="target/linux/airoha/image/${SUBTARGET}.mk"
if [ -f "$IMAGE_MK" ]; then
    sed -i '/^[[:space:]]*ARTIFACT\//d; /^[[:space:]]*ARTIFACTS[[:space:]]*:=/d' "$IMAGE_MK"
fi

# 2. 确保目标内核 config-7.4 强制开启核心 eBPF / BTF 选项
KERNEL_CFG="target/linux/airoha/${SUBTARGET}/config-7.4"
if [ -f "$KERNEL_CFG" ]; then
    for sym in CONFIG_BPF CONFIG_BPF_SYSCALL CONFIG_BPF_JIT CONFIG_CGROUP_BPF CONFIG_NET_CLS_BPF; do
        if grep -qE "^(# )?${sym}[= ]" "$KERNEL_CFG"; then
            sed -i -E "s|^(# )?${sym}(=.*| is not set)|${sym}=y|" "$KERNEL_CFG"
        else
            echo "${sym}=y" >> "$KERNEL_CFG"
        fi
    done
fi

# 2.5 HG5585F-CU 清理 DTS 中残留的 airoha,npu / airoha,eth 绑定（避免与 OpenONU 通用 NPU 固件冲突）
if [ "$DEVICE" = "fiberhome_hg5585f-cu" ]; then
    COMMON_DTSI="target/linux/airoha/dts/an7581-fiberhome-hg5585f-common.dtsi"
    if [ -f "$COMMON_DTSI" ]; then
        echo "--> Removing legacy airoha,npu / airoha,eth bindings from $COMMON_DTSI..."
        python3 - "$COMMON_DTSI" <<'PYEOF'
import sys
from pathlib import Path

dtsi_path = Path(sys.argv[1])
lines = dtsi_path.read_text(encoding="utf-8").splitlines()
new_lines = [
    line for line in lines
    if "airoha,npu = <&npu>;" not in line and "airoha,eth = <&eth>;" not in line
]
if len(new_lines) == len(lines):
    raise SystemExit(f"Expected airoha,npu / airoha,eth lines not found in {dtsi_path}")
dtsi_path.write_text("\n".join(new_lines) + "\n", encoding="utf-8")
PYEOF
    fi
fi

# 3. 纯路由版 (hg5585f-cu-router)：彻底剥离 PON/OMCI/光模块驱动，保留完整 USB 与 Wi-Fi 6，将 lan1 设为 WAN 口
if [ "$IS_PON" = "0" ]; then
    echo "--> Stripping PON/OMCI stack from hg5585f-cu-router (preserving USB & Wi-Fi 6)..."

    python3 - <<'PYEOF'
from pathlib import Path
import re

mk_path = Path("target/linux/airoha/image/an7581.mk")
text = mk_path.read_text(encoding="utf-8")
pattern = re.compile(
    r"(define Device/fiberhome_hg5585f-common.*?DEVICE_PACKAGES := )(.*?)(\nendef)",
    re.DOTALL,
)
m = pattern.search(text)
if not m:
    raise SystemExit("Failed to find Device/fiberhome_hg5585f-common in an7581.mk")

new_pkgs = (
    "kmod-gpio-button-hotplug kmod-leds-gpio kmod-usb3 \\\n"
    "\t kmod-mt7915e kmod-mt7916-firmware wpad-openssl \\\n"
    "\t fitblk nand-utils ubi-utils $(AIROHA_USB_STORAGE_PACKAGES)"
)
mk_path.write_text(text[:m.start(2)] + new_pkgs + text[m.end(2):], encoding="utf-8")
PYEOF

    CU_DTS="target/linux/airoha/dts/an7581-fiberhome-hg5585f-cu.dts"
    if [ -f "$CU_DTS" ] && ! grep -q "pure-router-disable-pon" "$CU_DTS"; then
        cat >> "$CU_DTS" <<'DTSEOF'

/* pure-router-disable-pon */
&hg5585f_bosa {
	status = "disabled";
};

&pon_pcs {
	status = "disabled";
};

&xpon_mac {
	status = "disabled";
};

&gdm2 {
	status = "disabled";
};
DTSEOF
    fi

    python3 - <<'PYEOF'
from pathlib import Path

net_path = Path("target/linux/airoha/an7581/base-files/etc/board.d/02_network")
text = net_path.read_text(encoding="utf-8")
cu_idx = text.find("fiberhome,hg5585f-cu)")
if cu_idx == -1:
    raise SystemExit("Failed to find fiberhome,hg5585f-cu in 02_network")
sub_end = text.find(";;", cu_idx)
sub_end = text.find(";;", sub_end + 2)
cu_block = text[cu_idx:sub_end]
old = 'ucidef_set_interfaces_lan_wan "lan1 lan2 lan3 lan4" "pon0"'
if old not in cu_block:
    raise SystemExit("Failed to find default lan/wan line in fiberhome,hg5585f-cu block")
new_block = cu_block.replace(old, 'ucidef_set_interfaces_lan_wan "lan2 lan3 lan4" "lan1"', 1)
net_path.write_text(text[:cu_idx] + new_block + text[sub_end:], encoding="utf-8")
PYEOF
fi

# 4. 注入首次启动 UCI 初始化脚本（设置管理 IP、root 密码 password、中文与流卸载）
mkdir -p ./files/etc/uci-defaults
sed -e "s/__LAN_IP__/${LAN_IP}/g" -e "s/__IS_PON__/${IS_PON}/g" \
    "$OVERLAY_DIR/files/etc/uci-defaults/99-openonu-pure-settings.template" \
    > ./files/etc/uci-defaults/99-openonu-pure-settings
chmod 0755 ./files/etc/uci-defaults/99-openonu-pure-settings

# 5. 生成 .config
echo "--> Generating .config for $VARIANT..."
{
    echo "CONFIG_TARGET_airoha=y"
    echo "CONFIG_TARGET_airoha_${SUBTARGET}=y"
    echo "CONFIG_TARGET_MULTI_PROFILE=y"
    echo "CONFIG_TARGET_PER_DEVICE_ROOTFS=y"
    echo "# CONFIG_TARGET_ALL_PROFILES is not set"
    echo "CONFIG_TARGET_ROOTFS_INITRAMFS=y"
    echo "CONFIG_TARGET_ROOTFS_SQUASHFS=y"
    echo "CONFIG_TARGET_DEVICE_airoha_${SUBTARGET}_DEVICE_${DEVICE}=y"
    echo "CONFIG_TARGET_DEVICE_PACKAGES_airoha_${SUBTARGET}_DEVICE_${DEVICE}=\"\""
    echo ""
    echo "# 仅按需编译完整核心内核模块依赖树（避免 ALL_KMODS 引入不兼容模块）"
    echo "# CONFIG_ALL_KMODS is not set"
    echo ""
    cat "$OVERLAY_DIR/configs/common-pure.config"
    echo ""
    cat "$OVERLAY_DIR/configs/usb-full.config"
    echo ""

    if [ "$IS_PON" = "1" ]; then
        echo "# 光猫版：启用 PON 管理界面与诊断工具"
        echo "CONFIG_PACKAGE_luci-app-pon=y"
        echo "CONFIG_PACKAGE_luci-i18n-pon-zh-cn=y"
        echo "CONFIG_PACKAGE_airoha-pon-debug=y"
    else
        echo "# 纯路由版：彻底禁用所有 PON/OMCI 驱动与管理界面"
        for pkg in \
            kmod-airoha-xpon kmod-airoha-paged-bosa kmod-airoha-en7572 \
            airoha-ponctl airoha-pond airoha-pon-debug \
            luci-app-pon luci-i18n-pon-zh-cn; do
            echo "# CONFIG_PACKAGE_${pkg} is not set"
        done
    fi

    echo ""
    if [ "$HAS_WIFI" = "1" ]; then
        echo "# 启用 MT7916 Wi-Fi 6 驱动与管理"
        echo "CONFIG_PACKAGE_kmod-mt7915e=y"
        echo "CONFIG_PACKAGE_kmod-mt7916-firmware=y"
        echo "CONFIG_PACKAGE_wpad-openssl=y"
        echo "CONFIG_PACKAGE_iw=y"
        echo "CONFIG_PACKAGE_iwinfo=y"
    else
        echo "# 无无线机型：彻底移除无线驱动、协议栈与 LuCI 无线管理"
        for pkg in \
            kmod-mac80211 kmod-cfg80211 kmod-mt7915e kmod-mt7916-firmware \
            wpad wpad-basic-mbedtls wpad-openssl \
            hostapd hostapd-common hostapd-openssl \
            iw iwinfo wireless-regdb; do
            echo "# CONFIG_PACKAGE_${pkg} is not set"
        done
        if [ "$SUBTARGET" = "an7581" ]; then
            echo "CONFIG_PACKAGE_airoha-en7581-npu-firmware=y"
        else
            echo "CONFIG_PACKAGE_airoha-an7583-npu-firmware=y"
        fi
    fi
} > .config

make defconfig
# 禁用 uboot-airoha 与 TF-A（保留 uboot-envtools）
sed -i -E 's/^(CONFIG_PACKAGE_(uboot-airoha|arm-trusted-firmware|trusted-firmware-a)[^=]*)=.*/# \1 is not set/' .config
make defconfig

# 6. 硬断言校验
echo "--> Verifying .config assertions..."
grep -q '^CONFIG_TESTING_KERNEL=y$' .config
grep -q '^CONFIG_TARGET_MULTI_PROFILE=y$' .config
grep -q '^CONFIG_TARGET_PER_DEVICE_ROOTFS=y$' .config
grep -q "^CONFIG_TARGET_DEVICE_airoha_${SUBTARGET}_DEVICE_${DEVICE}=y$" .config
grep -q '^CONFIG_KERNEL_DEBUG_INFO_BTF=y$' .config
grep -q '^CONFIG_KERNEL_CGROUP_BPF=y$' .config
grep -q '^CONFIG_PACKAGE_kmod-sched-bpf=y$' .config
grep -q '^CONFIG_PACKAGE_kmod-usb-core=y$' .config
grep -q '^CONFIG_PACKAGE_kmod-usb3=y$' .config
grep -q '^CONFIG_PACKAGE_kmod-usb-storage=y$' .config
grep -q '^CONFIG_PACKAGE_kmod-usb-storage-uas=y$' .config
grep -q '^CONFIG_PACKAGE_kmod-fs-ext4=y$' .config
grep -q '^CONFIG_PACKAGE_kmod-fs-exfat=y$' .config
grep -q '^CONFIG_PACKAGE_kmod-fs-ntfs3=y$' .config
grep -q '^CONFIG_PACKAGE_kmod-fs-vfat=y$' .config

! grep -q '^CONFIG_PACKAGE_dae=y$' .config
! grep -q '^CONFIG_PACKAGE_xray-core=y$' .config
! grep -q '^CONFIG_PACKAGE_tailscale=y$' .config
! grep -q '^CONFIG_PACKAGE_samba4-server=y$' .config

if [ "$IS_PON" = "0" ]; then
    ! grep -q '^CONFIG_PACKAGE_kmod-airoha-xpon=y$' .config
    ! grep -q '^CONFIG_PACKAGE_kmod-airoha-paged-bosa=y$' .config
    ! grep -q '^CONFIG_PACKAGE_airoha-pond=y$' .config
    ! grep -q '^CONFIG_PACKAGE_luci-app-pon=y$' .config
else
    grep -q '^CONFIG_PACKAGE_luci-app-pon=y$' .config
    grep -q '^CONFIG_PACKAGE_airoha-pond=y$' .config
fi

if [ "$HAS_WIFI" = "0" ]; then
    ! grep -qE '^CONFIG_PACKAGE_kmod-mac80211=[ym]$' .config
    ! grep -qE '^CONFIG_PACKAGE_kmod-cfg80211=[ym]$' .config
    ! grep -qE '^CONFIG_PACKAGE_kmod-mt7915e=[ym]$' .config
    ! grep -qE '^CONFIG_PACKAGE_wpad-openssl=[ym]$' .config
    ! grep -qE '^CONFIG_PACKAGE_hostapd-common=[ym]$' .config
else
    grep -q '^CONFIG_PACKAGE_kmod-mt7915e=y$' .config
    grep -q '^CONFIG_PACKAGE_wpad-openssl=y$' .config
fi

echo "=== [OpenONU 7.4 Pure] Variant $VARIANT prepared successfully ==="
