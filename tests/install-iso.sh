#!/bin/bash
# Install from ISO in QEMU/UEFI using its own kickstart, to an external USB disk
# in a computer whose internal disk has Windows. The encrypted layout has to
# produce a LUKS disk, an unencrypted one has to be refused, and the internal disk
# must not change. The external disk then has to boot alone, with Secure Boot on.
set -euo pipefail

iso=$(realpath "$1")
work=$(mktemp -d -p "$PWD" _build_install_iso.XXXXXX)
server=
loop=
cleanup() {
    [[ -z "$server" ]] || kill "$server" || true
    sudo umount "$work/mnt" 2>/dev/null || true
    sudo cryptsetup close boot-test-root 2>/dev/null || true
    [[ -z "$loop" ]] || sudo losetup -d "$loop" || true
    sudo rm -rf "$work"
}
trap cleanup EXIT

mkdir "$work/http" "$work/mnt"
xorriso -osirrox on -indev "$iso" -find / -name grub.cfg
xorriso -osirrox on -indev "$iso" \
    -extract /images/pxeboot/vmlinuz "$work/vmlinuz" \
    -extract /images/pxeboot/initrd.img "$work/initrd.img" \
    -extract /EFI/BOOT/grub.cfg "$work/grub.cfg"
chmod -R u+w "$work"
cat "$work/grub.cfg"
# Same kernel arguments as the ISO menu, in text mode on the serial console
kargs=$(awk '$1 ~ /^linux/ { $1 = $2 = ""; print; exit }' "$work/grub.cfg" |
    sed -E 's/\b(inst\.graphical|quiet|rhgb)\b//g')
[[ "$kargs" == *LABEL=* ]]

# The kickstart as shipped in the installer image
sudo podman run --rm --pull=never localhost/bazzite-image-installer:latest \
    cat /usr/share/anaconda/interactive-defaults.ks |
    tee "$work/shipped.ks"

# What a person would answer on screen. The rest is the shipped kickstart.
cat >"$work/answers.ks" <<'KS'
lang pt_BR.UTF-8
keyboard br
timezone America/Sao_Paulo
rootpw --lock
user --name=tester --groups=wheel --password=boot-test --plaintext
firstboot --disable
ignoredisk --only-use=sda
zerombr
clearpart --all --initlabel --drives=sda
poweroff
KS
grep -q '^autopart .*--encrypted' "$work/shipped.ks"
sed '/^autopart /s/$/ --passphrase=boot-test/' "$work/shipped.ks" |
    cat "$work/answers.ks" - >"$work/http/encrypted.ks"
sed '/^autopart /c autopart --type=btrfs' "$work/shipped.ks" |
    cat "$work/answers.ks" - >"$work/http/plain.ks"
python3 -m http.server 8000 --bind 127.0.0.1 --directory "$work/http" &
server=$!

# A stand-in for the internal disk with Windows
truncate -s 2G "$work/internal.raw"
sfdisk --quiet "$work/internal.raw" <<'PARTITIONS'
label: gpt
size=260M, type=uefi, name="EFI system partition"
type=EBD0A0A2-B9E5-4433-87C0-68B6B72699C7, name="Basic data partition"
PARTITIONS
mkfs.vfat -F 16 --offset 2048 "$work/internal.raw" 262144 >/dev/null
internal_hash=$(sha256sum <"$work/internal.raw")

install() {
    truncate -s 40G "$work/$1.raw"
    # Firmware that supports Secure Boot, without keys, so it is off
    cp /usr/share/OVMF/OVMF_VARS_4M.fd "$work/vars.fd"
    sudo timeout "$2" qemu-system-x86_64 \
        -machine q35,smm=on,accel=kvm -cpu host -smp 4 -m 8G \
        -global driver=cfi.pflash01,property=secure,value=on \
        -drive if=pflash,format=raw,readonly=on,file=/usr/share/OVMF/OVMF_CODE_4M.secboot.fd \
        -drive "if=pflash,format=raw,file=$work/vars.fd" \
        -drive "if=virtio,format=raw,file=$work/internal.raw" \
        -drive "if=none,id=external,format=raw,file=$work/$1.raw" \
        -device qemu-xhci -device usb-storage,drive=external \
        -cdrom "$iso" -nic user,model=virtio-net-pci -display none -no-reboot \
        -kernel "$work/vmlinuz" -initrd "$work/initrd.img" \
        -append "$kargs ip=dhcp inst.ks=http://10.0.2.2:8000/$1.ks inst.cmdline console=ttyS0,115200" \
        -serial stdio </dev/null | tee "$work/$1.log" || true
    if [[ "$(sha256sum <"$work/internal.raw")" != "$internal_hash" ]]; then
        echo "ERROR: the installer changed the internal disk" >&2
        exit 1
    fi
}

echo "== An unencrypted layout must be refused"
install plain 600
grep -q 'LUKS is mandatory for this image' "$work/plain.log"
rm "$work/plain.raw"

echo "== The default layout must be encrypted"
install encrypted 2400
grep -q 'Secure Boot key enrollment requested' "$work/encrypted.log"
# The disk can boot even if the installer stopped halfway through its last steps
if grep -q 'The installer will now terminate' "$work/encrypted.log"; then
    echo "ERROR: the installer stopped with an error" >&2
    exit 1
fi
loop=$(sudo losetup --find --show --partscan "$work/encrypted.raw")
sudo udevadm settle
lsblk -o NAME,FSTYPE,SIZE "$loop"
luks=$(lsblk -nrpo NAME,FSTYPE "$loop" | awk '$2 == "crypto_LUKS" { print $1 }')
[[ -n "$luks" ]]
printf boot-test | sudo cryptsetup open --key-file=- "$luks" boot-test-root
sudo mount -o ro,subvol=root /dev/mapper/boot-test-root "$work/mnt"
sudo test -d "$work/mnt/ostree/deploy"
default=$(sudo find "$work/mnt/ostree/deploy" -mindepth 7 -maxdepth 7 \
    -path '*/etc/systemd/system/default.target' -printf '%l\n')
echo "Default target: $default"
[[ "$default" == */graphical.target ]]
origin=$(sudo find "$work/mnt/ostree/deploy" -mindepth 3 -maxdepth 3 -name '*.origin' \
    -exec cat {} +)
echo "$origin"
grep -q '^container-image-reference=ostree-image-signed:.*ghcr.io/' <<<"$origin"
key=$(sudo find "$work/mnt/ostree/deploy" -mindepth 8 -maxdepth 8 \
    -path '*.0/etc/pki/akmods/certs/akmods-ublue.der')
sudo openssl x509 -inform der -in "$key" -out "$work/mok.pem"
# Wrong SELinux labels on these stop rpm-ostreed and the KDE wallet
check_label() {
    local label
    label=$(sudo getfattr --only-values -n security.selinux "$1" | tr -d '\0')
    echo "$1: $label"
    [[ "$label" == *":$2:"* ]]
}
etc=$(sudo find "$work/mnt/ostree/deploy" -mindepth 4 -maxdepth 4 -path '*.0/etc')
check_label "$etc/passwd" passwd_file_t
check_label "$etc/shadow" shadow_t
sudo umount "$work/mnt"
# The home directories can be in their own subvolume, so look from the top
sudo mount -o ro,subvolid=5 /dev/mapper/boot-test-root "$work/mnt"
home=$(sudo find "$work/mnt" -maxdepth 6 -type d -name tester -path '*home/*')
check_label "$home" user_home_dir_t
sudo umount "$work/mnt"
sudo cryptsetup close boot-test-root
sudo losetup -d "$loop"
loop=

echo "== The external disk must unlock and boot alone, with Secure Boot"
LUKS_PASSPHRASE=boot-test USB_DISK=1 SECURE_BOOT_KEY="$work/mok.pem" \
    tests/boot-vm.sh "$work/encrypted.raw"
echo "ISO installation OK"
