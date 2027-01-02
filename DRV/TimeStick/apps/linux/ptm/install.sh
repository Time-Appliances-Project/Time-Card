#!/bin/bash
# Run explicitly on the Ubuntu host, outside Snap confinement.
set -euo pipefail
export PATH=/usr/sbin:/usr/bin:/sbin:/bin LC_ALL=C
umask 022
cd "$(dirname "$(readlink -f "$0")")"
if (( EUID != 0 )); then echo 'Run the host installer with sudo.' >&2; exit 1; fi
version=2.0.0
package=timestick-ptm
name=timestick_ptm_host
src=/usr/src/$package-$version
rule=/etc/udev/rules.d/86-ispcs-ptm.rules
kernel=$(uname -r)
test "$#" = 0 || { echo "No arguments expected." >&2; exit 1; }
for dep in dkms mokutil make cc udevadm modprobe modinfo; do
    command -v "$dep" >/dev/null || { echo "Missing $dep. See README.md." >&2; exit 1; }
done
test -f "/lib/modules/$kernel/build/Makefile" || { echo "Install linux-headers-$kernel first." >&2; exit 1; }
if [[ -f /etc/udev/rules.d/86-timestick-ptm.rules || -f /etc/systemd/system/timestick-ptm.service ]]; then
    echo 'Stop and retire the single-stick bench service before installing.' >&2
    exit 1
fi
if [[ -e /sys/module/timestick_ptm ]]; then echo 'End the temporary bench test first.' >&2; exit 1; fi
if [[ -e $rule ]] && ! cmp -s 86-ispcs-ptm.rules "$rule"; then
    echo "Existing udev rule differs. Review $rule first." >&2; exit 1
fi
udevadm verify 86-ispcs-ptm.rules
if [[ -d $src ]]; then
    for f in Makefile dkms.conf policy.h timestick_ptm_host.c; do
        cmp "$src/$f" "$f" || { echo "Conflicting driver sources in $src" >&2; exit 1; }
    done
else
    install -d -m755 "$src"
    install -m644 Makefile dkms.conf policy.h timestick_ptm_host.c "$src/"
fi
if [[ ! -e /var/lib/dkms/$package/$version/source ]]; then
    dkms add -m "$package" -v "$version"
fi
if [[ -e /sys/module/$name && $(cat /sys/module/$name/version) != "$version" ]]; then
    echo "Stop the previous driver before upgrading." >&2; exit 1
fi
dkms install -m "$package" -v "$version" -k "$kernel"
test "$(modinfo -F version "$name")" = "$version"
if grep -Fxq 'SecureBoot enabled' < <(mokutil --sb-state 2>/dev/null); then
    test -n "$(modinfo -F signer "$name")" || { echo 'DKMS did not sign this driver.' >&2; exit 1; }
fi
if ! modprobe "$name"; then
    echo 'Kernel refused the module. Check DKMS signing and enroll the host signing certificate if required. Keep Secure Boot enabled and rerun this installer after enrollment.' >&2
    exit 1
fi
test "$(cat /sys/module/$name/version)" = "$version"
install -m644 86-ispcs-ptm.rules "$rule"
udevadm control --reload
echo "Installed Time Stick PTM $version for $kernel. Compatible devices activate automatically."
