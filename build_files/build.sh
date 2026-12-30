#!/bin/bash

set -euox pipefail

### Remove packages we don't use (reduces the size of the deployed system)

# Patterns are expanded against the installed set, so a package that the base
# image drops in the future only produces a warning instead of breaking the build.
REMOVE_PATTERNS=(
    # MariaDB server and KDE PIM database backend
    mariadb
    mariadb-backup
    mariadb-cracklib-password-check
    mariadb-errmsg
    mariadb-gssapi-server
    mariadb-server
    akonadi-server
    akonadi-server-mysql
    # CJK fonts and Asian input methods (ibus-libs stays because plasma-desktop
    # links against it)
    'google-noto-*cjk*'
    'default-fonts-cjk-*'
    anthy-unicode
    'kasumi-*'
    ibus
    ibus-anthy
    ibus-anthy-python
    ibus-chewing
    ibus-gtk3
    ibus-gtk4
    ibus-hangul
    ibus-libpinyin
    ibus-m17n
    ibus-panel
    ibus-setup
    ibus-typing-booster
    python3-ibus
    libpinyin
    libpinyin-data
    libchewing
    libhangul
    m17n-db
    m17n-lib
    'cldr-emoji-annotation*'
    unicode-ucd
    # VM / hypervisor guest agents (bare metal)
    open-vm-tools-desktop
    spice-vdagent
    spice-webdavd
    'hyperv-daemons*'
    hypervfcopyd
    hypervkvpd
    hypervvssd
    qemu-guest-agent
    virtualbox-guest-additions
    # Emulation of other processors
    'qemu-user*'
    # KDE WebEngine stack (~300 MB). signon-plugin-oauth2 stays:
    # plasma-desktop requires it directly. qt6-qtpositioning/qt6-qtwebsockets
    # also stay (plasma-workspace-libs / qcoro).
    qt6-qtwebengine
    qt6-qtwebchannel
    qt6-qtwebview
    kaccounts-fedora
    kaccounts-providers
    kio-gdrive
    khelpcenter
    kdeplasma-addons
    signon-ui
    # Also removed by Bazzite: crash reports, first-run screens, tools with a
    # better replacement. Discover needs the WebEngine stack removed above.
    plasma-drkonqi
    plasma-setup
    plasma-welcome
    kcharselect
    kde-partitionmanager
    xwaylandvideobridge
    'plasma-discover*'
    # Games and switching between two GPUs
    gamemode
    switcheroo-control
    # Accessibility (flite stays: qt6-qtspeech links against it)
    orca
    brltty
    speech-dispatcher
    speech-dispatcher-espeak-ng
    espeak-ng
    'liblouis*'
    python3-louis
    braille-printer-app
    # Printer drivers (hplip-libs/libgs stay: sane and ghostscript need them)
    hplip
    gutenprint
    gutenprint-cups
    gutenprint-libs
    # OpenConnect VPN
    openconnect
    NetworkManager-openconnect
    plasma-nm-openconnect
    # Firmware for hardware this machine does not have
    # (Intel Wi-Fi iwlwifi-*, realtek and core linux-firmware stay)
    nvidia-gpu-firmware
    amd-gpu-firmware
    atheros-firmware
    mt7xxx-firmware
    brcmfmac-firmware
    tiwilink-firmware
    libertas-firmware
    qcom-wwan-firmware
    iwlegacy-firmware
    nxpwireless-firmware
    # Legacy Intel Media SDK (VA-API and intel-vpl-gpu-rt stay for Meteor Lake)
    intel-mediasdk
    # Debugging and leftovers
    gdb
    gdb-headless
    elfutils
    sos
    words
    pinfo
    lrzsz
    python3-boto3
    python3-s3transfer
    python3-botocore
    python3-rapidfuzz
    # Wallpapers and fonts. Variable Noto Serif and other serif fonts stay.
    plasma-workspace-wallpapers
    adwaita-mono-fonts
    google-noto-serif-fonts
    # glibc all-langpacks: en/pt langpacks are installed before removal (below)
    glibc-all-langpacks
    # OCR languages we don't read (eng/por stay)
    'tesseract-langpack-*'
)

# Matched by the patterns above but must stay
KEEP_PACKAGES=(
    tesseract-langpack-eng
    tesseract-langpack-por
)

# glibc-all-langpacks (227 MB) -> glibc-langpack-en + glibc-langpack-pt (~10 MB,
# "pt" covers pt_BR). The install MUST happen before the removal test: glibc
# requires at least one "glibc-langpack" provider to be installed.
dnf5 install -y glibc-langpack-en glibc-langpack-pt

to_remove=()
for pattern in "${REMOVE_PATTERNS[@]}"; do
    # Full NEVRA: multilib packages exist in two arches under the same NAME, and
    # rpm -e (used for the fail-closed test below) refuses ambiguous names.
    mapfile -t matches < <(rpm -qa --qf '%{NAME}-%{VERSION}-%{RELEASE}.%{ARCH}\n' "$pattern")
    if [ "${#matches[@]}" -eq 0 ]; then
        echo "WARNING: no installed package matches '$pattern', skipping"
        continue
    fi
    for nevra in "${matches[@]}"; do
        for k in "${KEEP_PACKAGES[@]}"; do
            [[ "$nevra" == "$k"-* ]] && continue 2
        done
        to_remove+=("$nevra")
    done
done

# Dedup: the same package can match several patterns (guard against the
# empty case, which would produce a single empty element below)
if [ "${#to_remove[@]}" -gt 0 ]; then
    readarray -t to_remove < <(printf '%s\n' "${to_remove[@]}" | sort -u)
fi

if [ "${#to_remove[@]}" -gt 0 ]; then
    # Fail closed: the whole set must be removable without breaking any package
    # that is NOT in the set. If a base update makes something in the list a
    # dependency of the desktop, the build stops here instead of removing it.
    rpm -e --test "${to_remove[@]}"
    # --no-autoremove: only drop what is listed above. Autoremove would also
    # pull in unrelated "unused" packages (git, lxc, rclone, restic, ...).
    dnf5 remove -y --no-autoremove "${to_remove[@]}"

    # Verify nothing from the list is left behind
    for pkg in "${to_remove[@]}"; do
        if rpm -q --quiet "$pkg"; then
            echo "ERROR: $pkg is still installed after removal" >&2
            exit 1
        fi
    done
fi

### What Bazzite adds to Fedora

/ctx/bazzite.sh

### Our own files

# Copy the contents of system_files/ of the git repo to /
cp -avf "/ctx/system_files"/. /

# Require our own signature when this image is pulled or updated. Merge into the
# base policy so that the Universal Blue entries are preserved.
python3 - <<'PY'
import json
from pathlib import Path

path = Path("/etc/containers/policy.json")
policy = json.loads(path.read_text())
policy.setdefault("transports", {}).setdefault("docker", {})[
    "ghcr.io/joserenatovicente/bazzite-image"
] = [
    {
        "type": "sigstoreSigned",
        "keyPath": "/etc/pki/containers/bazzite-image.pub",
        "signedIdentity": {"type": "matchRepository"},
    }
]
path.write_text(json.dumps(policy, indent=4) + "\n")
PY

### Install packages

dnf5 install -y --setopt=install_weak_deps=False tmux rclone restic

# Enforce the explicitly retained tools even if a future base drops them.
rpm -q --quiet rclone restic

### Intel Core Ultra / Meteor Lake hardware support

# Graphics (VA-API, oneVPL, OpenCL/Level Zero), NPU runtime and firmware
INTEL_PACKAGES=(
    microcode_ctl
    intel-gpu-firmware
    intel-npu-firmware
    intel-audio-firmware
    alsa-sof-firmware
    libva-intel-media-driver
    libva-utils
    libvpl
    intel-vpl-gpu-rt
    intel-compute-runtime
    clinfo
    intel-npu-driver
    intel-lpmd
)
dnf5 install -y --setopt=install_weak_deps=False "${INTEL_PACKAGES[@]}"
rpm -q --quiet "${INTEL_PACKAGES[@]}" intel-opencl intel-level-zero \
    v4l2loopback kmod-v4l2loopback

# intel-lpmd adjusts the CPU energy preference to the current workload, but its
# Meteor Lake profile ships turned off (-1). Set it to automatic (0) in the
# balanced and power saver modes. The build fails if the profile changes shape.
lpmd_profile=/etc/intel_lpmd/intel_lpmd_config_F6_M170.xml
sed -i -E 's#<(BalancedDef|PowersaverDef)>-1</#<\1>0</#' "$lpmd_profile"
for setting in Mode:-1 PerformanceDef:-1 BalancedDef:0 PowersaverDef:0 WLTProxyEnable:1; do
    grep -qF "<${setting%%:*}>${setting#*:}</${setting%%:*}>" "$lpmd_profile"
done
# A profile for a specific TDP would be used instead of the one above
if compgen -G '/etc/intel_lpmd/intel_lpmd_config_F6_M170_T*.xml'; then
    echo "ERROR: intel-lpmd has a new Meteor Lake profile to configure" >&2
    exit 1
fi
systemctl enable intel_lpmd.service

systemctl enable podman.socket

### Security hardening

# Most settings are files in system_files/. These need the base configuration.

# Reject every incoming connection (firewalld.conf may be a symlink)
sed -i --follow-symlinks 's/^DefaultZone=.*/DefaultZone=closed/' /etc/firewalld/firewalld.conf
grep -qx 'DefaultZone=closed' /etc/firewalld/firewalld.conf

# Lock accounts after repeated wrong passwords, as set in faillock.conf
authselect enable-feature with-faillock
grep -q pam_faillock /etc/pam.d/system-auth
grep -q pam_faillock /etc/pam.d/password-auth

# Printing, location and update sharing. See the README to turn them back on.
systemctl mask cups.service cups.socket cups.path cups-browsed.service \
    geoclue.service passim.service

# KDE: no downloads of third-party themes and widgets, and no thumbnails, since
# generating them parses untrusted files. KConfig merges repeated groups.
cat >>/etc/xdg/kdeglobals <<'EOF'

[KDE Action Restrictions][$i]
ghns=false

[PreviewSettings]
Plugins=
EOF

### Touchpad

# Scroll in the direction Windows uses by default: moving two fingers down moves
# the content down. KWin applies this to touchpads without a choice of their own
# in System Settings. Mice are not affected.
cat >>/etc/xdg/kcminputrc <<'EOF'

[Libinput][Defaults][Touchpad]
NaturalScroll=true
EOF

### Vulkan drivers for the Intel workstation and virtualization

# Mesa ships every driver in one RPM; leave its files alone. Fail the build if a
# base or package change removed a driver we still need.
for driver in intel lvp virtio; do
    if [[ ! -s "/usr/lib64/libvulkan_${driver}.so" || \
        ! -s "/usr/share/vulkan/icd.d/${driver}_icd.x86_64.json" ]]; then
        echo "ERROR: required Vulkan driver '$driver' is missing" >&2
        exit 1
    fi
done

/ctx/finalize.sh
