#!/bin/bash

set -euox pipefail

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

### Remove packages we don't use (reduces the size of the deployed system)

# Patterns are expanded against the installed set, so a package that the base
# image drops in the future only produces a warning instead of breaking the build.
REMOVE_PATTERNS=(
    # AMD ROCm / compute stack (Intel-only hardware)
    'rocm-*'
    amdsmi
    # NVIDIA firmware (no NVIDIA GPU)
    nvidia-gpu-firmware
    # MariaDB server and KDE PIM database backend
    mariadb-server
    mariadb-backup
    mariadb-gssapi-server
    mariadb-cracklib-password-check
    mariadb
    akonadi-server
    akonadi-server-mysql
    # Handheld / console-mode extras
    opengamepadui
    gamescope-session-ogui-steam
    godot-runner
    waydroid
    waydroid-selinux
    steamdeck-dsp
    steamdeck-kde-presets
    # Bazzite handheld/Steam QoL tools
    cardwire-gui
    cardwire
    # Steam and the gaming-session stack (Terra gamescope build). Removing
    # Steam also unlocks dropping every i686 (32-bit) package below.
    steam
    steam-devices
    steam-notif-daemon
    gamescope-session-steam
    gamescope-session
    'terra-gamescope*'
    ScopeBuddy
    'terra-mangohud*'
    # Remaining gaming overlays/capture hooks (vulkan-tools stays: kinfocenter)
    vkBasalt
    vulkan-low-latency-layer
    'obs-studio-plugin-vkcapture*'
    # CJK fonts and Asian input methods
    # (the ibus daemon goes too: its only remaining requirers were the engines
    # below; ibus-libs stays because plasma-desktop links against it)
    'google-noto-*cjk*'
    'default-fonts-cjk-*'
    anthy-unicode
    kasumi-unicode
    kasumi-common
    ibus-anthy
    ibus-anthy-python
    libpinyin
    libpinyin-data
    ibus-pinyin
    ibus-table
    ibus-table-chinese
    ibus-table-chinese-cangjie
    ibus-table-chinese-quick
    ibus-libpinyin
    ibus-hangul
    ibus-chewing
    ibus-m17n
    ibus-typing-booster
    cldr-emoji-annotation
    cldr-emoji-annotation-dtd
    unicode-ucd
    # ibus daemon (orphan after the engines above are gone)
    ibus
    ibus-setup
    ibus-panel
    ibus-gtk3
    ibus-gtk4
    python3-ibus
    # Orphaned AWS Python SDK
    python3-boto3
    python3-s3transfer
    python3-botocore
    # VM / hypervisor guest agents (bare metal)
    open-vm-tools-desktop
    spice-vdagent
    spice-webdavd
    # hyperv-daemons meta plus (F44) its concrete subpackages
    hyperv-daemons
    hyperv-daemons-license
    hypervfcopyd
    hypervkvpd
    hypervvssd
    qemu-guest-agent
    virtualbox-guest-additions
    # Steam Deck hardware support, unused 3D/Qt leftovers, misc tools
    jupiter-hw-support-btrfs
    embree
    sos
    words
    pinfo
    lrzsz
    # Wallpapers
    plasma-workspace-wallpapers
    # Asian input-method libraries
    libchewing
    libhangul
    m17n-db
    m17n-lib
    # sched-ext schedulers (Bazzite gaming CPU schedulers, unused)
    scx-scheds
    scx-tools
    # KDE WebEngine stack (~300 MB). signon-plugin-oauth2 stays:
    # plasma-desktop requires it directly. qt6-qtpositioning/qt6-qtwebsockets
    # also stay (plasma-workspace-libs / qcoro).
    qt6-qtwebengine
    qt6-qtwebchannel
    qt6-qtwebview
    kaccounts-providers
    kio-gdrive
    khelpcenter
    plasma-nm-openconnect
    kdeplasma-addons
    signon-ui
    # WebKit app bundles: Bazaar (GNOME app store; Discover is kept) and Lutris
    webkitgtk6.0
    javascriptcoregtk6.0
    bazaar
    webkit2gtk4.1
    javascriptcoregtk4.1
    lutris
    # Non-x86 emulation and firmware (x86 KVM, virt-manager and OVMF stay,
    # see KEEP_PACKAGES). "qemu" is an empty meta that requires every
    # qemu-system-*
    qemu
    'qemu-system-*'
    'qemu-user*'
    'edk2-*'
    # Docker (podman stays)
    docker-ce
    docker-ce-cli
    containerd.io
    docker-buildx-plugin
    docker-compose-plugin
    # Extra tools
    cosign
    tailscale
    podman-tui
    guestfs-tools
    glow
    gdb
    gdb-headless
    debugedit
    flatpak-builder
    stress-ng
    # eBPF diagnostics (bcc-tools and python3-bcc are gone from the base;
    # the bcc package still pulls in the bpf tooling) and their LLVM 21
    # runtime. llvm-libs stays for Mesa.
    bcc
    bpftrace
    # Keep the Intel OpenCL runtime and its compiler dependencies: the Core
    # Ultra GPU compute stack is enforced by INTEL_PACKAGES below.
    # Legacy Intel Media SDK (VAAPI and intel-vpl-gpu-rt stay for Meteor Lake)
    intel-mediasdk
    # Kernel headers (gcc stays: perl -> perl-ExtUtils-CBuilder requires it)
    kernel-devel
    kernel-devel-matched
    # Accessibility (flite stays: webkit and qt6-qtspeech link against it)
    orca
    brltty
    speech-dispatcher
    speech-dispatcher-espeak-ng
    espeak-ng
    # Oxygen theme
    oxygen-icon-theme
    plasma-oxygen
    oxygen-cursor-themes
    oxygen-sounds
    # Printer drivers (hplip-libs/libgs stay: sane and ghostscript need them)
    hplip
    uld
    gutenprint
    gutenprint-cups
    gutenprint-libs
    # Firmware for hardware this machine does not have
    # (Intel Wi-Fi iwlwifi-*, realtek and core linux-firmware stay)
    atheros-firmware
    mt7xxx-firmware
    amd-gpu-firmware
    brcmfmac-firmware
    tiwilink-firmware
    libertas-firmware
    qcom-wwan-firmware
    iwlegacy-firmware
    nxpwireless-firmware
    # Legacy sound firmware (modern SOF stack stays)
    alsa-firmware
    alsa-tools-firmware
    # Editors (vi/vim-minimal stays)
    kate
    kate-plugins
    kate-krunner-plugin
    vim-enhanced
    vim-common
    # glibc all-langpacks: en/pt langpacks are installed before removal (below)
    glibc-all-langpacks
    # OCR language data for languages we don't read (eng/por kept, see KEEP).
    # The "tesseract" meta package is gone; tesseract-libs stays because
    # spectacle (OCR in screenshots) and libavfilter link against it.
    'tesseract-langpack-*'
    # OpenConnect VPN backend (the Plasma plugin above is removed with it)
    openconnect
    NetworkManager-openconnect
    # Braille translation chain (rest of the accessibility debloat)
    liblouis
    liblouis-tables
    python3-louis
    liblouisutdml
    liblouisutdml-utils
    braille-printer-app
    # Orphans and dead weight from the base image
    gettext
    python3-rapidfuzz
    bison
    elfutils
    openssl-devel
    openbios
    gnome-desktop3
    plasma-oxygen-qt6
    lato-fonts
    adwaita-mono-fonts
    nerd-fonts
    # Static serif variants; variable Noto Serif and other serif fonts stay
    google-noto-serif-fonts
    mariadb-errmsg
    # Misc
    tesseract-devel
    fish
)

# Matched by the patterns above but must stay
KEEP_PACKAGES=(
    qemu-system-x86
    qemu-system-x86-core
    edk2-ovmf
    edk2-tools
    # tesseract langpacks we actually use; tesseract-libs stays because
    # spectacle (OCR in screenshots) and libavfilter link against it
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

# Multilib i686: with Steam gone nothing hard-requires 32-bit packages,
# so every i686 package goes. Selected by NEVRA because the pattern loop
# above matches package NAMES only (the arch is not part of the name).
mapfile -t i686_nevras < <(rpm -qa --qf '%{NAME}-%{VERSION}-%{RELEASE}.%{ARCH}\n' | grep '\.i686$' || true)
to_remove+=("${i686_nevras[@]}")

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

### Install packages

# Packages can be installed from any enabled yum repo on the image.
# RPMfusion repos are available by default in ublue main images
# List of rpmfusion packages can be found here:
# https://mirrors.rpmfusion.org/mirrorlist?path=free/fedora/updates/43/x86_64/repoview/index.html&protocol=https&redirect=1

# this installs a package from fedora repos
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

# Use a COPR Example:
#
# dnf5 -y copr enable ublue-os/staging
# dnf5 -y install package
# Disable COPRs so they don't end up enabled on the final image:
# dnf5 -y copr disable ublue-os/staging

#### Example for enabling a System Unit File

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

### Cleanup

# docker-ce is removed above, but its scriptlet leaves the group behind
if grep -q '^docker:' /etc/group; then
    groupdel docker
fi

# dnf leaves per-repo state (countme) in /var, which bootc lint flags
rm -rf /var/lib/dnf/repos
# Same for the runtime-only state the dnf and selinux-policy transactions
# left behind in /run during this build
rm -rf /run/dnf /run/selinux-policy
