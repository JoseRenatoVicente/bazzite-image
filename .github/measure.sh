#!/bin/bash
# Temporary: report what takes space. Runs inside the image.
set -uo pipefail
mb() { awk '{s+=$1} END {printf "%d", s/1048576}'; }
echo "## TOTAL rpm MB: $(rpm -qa --qf '%{SIZE}\n' | mb) packages: $(rpm -qa | wc -l)"
echo "## du /usr"; du -xm --max-depth=3 /usr 2>/dev/null | awk '$1>=60' | sort -rn
echo "## du other"; du -xsm /etc /var /boot /opt /sysroot 2>/dev/null
echo "## big files"; find /usr -xdev -type f -size +60M -printf '%s %n %p\n' | sort -rn
echo "## top packages (MB name)"; rpm -qa --qf '%{SIZE} %{NAME}.%{ARCH}\n' | sort -rn | head -130 | awk '{printf "%d %s\n",$1/1048576,$2}'
echo "## added over base"
rpm -qa --qf '%{NAME}.%{ARCH} %{SIZE}\n' | sort > /tmp/now
join -v1 /tmp/now /m/base.txt > /tmp/added
echo "added: $(wc -l </tmp/added) pkgs $(awk '{print $2}' /tmp/added | mb) MB"
sort -k2 -rn /tmp/added | head -100 | awk '{printf "%d %s\n",$2/1048576,$1}'
try() {
    local label=$1; shift
    local found=() p
    for p in "$@"; do mapfile -t -O "${#found[@]}" found < <(rpm -qa --qf '%{NAME}.%{ARCH}\n' "$p"); done
    echo "### $label"
    [ "${#found[@]}" -gt 0 ] || { echo "none installed"; return; }
    dnf5 -C remove --assumeno "${found[@]}" 2>&1 | grep -vE '^$' | head -150
}
echo "## removals"
try vscode code
try android android-tools
try vms 'qemu*' 'libvirt*' virt-manager virt-install 'edk2-*'
try podman-machine podman-machine
try cockpit 'cockpit*'
try ramalama ramalama
try intel-compute intel-compute-runtime intel-opencl intel-level-zero clinfo intel-npu-driver intel-igc
try sysprof sysprof bpftune bpftop bpfrag tiptop
try webengine qt6-qtwebengine
try libreoffice-firefox 'libreoffice*' 'firefox*'
try kdepim 'akonadi*' 'mariadb*'
try cjk 'google-noto*cjk*' 'ibus*'
try fonts 'google-noto*' twitter-twemoji-fonts fira-code-fonts
try firmware amd-gpu-firmware nvidia-gpu-firmware atheros-firmware mt7xxx-firmware brcmfmac-firmware qcom-wwan-firmware libertas-firmware tiwilink-firmware nxpwireless-firmware iwlegacy-firmware
try wallpapers 'plasma-workspace-wallpapers' '*backgrounds*'
try printing 'cups*' 'hplip*' 'gutenprint*'
try access orca 'brltty' 'speech-dispatcher*' 'espeak-ng' 'liblouis*'
try langpacks glibc-all-langpacks
try devel 'gcc*' 'kernel-devel*' make ccache
try vmguests 'open-vm-tools*' 'virtualbox-guest*' 'hyperv*' spice-vdagent spice-webdavd qemu-guest-agent
try qemuuser 'qemu-user*'
echo "## extra"
du -xm --max-depth=4 /usr/lib/modules/* | sort -rn | head -25
find /usr/lib/modules -name '*.ko*' | sed 's/.*\.ko/ko/' | sort | uniq -c
ko=$(find /usr/lib/modules -name '*.ko' | head -1); [ -n "$ko" ] && { echo "$ko"; readelf -S "$ko" 2>/dev/null | grep -i debug | head -3; }
echo "locale keep en/pt MB: $(du -scm /usr/share/locale/{en,en_*,pt,pt_*} 2>/dev/null | tail -1)"
du -scm /usr/share/man /usr/share/doc /usr/share/locale /usr/share/info /usr/share/help 2>/dev/null
for p in llvm22-libs clang22-libs llvm-libs lld22-libs perl-libs onnxruntime x265-libs; do echo "== $p <- $(rpm -q --whatrequires $(rpm -q --provides $p | awk '{print $1}') 2>/dev/null | grep -v 'no package' | sort -u | tr '\n' ' ')"; done
