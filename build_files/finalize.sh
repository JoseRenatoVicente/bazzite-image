#!/bin/bash
# Last steps of the build, after every package change
set -euox pipefail

### Repositories

# Only Fedora's own repositories, which are not in /etc, stay enabled. rpm-ostree
# ignores the overrides that "dnf5 config-manager" writes, so edit the files.
sed -i 's/^enabled=1$/enabled=0/' /etc/yum.repos.d/*.repo
rm -rf /etc/dnf/repos.override.d
dnf5 versionlock clear

### Accounts

# System accounts belong in /usr/lib. Existing installations keep their own
# /etc/passwd and /etc/group and would never get the ones added there.
move_accounts() {
    local name=$1 shadow=$2 keep=$3 entries
    entries=$(grep -vE "^($keep):" "/etc/$name" || true)
    [[ -n "$entries" ]] || return 0
    printf '%s\n' "$entries" >>"/usr/lib/$name"
    grep -E "^($keep):" "/etc/$name" >"/tmp/$name"
    cat "/tmp/$name" >"/etc/$name"
    while IFS=: read -r entry _; do
        sed -i "/^$entry:/d" "/etc/$shadow"
    done <<<"$entries"
}
move_accounts passwd shadow root
move_accounts group gshadow 'root|wheel'
rm -f /etc/.pwd.lock /etc/{passwd,group,shadow,gshadow,subuid,subgid}-

### Initramfs

kernel=$(rpm -q --qf '%{EVR}.%{ARCH}' kernel-core)
DRACUT_NO_XATTR=1 dracut --force --no-hostonly --reproducible --zstd --add fido2 \
    --kver "$kernel" "/usr/lib/modules/$kernel/initramfs.img"
chmod 0600 "/usr/lib/modules/$kernel/initramfs.img"

### Cleanup

# Nothing in these folders reaches an installed system. The cache folders are
# mounted only during the build.
find /var -mindepth 1 -maxdepth 1 ! -name cache ! -name log -exec rm -rf {} +
mkdir -p /var/tmp
chmod 1777 /var/tmp
rm -rf /run/dnf /run/selinux-policy
find /boot -mindepth 1 -delete

# rpm-ostree compares against this copy of the package database, which still
# describes the base: https://github.com/coreos/rpm-ostree/issues/4554
for file in rpmdb.sqlite rpmdb.sqlite-shm rpmdb.sqlite-wal; do
    if [[ -f "/usr/share/rpm/$file" && -f "/usr/lib/sysimage/rpm-ostree-base-db/$file" ]]; then
        ln -f "/usr/share/rpm/$file" "/usr/lib/sysimage/rpm-ostree-base-db/$file"
    fi
done
