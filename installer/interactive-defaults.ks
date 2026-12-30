# Defaults for the graphical installer. @PAYLOAD@ is filled in by the Containerfile:
# the image is embedded in the ISO, and later updates come from the registry.
bootc --source-imgref=containers-storage:@PAYLOAD@ --target-imgref=ghcr.io/joserenatovicente/bazzite-image:latest

# Without this, Anaconda opens the SSH port in the image's closed firewall zone
firewall --use-system-defaults

# LUKS is mandatory. No passphrase is stored here: Anaconda asks for it. There is
# deliberately no clearpart, so existing data is only erased if the user says so.
autopart --type=btrfs --encrypted --luks-version=luks2

# The installer still lets the user choose another layout, so check the result
# before anything is copied to the disk.
%pre-install --erroronfail --interpreter=/bin/bash
set -euo pipefail

# Anaconda only shows a generic error, so print the reason on the console too
refuse() {
    echo "ERROR: $1" >&2
    { echo "ERROR: $1" >/dev/console; } 2>/dev/null || true
    exit 1
}

require_luks() {
    if ! lsblk -nso TYPE "$1" | grep -x crypt >/dev/null; then
        refuse "$2 ($1) is not encrypted. LUKS is mandatory for this image."
    fi
}

# The physical disks behind a device
disks_of() {
    lsblk -nsro NAME,TYPE "$1" | awk '$2 == "disk" { print $1 }' | sort -u
}

mounts=$(findmnt -nlvo TARGET,SOURCE)
root_checked=0
root_disks=
boot_sources=()
while read -r target source; do
    # Anaconda mounts the new system below /mnt/sysimage and /mnt/sysroot, and
    # /mnt is a link to /var/mnt in the installer
    target=${target#/var}
    [[ "$source" == /dev/* && "$target/" =~ ^/mnt/sys(image|root)/ ]] || continue
    case "$target" in
        # The bootloader has to read these before the disk is unlocked
        /mnt/sys*/boot | /mnt/sys*/boot/*)
            boot_sources+=("$source")
            continue
            ;;
        /mnt/sysimage | /mnt/sysroot)
            root_checked=1
            root_disks=$(disks_of "$source")
            ;;
    esac
    require_luks "$source" "$target"
done <<<"$mounts"
if ((root_checked == 0)); then
    refuse "could not find the root filesystem to check its encryption."
fi

# An external disk must boot on its own, and the bootloader of another system
# must not be touched
for source in "${boot_sources[@]}"; do
    for disk in $(disks_of "$source"); do
        if ! grep -xF "$disk" <<<"$root_disks" >/dev/null; then
            refuse "$source is on $disk, but the system is on ${root_disks//$'\n'/ }. Keep the boot partitions on the same disk."
        fi
    done
done

swaps=$(swapon --show=NAME --noheadings)
while read -r swap; do
    [[ "$swap" == /dev/* && "$swap" != /dev/zram* ]] || continue
    require_luks "$swap" swap
done <<<"$swaps"
%end

# Bazzite signs its kernel with its own key. Ask the firmware to enroll it, so the
# system also starts with Secure Boot on. MokManager asks for the password on the
# first boot. Not fatal: the key only matters with Secure Boot.
%post --nochroot --interpreter=/bin/bash
key=/mnt/sysroot/etc/pki/akmods/certs/akmods-ublue.der
if mokutil --timeout -1 &&
    printf 'universalblue\nuniversalblue\n' | mokutil --import "$key"; then
    message="Secure Boot key enrollment requested"
else
    message="WARNING: could not request the Secure Boot key enrollment"
fi
echo "$message"
echo "$message" >/dev/console
%end

%post --erroronfail
# Anaconda picks text mode when it finds no login manager in the RPM database
systemctl set-default graphical.target
%end

# Anaconda leaves wrong SELinux labels on what it writes (accounts, hostname, time
# zone and home directories), and then rpm-ostreed does not start. Apply the labels
# of the installed system's own policy. setfiles, unlike restorecon, does not
# depend on the SELinux state of the installer.
%post --erroronfail --interpreter=/bin/bash
set -euo pipefail
setfiles -F -v /etc/selinux/targeted/contexts/files/file_contexts \
    /etc /var/home /var/roothome | tee /dev/console
%end

# Require the image's signature for updates. bootc looks for the deployment in
# /sysroot, which Anaconda does not mount for bootc installations.
%post --nochroot --erroronfail --interpreter=/bin/bash
set -euo pipefail
mount --bind /mnt/sysimage /mnt/sysroot/sysroot
trap 'umount /mnt/sysroot/sysroot' EXIT
chroot /mnt/sysroot bootc switch --mutate-in-place --enforce-container-sigpolicy --transport registry ghcr.io/joserenatovicente/bazzite-image:latest
%end
