#!/bin/bash
# Bring to Fedora Atomic KDE what Bazzite DX installs and configures, except what
# is for games, handhelds and hardware this image does not support. It follows the
# build scripts of https://github.com/ublue-os/main and
# https://github.com/ublue-os/bazzite, which is where to look when a step fails.
set -euox pipefail

src=/tmp/bazzite
mkdir -p "$src" /var/roothome
tar -xzf /ctx/bazzite.tar.gz -C "$src" --strip-components=1

### Repositories

# A repository that is down must fail the build, not silently drop packages
dnf5 config-manager setopt skip_if_unavailable=False install_weak_deps=False

copr=copr:copr.fedorainfracloud.org:ublue-os
dnf5 -y copr enable ublue-os/packages
dnf5 -y copr enable ublue-os/bazzite
# dnf expands $releasever, not the shell
# shellcheck disable=SC2016
dnf5 -y install --nogpgcheck --repofrompath 'terra,https://repos.fyralabs.com/terra$releasever' \
    terra-release terra-release-extras terra-release-mesa
dnf5 config-manager addrepo --from-repofile=https://negativo17.org/repos/fedora-multimedia.repo
dnf5 config-manager addrepo --from-repofile=https://packages.microsoft.com/yumrepos/vscode/config.repo

# Same precedence as in Bazzite: Mesa comes from Terra and codecs from negativo17.
# Only the Mesa packages that Terra replaces are hidden in Fedora's repositories;
# others, like mesa-libGLU, still come from there.
mesa='mesa-dri-drivers*,mesa-filesystem*,mesa-libEGL*,mesa-libGL,mesa-libGL-devel,mesa-libgbm*,mesa-va-drivers*,mesa-vulkan-drivers*'
dnf5 config-manager setopt \
    terra.priority=1 terra-extras.priority=1 terra-mesa.priority=1 \
    terra.skip_if_unavailable=False terra-extras.skip_if_unavailable=False \
    terra-mesa.skip_if_unavailable=False \
    'terra.excludepkgs=t3code*' \
    "$copr:bazzite.priority=2" "$copr:packages.priority=98" \
    fedora-multimedia.enabled=1 fedora-multimedia.priority=4 \
    'fedora-multimedia.excludepkgs=mesa-*' \
    "fedora.excludepkgs=$mesa,kernel-core-*,kernel-modules-*,noopenh264" \
    "updates.excludepkgs=$mesa,kernel-core-*,kernel-modules-*,noopenh264"

# Newer Qt or Plasma packages must not be mixed with the ones in the base
dnf5 versionlock add 'qt6-*' 'plasma-*'

### Kernel

# The kernel package would build an initramfs that finalize.sh builds again
pushd /usr/lib/kernel/install.d
for script in 05-rpmostree.install 50-dracut.install; do
    mv "$script" "$script.bak"
    printf '#!/bin/sh\nexit 0\n' >"$script"
    chmod +x "$script"
done
popd

for package in kernel kernel-core kernel-modules kernel-modules-core kernel-modules-extra; do
    if rpm -q --quiet "$package"; then
        rpm --erase --nodeps "$package"
    fi
done
rm -rf /usr/lib/modules

# Modules: virtual camera, Looking Glass (VMs), DisplayLink docks and Razer
# peripherals. ublue-os-akmods-addons has the key that signs all of them.
shopt -s nullglob
kmods=()
for module in v4l2loopback kvmfr evdi openrazer; do
    found=(/tmp/akmods/rpms/{common,kmods}/*"$module"*.rpm
        /tmp/akmods-extra/rpms/{extra,kmods}/*"$module"*.rpm)
    [[ "${#found[@]}" -gt 0 ]] || { echo "ERROR: no package for $module" >&2; exit 1; }
    kmods+=("${found[@]}")
done
shopt -u nullglob
dnf5 -y install \
    /tmp/akmods/kernel-rpms/kernel-[0-9]*.rpm \
    /tmp/akmods/kernel-rpms/kernel-core-*.rpm \
    /tmp/akmods/kernel-rpms/kernel-modules-*.rpm \
    /tmp/akmods/rpms/ublue-os/ublue-os-akmods-addons*.rpm \
    "${kmods[@]}"

pushd /usr/lib/kernel/install.d
for script in 05-rpmostree.install 50-dracut.install; do
    mv "$script.bak" "$script"
done
popd

### Graphics, audio and Bluetooth

# Mesa with every codec, and the Xwayland, WirePlumber and BlueZ builds that carry
# Valve's patches
if rpm -q --quiet pipewire-config-raop; then
    dnf5 -y remove --no-autoremove pipewire-config-raop
fi
dnf5 -y distro-sync --allowerasing --repo=terra-mesa \
    mesa-filesystem mesa-dri-drivers mesa-libEGL mesa-libGL mesa-libgbm mesa-vulkan-drivers
dnf5 -y swap --allowerasing --repo=terra-extras \
    xorg-x11-server-Xwayland terra-xorg-x11-server-Xwayland
dnf5 -y swap --allowerasing --repo=terra-extras wireplumber terra-wireplumber
dnf5 -y install --allowerasing --repo=terra-extras \
    terra-bluez terra-bluez-libs terra-bluez-obexd terra-bluez-cups

# Codecs and VA-API without the restrictions of Fedora's builds
dnf5 -y distro-sync --allowerasing --repo=fedora-multimedia \
    intel-gmmlib libheif libva libva-intel-media-driver
dnf5 -y install --allowerasing \
    ffmpeg ffmpeg-libs libavcodec libfdk-aac openh264 pipewire-libs-extra \
    libfreeaptx libbluray libbluray-utils intel-vaapi-driver

### Packages

PACKAGES=(
    # Universal Blue: ujust, image signatures, LUKS with a TPM or security key,
    # SELinux fixes, mounting of internal disks, setup on the first login, updates
    ublue-os-just ublue-os-signing ublue-os-luks ublue-os-selinux-workarounds
    ublue-os-media-automount-udev ublue-setup-services uupd
    clevis clevis-luks clevis-pin-tpm2

    # Boot health check, with automatic rollback
    greenboot greenboot-default-health-checks

    # Containers, virtual machines and development
    distrobox toolbox flatpak-spawn podman-machine ramalama udica
    qemu-kvm qemu-tools libvirt virt-manager edk2-ovmf ls-iommu lxc make
    code android-tools ccache git-subtree waypipe zsh python3-pip python3-tkinter
    bpftop bpftune bpfrag nicstat numactl sysprof tiptop
    cockpit-system cockpit-files cockpit-networkmanager cockpit-podman cockpit-storaged

    # Btrfs snapshots, maintenance and deduplication
    snapper btrfs-assistant btrfsmaintenance bees compsize

    # Security keys and Secure Boot
    pam-u2f pam_yubico pamu2fcfg yubikey-manager sbsigntools

    # Hardware and peripherals
    input-remapper libinput-utils linuxconsoletools libratbag-ratbagd solaar-udev
    openrgb-udev-rules i2c-tools lm_sensors iio-sensor-proxy ddcutil v4l-utils
    libcamera-gstreamer libcamera-tools pipewire-plugin-libcamera libcec
    libimobiledevice-utils usbmuxd usbip nvme-cli smartmontools f3 lshw powerstat
    evtest gdisk hexedit lsscsi

    # Audio filters
    ladspa-caps-plugins alsa-plugins-a52 pipewire-module-filter-chain-sofa
    pipewire-module-filter-chain-lv2

    # KDE and desktop
    krdc gnome-disk-utility plasma-browser-integration ksshaskpass icoutils
    webapp-manager xdg-native-messaging-proxy xdg-terminal-exec gvfs zenity wsdd
    fira-code-fonts twitter-twemoji-fonts google-noto-sans-balinese-fonts
    google-noto-sans-egyptian-hieroglyphs-fonts google-noto-sans-javanese-fonts
    google-noto-sans-sundanese-fonts tesseract-langpack-eng tesseract-langpack-por

    # Command line
    btop nvtop duf fastfetch fzf gum just msedit symlinks squashfs-tools
    tcpdump traceroute net-tools wireguard-tools openssl lsb_release
    lzip 7zip-standalone rar cabextract grub2-tools-extra
    wl-clipboard xdotool wmctrl ydotool xwininfo xhost xorg-x11-xauth yad
    libva-utils vulkan-tools intel-opencl clinfo kernel-tools
    fuse fuse-libs libxcrypt-compat openssl3-libs
)
dnf5 -y install --allowerasing "${PACKAGES[@]}"
rpm -q "${PACKAGES[@]}"

### Files

while read -r path; do
    [[ -n "$path" && "$path" != \#* ]] || continue
    # The first folders are Bazzite's own, the rest is the path in the system
    target=$(sed -E 's#^(overrides|dx|desktop/shared|desktop/kinoite|deck/shared)/#/#' <<<"$path")
    mkdir -p "$(dirname "$target")"
    cp -a --no-target-directory "$src/system_files/$path" "$target"
done </ctx/bazzite-files.txt

# Homebrew, installed on the first boot
cp -a /tmp/brew/. /
sed -Ei 's|secure_path = (.*)|secure_path = \1:/home/linuxbrew/.linuxbrew/bin|' /etc/sudoers
grep -q '^Defaults.*secure_path.*linuxbrew' /etc/sudoers
curl -fsSL --retry 3 https://raw.githubusercontent.com/ublue-os/bash-preexec/master/bash-preexec.sh \
    -o /usr/share/bash-prexec

# Flathub instead of Fedora's Flatpaks
mkdir -p /etc/flatpak/remotes.d
curl -fsSL --retry 3 https://dl.flathub.org/repo/flathub.flatpakrepo \
    -o /etc/flatpak/remotes.d/flathub.flatpakrepo

# Read by the scripts above
cat >/usr/share/ublue-os/image-info.json <<EOF
{
  "image-name": "bazzite-image",
  "image-vendor": "joserenatovicente",
  "image-ref": "ostree-image-signed:docker://ghcr.io/joserenatovicente/bazzite-image",
  "image-tag": "latest",
  "image-branch": "stable",
  "base-image-name": "kinoite",
  "fedora-version": "$(rpm -E %fedora)"
}
EOF

for name in 80-bazzite 81-bazzite-fixes 82-bazzite-apps 82-bazzite-beesd \
    82-bazzite-cockpit 83-bazzite-audio 84-bazzite-virt 90-bazzite-picker; do
    echo "import \"/usr/share/ublue-os/just/$name.just\"" >>/usr/share/ublue-os/justfile
done
# Fails if a command needs a file that was left out
just --justfile /usr/share/ublue-os/justfile --list >/dev/null

### Settings

# The package leaves its policy where bootc images must not have files
mv /usr/etc/containers/policy.json /etc/containers/policy.json
rm -rf /usr/etc

# Power profiles
for profile in power-saver=powersave balanced=balanced performance=throughput-performance; do
    sed -i "s/^$profile\$/$profile-bazzite/" /etc/tuned/ppd.conf
    grep -qx "$profile-bazzite" /etc/tuned/ppd.conf
done
sed -i 's/^balanced=balanced-battery$/balanced=balanced-battery-bazzite\npower-saver=powersave-battery-bazzite/' \
    /etc/tuned/ppd.conf
grep -qx 'balanced=balanced-battery-bazzite' /etc/tuned/ppd.conf

# "ujust regenerate-grub" on systems whose root is not a plain device
# shellcheck disable=SC2016
sed -i 's|grub_probe} --target=device /`|grub_probe} --target=device /sysroot`|g' \
    "$(command -v grub2-mkconfig)"

# The launcher passes an option that the program does not accept
# shellcheck disable=SC2016
sed -i 's/ --xdg-runtime=\\"${XDG_RUNTIME_DIR}\\"//g' /usr/bin/btrfs-assistant-launcher

# Wait longer for the graphics driver before showing the password screen
sed -i 's/^DeviceTimeout=.*/DeviceTimeout=15/' /usr/share/plymouth/plymouthd.defaults

### Services

# Lets rescue.target and emergency.target, chosen on the kernel command line, open a
# shell although the root account is locked, as in Universal Blue
generator=/usr/lib/systemd/system-generators/coreos-sulogin-force-generator
curl -fsSL --retry 3 -o "$generator" \
    https://raw.githubusercontent.com/coreos/fedora-coreos-config/5b87d9573300e7dd564db0d82a75b71aabec0ebd/overlay.d/05core/usr/lib/systemd/system-generators/coreos-sulogin-force-generator
chmod 0755 "$generator"

systemctl enable \
    bazzite-dx-groups.service \
    bazzite-flatpak-manager.service \
    bluetooth.service \
    brew-setup.service \
    greenboot-healthcheck.service \
    greenboot-set-rollback-trigger.service \
    input-remapper.service \
    ublue-os-media-automount.service \
    ublue-system-setup.service \
    uupd.timer
systemctl --global enable \
    bazzite-dynamic-fixes.service \
    podman.socket \
    ublue-user-setup.service

# iSCSI comes with libvirt and is not used. Remounting the root file system fails
# on composefs, which is always read-only.
ln -sf /dev/null /etc/NetworkManager/dispatcher.d/04-iscsi
systemctl mask iscsi.service systemd-remount-fs.service \
    fedora-atomic-desktop-appstream-cache-refresh.service
