#!/bin/bash
# Install from ISO in QEMU/UEFI using its own kickstart. The encrypted layout has
# to produce a LUKS disk, and an unencrypted one has to be refused.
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
firstboot --disable
zerombr
clearpart --all --initlabel
poweroff
KS
grep -q '^autopart .*--encrypted' "$work/shipped.ks"
sed '/^autopart /s/$/ --passphrase=boot-test/' "$work/shipped.ks" |
    cat "$work/answers.ks" - >"$work/http/encrypted.ks"
sed '/^autopart /c autopart --type=btrfs' "$work/shipped.ks" |
    cat "$work/answers.ks" - >"$work/http/plain.ks"
python3 -m http.server 8000 --bind 127.0.0.1 --directory "$work/http" &
server=$!

install() {
    truncate -s 40G "$work/$1.raw"
    cp /usr/share/OVMF/OVMF_VARS_4M.fd "$work/vars.fd"
    sudo timeout "$2" qemu-system-x86_64 \
        -machine q35,accel=kvm -cpu host -smp 4 -m 8G \
        -drive if=pflash,format=raw,readonly=on,file=/usr/share/OVMF/OVMF_CODE_4M.fd \
        -drive "if=pflash,format=raw,file=$work/vars.fd" \
        -drive "if=virtio,format=raw,file=$work/$1.raw" \
        -cdrom "$iso" -nic user,model=virtio-net-pci -display none -no-reboot \
        -kernel "$work/vmlinuz" -initrd "$work/initrd.img" \
        -append "$kargs ip=dhcp inst.ks=http://10.0.2.2:8000/$1.ks inst.cmdline console=ttyS0,115200" \
        -serial stdio </dev/null | tee "$work/$1.log" || true
}

echo "== An unencrypted layout must be refused"
install plain 600
grep -q 'LUKS is mandatory for this image' "$work/plain.log"
rm "$work/plain.raw"

echo "== The default layout must be encrypted"
install encrypted 2400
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
sudo umount "$work/mnt"
sudo cryptsetup close boot-test-root
sudo losetup -d "$loop"
loop=

echo "== The installed system must unlock and boot"
LUKS_PASSPHRASE=boot-test tests/boot-vm.sh "$work/encrypted.raw"
echo "ISO installation OK"
