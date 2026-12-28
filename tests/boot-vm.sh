#!/bin/bash
# Install IMAGE (from the current user's podman storage) to a disk image and boot
# it with QEMU/UEFI. The checks are injected through systemd credentials, so the
# tested image is exactly the one that gets published.
set -euo pipefail

image=$1
work=$(mktemp -d -p "$PWD" _build_boot_vm.XXXXXX)
trap 'sudo rm -rf "$work"' EXIT

if ((UID != 0)); then
    podman save "$image" | sudo podman load
fi

truncate -s 40G "$work/disk.raw"
sudo podman run --rm --privileged --pid=host --pull=never \
    --security-opt label=disable \
    -v /dev:/dev \
    -v /var/lib/containers:/var/lib/containers \
    -v "$work:/output" \
    "$image" \
    bootc install to-disk --generic-image --via-loopback --skip-fetch-check \
    --filesystem btrfs --karg console=tty0 --karg console=ttyS0,115200 \
    /output/disk.raw

cat >"$work/check.sh" <<'CHECK'
exec >/dev/ttyS0 2>&1
result=PASS
check() {
    if "$@" >/dev/null; then
        echo "boot-test ok: $*"
    else
        echo "boot-test FAILED: $*"
        result=FAIL
    fi
}
echo
uname -r
systemctl --failed --no-legend --plain
systemctl --failed --no-legend --plain | while read -r unit _; do
    journalctl -b -u "$unit" --no-pager -n 15
done
check bootc status
check systemctl is-active display-manager.service
check systemctl is-active NetworkManager.service
check systemctl is-active podman.socket
check systemctl is-active systemd-modules-load.service
# Hibernation needs the base initramfs to be able to resume
check grep -x resume <(lsinitrd --mod "/usr/lib/modules/$(uname -r)/initramfs.img")
# The rpmdb must be readable on the read-only deployment without root
check runuser -u nobody -- rpm -q bash
# Hardening: check what is in effect, since the base may ship its own settings
is() { [[ "$("${@:2}")" == "$1" ]] || { echo "got: $("${@:2}")" >&2; return 1; }; }
check is closed firewall-cmd --get-default-zone
check is "" firewall-cmd --zone=closed --list-ports
check is "" firewall-cmd --zone=closed --list-services
check is closed firewall-cmd --get-zone-of-interface="$(ip -o route show default | awk '{print $5; exit}')"
while IFS='=' read -r key value; do
    key=${key// /}
    [[ -n "$key" && "$key" != \#* && "$key" != *'*'* ]] || continue
    check is "${value# }" sysctl -n "$key"
done </usr/lib/sysctl.d/90-bazzite-image-hardening.conf
for karg in init_on_alloc=1 init_on_free=1 slab_nomerge vsyscall=none iommu.strict=1; do
    check grep -w -- "$karg" /proc/cmdline
done
for unit in cups.service cups.socket cups.path geoclue.service passim.service; do
    check is masked systemctl show -P LoadState "$unit"
done
check grep pam_faillock /etc/pam.d/password-auth
check grep -E 'dns.quad9.net' <(resolvectl dns)
check grep -E '[+]DNSOverTLS' <(resolvectl dnsovertls; resolvectl status)
check systemctl is-active chronyd.service
check grep -F ntp.br <(chronyc -N sources)
check grep -E 'cloned-mac-address=stable' <(NetworkManager --print-config)
echo "boot-test result: $result"
systemctl poweroff --no-block
CHECK

cat >"$work/check.service" <<'UNIT'
[Unit]
Description=Boot test
DefaultDependencies=no
After=graphical.target
# Bazzite sets kernel arguments and reboots on the first boot. Do not run while
# that reboot is stopping services; the test starts again on the next boot.
Conflicts=shutdown.target
Before=shutdown.target
[Service]
Type=oneshot
ImportCredential=boot-test.script
ExecStart=/bin/bash %d/boot-test.script
UNIT

cat >"$work/dropin.conf" <<'UNIT'
[Unit]
Wants=boot-test.service
UNIT

credential() {
    printf 'type=11,value=io.systemd.credential.binary:%s=%s' "$1" "$(base64 -w0 "$2")"
}

cp /usr/share/OVMF/OVMF_VARS_4M.fd "$work/vars.fd"
status=0
sudo timeout 900 qemu-system-x86_64 \
    -machine q35,accel=kvm -cpu host -smp 4 -m 6G \
    -drive if=pflash,format=raw,readonly=on,file=/usr/share/OVMF/OVMF_CODE_4M.fd \
    -drive "if=pflash,format=raw,file=$work/vars.fd" \
    -drive "if=virtio,format=raw,file=$work/disk.raw" \
    -nic user,model=virtio-net-pci -device virtio-vga -display none \
    -smbios "$(credential boot-test.script "$work/check.sh")" \
    -smbios "$(credential systemd.extra-unit.boot-test.service "$work/check.service")" \
    -smbios "$(credential systemd.unit-dropin.graphical.target "$work/dropin.conf")" \
    -serial stdio </dev/null | tee "$work/console.log" || status=$?

if ! grep -q 'boot-test result: PASS' "$work/console.log"; then
    echo "ERROR: the image did not pass the boot test (QEMU status $status)" >&2
    exit 1
fi
