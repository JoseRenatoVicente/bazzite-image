#!/bin/bash
# Install an image to an encrypted disk and test disk-lock and hibernation in
# QEMU/UEFI with an emulated TPM. Passwords are typed on the serial console, as a
# person would, so the unlock prompts of the image's own initramfs are tested.
set -euo pipefail

image=$1
work=$(mktemp -d -p "$PWD" _build_features_vm.XXXXXX)
loop=
cleanup() {
    sudo umount -R "$work/mnt" 2>/dev/null || true
    sudo cryptsetup close features-root 2>/dev/null || true
    [[ -z "$loop" ]] || sudo losetup -d "$loop" || true
    sudo rm -rf "$work"
}
trap cleanup EXIT

if ((UID != 0)) && ! sudo podman image exists "$image"; then
    podman save "$image" | sudo podman load
fi

echo "== Install to an encrypted disk"
# --generic-image also installs GRUB for BIOS, which needs the 1M partition
truncate -s 45G "$work/disk.raw"
sfdisk --quiet "$work/disk.raw" <<'PARTITIONS'
label: gpt
size=512M, type=uefi
size=2G, type=linux
size=1M, type=21686148-6449-6E6F-744E-656564454649
type=linux
PARTITIONS
loop=$(sudo losetup --find --show --partscan "$work/disk.raw")
sudo udevadm settle
sudo mkfs.vfat "${loop}p1" >/dev/null
sudo mkfs.ext4 -q "${loop}p2"
printf old-password | sudo cryptsetup luksFormat --batch-mode --type luks2 \
    --pbkdf-memory 262144 --key-file=- "${loop}p4"
printf old-password | sudo cryptsetup open --key-file=- "${loop}p4" features-root
sudo mkfs.btrfs -q /dev/mapper/features-root
mkdir "$work/mnt"
sudo mount /dev/mapper/features-root "$work/mnt"
sudo mkdir "$work/mnt/boot"
sudo mount "${loop}p2" "$work/mnt/boot"
sudo mkdir "$work/mnt/boot/efi"
sudo mount "${loop}p1" "$work/mnt/boot/efi"
luks=$(sudo blkid -s UUID -o value "${loop}p4")
root=$(sudo blkid -s UUID -o value /dev/mapper/features-root)
boot=$(sudo blkid -s UUID -o value "${loop}p2")
sudo podman run --rm --privileged --pid=host --pull=never \
    --security-opt label=disable \
    -v /dev:/dev -v /var/lib/containers:/var/lib/containers -v "$work/mnt:/target" \
    "$image" \
    bootc install to-filesystem --generic-image --skip-fetch-check \
    --root-mount-spec "UUID=$root" --boot-mount-spec "UUID=$boot" \
    --karg "rd.luks.uuid=luks-$luks" \
    --karg console=tty0 --karg console=ttyS0,115200 /target
sudo umount -R "$work/mnt"
sudo cryptsetup close features-root
sudo losetup -d "$loop"
loop=

# Runs in the guest on every boot, one stage at a time
cat >"$work/stages.sh" <<'STAGES'
exec >/dev/ttyS1 2>&1
tools=/usr/libexec/bazzite-image
state=/var/lib/features-test
mkdir -p "$state"
stage=$(cat "$state/stage" 2>/dev/null || echo enable)
fail() { echo "features-test FAILED ($stage): $*"; systemctl poweroff; exit 1; }
next() { echo "$1" >"$state/stage"; sync; echo "features-test ok: $stage"; }
luks=$(lsblk -nrpo NAME,FSTYPE | awk '$2 == "crypto_LUKS" { print $1 }')
opens() { printf '%s' "$1" | cryptsetup open --test-passphrase --key-file=- "$luks"; }

lock() {
    # Answer the last question with the key that was just shown
    local in out pid line
    coproc LOCK { $tools/disk-lock enable 2>&1; }
    pid=$LOCK_PID
    exec {in}>&"${LOCK[1]}" {out}<&"${LOCK[0]}"
    echo old-password >&"$in"
    while read -r line <&"$out"; do
        echo "$line"
        if [[ "$line" == "CHAVE DE RECUPERAÇÃO: "* ]]; then
            key=${line##* }
            echo "${key##*-}" >&"$in"
        fi
    done
    wait "$pid" || fail "disk-lock enable"
    exec {in}>&- {out}<&-
    systemd-cryptenroll "$luks"
    opens old-password && fail "the password still opens the disk without the TPM"
    opens "$key" || fail "the recovery key does not open the disk"
    echo "$key" >"$state/key"
    echo "RECOVERY=$key"
}

case "$stage" in
enable)
    lsinitrd --mod "/usr/lib/modules/$(uname -r)/initramfs.img" | grep -x tpm2-tss ||
        fail "the initramfs has no TPM support"
    recipes=$(ujust --list)
    for recipe in disk-lock hibernation ssh-tpm-key; do
        grep -w -- "$recipe" <<<"$recipes" || fail "ujust $recipe is missing"
    done
    $tools/disk-lock enable <<<"wrong" && fail "accepted a wrong password"
    ssh -G example.com | grep -x 'serveraliveinterval 15' || fail "ssh defaults"
    systemd-analyze --user verify /usr/lib/systemd/user/ssh-tpm-agent.socket
    lock
    $tools/hibernation enable || fail "hibernation enable"
    next hibernate
    systemctl reboot
    ;;
hibernate)
    cat /proc/cmdline
    # Runners differ: the kernel reads the TPM's generator on Intel but not on AMD
    grep -m1 'model name' /proc/cpuinfo
    grep tpm /sys/class/misc/hw_random/rng_current && fail "the TPM is still a random number source"
    $tools/hibernation status
    swapon --show=NAME --noheadings | grep -x /var/swap/swapfile || fail "swap is not active"
    [[ ! -e "$state/hibernated" ]] || fail "booted from scratch instead of resuming"
    touch "$state/hibernated" /run/features-marker
    sync
    systemctl hibernate || fail "systemctl hibernate"
    # Only a resumed system still has /run and gets to the next line
    sleep 30
    journalctl -b -u systemd-hibernate.service --no-pager | tail -n 20
    [[ -e /run/features-marker ]] || fail "marker"
    journalctl -b -k --no-pager | grep 'PM: hibernation: hibernation exit' ||
        fail "did not hibernate"
    journalctl -b -k --no-pager | grep 'tpm tpm0'
    printf 'old-password\n' | $tools/disk-lock disable || fail "disk-lock disable with the PIN"
    opens old-password || fail "the password does not open the disk"
    lock
    next wrong-pin
    systemctl poweroff
    ;;
wrong-pin)
    # Reaching this stage is the test: the driver got in with the recovery key
    next other-tpm
    systemctl poweroff
    ;;
other-tpm)
    $tools/hibernation disable || fail "hibernation disable"
    [[ ! -e /var/swap ]] || fail "swap file left behind"
    grep swapfile /etc/fstab && fail "fstab entry left behind"
    key=$(<"$state/key")
    printf '%s\nnew-password\nnew-password\n' "$key" | $tools/disk-lock disable ||
        fail "disk-lock disable with the recovery key"
    opens new-password || fail "the new password does not open the disk"
    opens "$key" && fail "the recovery key was left behind"
    next final
    systemctl poweroff
    ;;
final)
    grep -E 'tpm2-device|resume' /proc/cmdline && fail "kernel argument left behind"
    echo "features-test result: PASS"
    systemctl poweroff
    ;;
esac
STAGES

cat >"$work/stages.service" <<'UNIT'
[Unit]
Description=Feature test
DefaultDependencies=no
After=graphical.target
Conflicts=shutdown.target
Before=shutdown.target
[Service]
Type=oneshot
ImportCredential=features-test.script
ExecStart=/bin/bash %d/features-test.script
UNIT
printf '[Unit]\nWants=features-test.service\n' >"$work/dropin.conf"

cp /usr/share/OVMF/OVMF_VARS_4M.fd "$work/vars.fd"
sudo python3 tests/features_vm.py "$work"
