# Defaults for the graphical installer. @PAYLOAD@ is filled in by the Containerfile:
# the image is embedded in the ISO, and later updates come from the registry.
bootc --source-imgref=containers-storage:@PAYLOAD@ --target-imgref=ghcr.io/joserenatovicente/bazzite-image:latest

# LUKS is mandatory. No passphrase is stored here: Anaconda asks for it. There is
# deliberately no clearpart, so existing data is only erased if the user says so.
autopart --type=btrfs --encrypted --luks-version=luks2

# The installer still lets the user choose another layout, so check the result
# before anything is copied to the disk.
%pre-install --erroronfail --interpreter=/bin/bash
set -euo pipefail

require_luks() {
    if ! lsblk -nso TYPE "$1" | grep -x crypt >/dev/null; then
        echo "ERROR: $2 ($1) is not encrypted. LUKS is mandatory for this image." >&2
        exit 1
    fi
}

mounts=$(findmnt -nlvo TARGET,SOURCE)
root_checked=0
while read -r target source; do
    # Anaconda mounts the new system below /mnt/sysimage and /mnt/sysroot
    [[ "$source" == /dev/* && "$target/" =~ ^/mnt/sys(image|root)/ ]] || continue
    case "$target" in
        # The bootloader has to read these before the disk is unlocked
        /mnt/sys*/boot | /mnt/sys*/boot/*) continue ;;
        /mnt/sysimage | /mnt/sysroot) root_checked=1 ;;
    esac
    require_luks "$source" "$target"
done <<<"$mounts"
if ((root_checked == 0)); then
    echo "ERROR: could not find the root filesystem to check its encryption." >&2
    exit 1
fi

swaps=$(swapon --show=NAME --noheadings)
while read -r swap; do
    [[ "$swap" == /dev/* && "$swap" != /dev/zram* ]] || continue
    require_luks "$swap" swap
done <<<"$swaps"
%end

%post --erroronfail
bootc switch --mutate-in-place --enforce-container-sigpolicy --transport registry ghcr.io/joserenatovicente/bazzite-image:latest
%end
