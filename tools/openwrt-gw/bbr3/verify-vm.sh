#!/bin/bash
# No disk, external NIC, production settings or stock kernel modules in the VM.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
kernel=$(realpath "$1")
rootfs=$(realpath "$2")
echo "d09cb68dd78a7f7b1c4ed788ad42162e07ec094b20f66b382cd4f91c9443970f  $rootfs" | sha256sum -c -
out=$(mktemp -d)
trap 'rm -rf -- "$out"' EXIT
cd "$out"
mkdir -p guest/{dev,proc,sys,run,test/lib,tmp}
tar --no-same-owner --exclude='lib/modules' -xzf "$rootfs" -C guest
test ! -d guest/lib/modules
# The host iproute2 has namespace and tunnel support. Keep glibc out of /lib.
ipbin=$(command -v ip)
cp -L "$ipbin" guest/test/ip
ldd "$ipbin" | awk '{for(i=1;i<=NF;i++)if($i~/^\//)print $i}' |
    while read -r lib; do cp -L "$lib" guest/test/lib/; done
"${CROSS_COMPILE}gcc" -O2 -Wall -Wextra -Werror -static "$here/probe.c" -o guest/test/probe
cat >guest/init <<'INIT'
#!/bin/sh
set -eu
export PATH=/usr/sbin:/usr/bin:/sbin:/bin
trap 'echo LAB-FAILED; /bin/busybox poweroff -f' EXIT
test -c /dev/null || mknod /dev/null c 1 3
mount -t proc proc /proc
mount -t sysfs sysfs /sys
mkdir -p /var/run/netns /run/netns /etc/netns
. /etc/openwrt_release
echo "guest $DISTRIB_RELEASE $DISTRIB_TARGET $(uname -r)"
test "$DISTRIB_RELEASE" = 25.12.6
test "$(uname -r)" = 6.12.112-bbr3lab
echo bbr >/proc/sys/net/ipv4/tcp_congestion_control
ip() { /test/lib/ld-linux-x86-64.so.2 --library-path /test/lib /test/ip "$@"; }
ip netns add peer
ip link add vleft type veth peer name vright netns peer
ip link set lo up
ip -n peer link set lo up
ip link set vleft up
ip -n peer link set vright up
ip -6 addr add 2001:db8::1/64 dev vleft nodad
ip -n peer -6 addr add 2001:db8::2/64 dev vright nodad
ip netns exec peer /bin/sh -c 'echo bbr >/proc/sys/net/ipv4/tcp_congestion_control'
ip -6 tunnel add mape mode ipip6 local 2001:db8::1 remote 2001:db8::2 dev vleft
ip -n peer -6 tunnel add mape mode ipip6 local 2001:db8::2 remote 2001:db8::1 dev vright
# Only IPv4 can travel inside these tunnels. Keep IPv6 on the outer pair.
echo 1 >/proc/sys/net/ipv6/conf/mape/disable_ipv6
ip netns exec peer /bin/sh -c 'echo 1 >/proc/sys/net/ipv6/conf/mape/disable_ipv6'
ip link set dev mape mtu 1460 up
ip -n peer link set dev mape mtu 1460 up
ip addr add 192.0.2.1/30 dev mape
ip -n peer addr add 192.0.2.2/30 dev mape
ip -s link show mape
for addr in 2001:db8::2 192.0.2.2; do
    ip netns exec peer /test/probe listen "$addr" &
    peer=$!
    sleep 1
    /test/probe connect "$addr"
    wait "$peer"
done
ip -s link show mape
ip -n peer -s link show mape
for key in rx_errors tx_errors rx_dropped tx_dropped; do
    test "$(cat /sys/class/net/mape/statistics/$key)" = 0
    test "$(ip netns exec peer cat /sys/class/net/mape/statistics/$key)" = 0
done
for key in rx_bytes tx_bytes; do
    test "$(cat /sys/class/net/mape/statistics/$key)" -ge 33554432
    test "$(ip netns exec peer cat /sys/class/net/mape/statistics/$key)" -ge 33554432
done
echo LAB-PASS
trap - EXIT
/bin/busybox poweroff -f
INIT
chmod +x guest/init
(cd guest && find . -print0 | cpio --null --quiet -o -H newc --owner=0:0 | gzip -1 > ../initramfs.gz)
timeout 120 qemu-system-x86_64 -accel kvm -accel tcg -smp 2 -m 768 \
    -nodefaults -nographic -no-reboot -serial stdio -monitor none -nic none \
    -kernel "$kernel" -initrd initramfs.gz \
    -append 'console=ttyS0 rdinit=/init quiet panic=1' </dev/null >guest.log 2>&1 ||
    { cat guest.log; exit 1; }
tr -d '\r' <guest.log
grep -q '^LAB-PASS' guest.log
test "$(grep -c '^verified .* BBRv3 32MiB each way' guest.log)" = 4
! grep -Eq 'LAB-FAILED|Kernel panic|Oops:|BUG:|WARNING: CPU:' guest.log || exit 1
