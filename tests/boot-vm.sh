#!/bin/bash
# Boot an image with QEMU/UEFI. The argument is an image in the current user's
# podman storage, which is first installed to a disk, or an installed raw disk
# (set LUKS_PASSPHRASE if it is encrypted, USB_DISK to attach it as a USB disk and
# SECURE_BOOT_KEY to turn Secure Boot on with that PEM key enrolled). The checks are injected through
# systemd credentials, so nothing in the tested image is changed.
set -euo pipefail

image=$1
work=$(mktemp -d -p "$PWD" _build_boot_vm.XXXXXX)
trap 'sudo rm -rf "$work"' EXIT

disk="$work/disk.raw"
if [[ -f "$image" ]]; then
    disk=$(realpath "$image")
else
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
fi

cat >"$work/check.sh" <<'CHECK'
# Not ttyS0: the login prompt takes that one over and hangs up its other users
exec >/dev/ttyS1 2>&1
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
done < <(cat /usr/lib/sysctl.d/90-bazzite-image-hardening.conf \
    /etc/sysctl.d/90-bazzite-image-memory.conf)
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
# Touchpad default as KDE reads it, for a user without their own settings
check is true runuser -u nobody -- env HOME=/nonexistent XDG_CONFIG_HOME=/nonexistent \
    QT_QPA_PLATFORM=offscreen \
    kreadconfig6 --file kcminputrc --group Libinput --group Defaults --group Touchpad \
    --key NaturalScroll
# Performance. intel_lpmd and the CPU boost need the real processor, so the VM can
# only show that the service is enabled.
check grep -F '[madvise]' /sys/kernel/mm/transparent_hugepage/enabled
check grep -F '[defer]' /sys/kernel/mm/transparent_hugepage/defrag
check grep -x 0 /sys/kernel/mm/transparent_hugepage/khugepaged/defrag
check is 5s systemctl show -P DefaultTimeoutStopUSec
check is DefaultTimeoutStopSec=5s bash -c \
    'systemd-analyze cat-config systemd/user.conf | grep ^DefaultTimeoutStopSec= | tail -n 1'
check is enabled systemctl is-enabled intel_lpmd.service
echo "thermald: $(systemctl is-enabled thermald.service 2>&1)"
# For information only: these depend on the network of the build machine
echo "DNS over TLS lookup:"
timeout 20 resolvectl query quad9.net
echo "NTS sources:"
chronyc -N authdata
mokutil --sb-state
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

# If the boot never gets to the checks, report what it is waiting for
cat >"$work/stuck.service" <<'UNIT'
[Unit]
Description=Boot test: report a stuck boot
DefaultDependencies=no
Conflicts=shutdown.target
Before=shutdown.target
[Service]
ExecStart=/bin/bash -c 'sleep 600; systemctl get-default; systemctl list-jobs --no-pager; systemctl --failed --no-pager'
StandardOutput=file:/dev/ttyS1
StandardError=inherit
UNIT

cat >"$work/stuck.conf" <<'UNIT'
[Unit]
Wants=boot-test-stuck.service
UNIT

credential() {
    printf 'type=11,value=io.systemd.credential.binary:%s=%s' "$1" "$(base64 -w0 "$2")"
}

extra=()
machine=q35,accel=kvm
code=/usr/share/OVMF/OVMF_CODE_4M.fd
if [[ -n "${SECURE_BOOT_KEY:-}" ]]; then
    # What MokManager does when the user confirms the key on the first boot
    virt-fw-vars --input /usr/share/OVMF/OVMF_VARS_4M.ms.fd --output "$work/vars.fd" \
        --add-mok 605dab50-e046-4300-abb6-3dd810dd8b23 "$SECURE_BOOT_KEY"
    code=/usr/share/OVMF/OVMF_CODE_4M.secboot.fd
    machine+=,smm=on
    extra+=(-global "driver=cfi.pflash01,property=secure,value=on")
else
    cp /usr/share/OVMF/OVMF_VARS_4M.fd "$work/vars.fd"
fi
if [[ -n "${USB_DISK:-}" ]]; then
    extra+=(-drive "if=none,id=disk,format=raw,file=$disk"
        -device qemu-xhci -device "usb-storage,drive=disk")
else
    extra+=(-drive "if=virtio,format=raw,file=$disk")
fi
if [[ -n "${LUKS_PASSPHRASE:-}" ]]; then
    extra+=(-smbios "type=11,value=io.systemd.credential:cryptsetup.passphrase=$LUKS_PASSPHRASE")
fi
status=0
sudo timeout 900 qemu-system-x86_64 \
    -machine "$machine" -cpu host -smp 4 -m 6G \
    -drive "if=pflash,format=raw,readonly=on,file=$code" \
    -drive "if=pflash,format=raw,file=$work/vars.fd" \
    -nic user,model=virtio-net-pci -device virtio-vga -display none \
    -smbios "$(credential boot-test.script "$work/check.sh")" \
    -smbios "$(credential systemd.extra-unit.boot-test.service "$work/check.service")" \
    -smbios "$(credential systemd.unit-dropin.graphical.target "$work/dropin.conf")" \
    -smbios "$(credential systemd.extra-unit.boot-test-stuck.service "$work/stuck.service")" \
    -smbios "$(credential systemd.unit-dropin.multi-user.target "$work/stuck.conf")" \
    "${extra[@]}" -serial stdio -serial "file:$work/result.log" </dev/null || status=$?

echo
sudo cat "$work/result.log"
if ! sudo grep -q 'boot-test result: PASS' "$work/result.log"; then
    echo "ERROR: the image did not pass the boot test (QEMU status $status)" >&2
    exit 1
fi
if [[ -n "${SECURE_BOOT_KEY:-}" ]] && ! sudo grep -q '^SecureBoot enabled' "$work/result.log"; then
    echo "ERROR: Secure Boot was not on during the test" >&2
    exit 1
fi
