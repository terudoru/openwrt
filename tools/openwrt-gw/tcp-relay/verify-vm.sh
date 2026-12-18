#!/bin/sh
# Run in disposable privileged Alpine Podman when the host kernel lacks nft
# features. /out/relay-openwrt.tar.gz holds the OpenWrt test rootfs.
set -eu
apk add --no-cache qemu-system-x86_64 linux-virt
mkdir -p /guest/bin /guest/usr /guest/openwrt /guest/dev /guest/proc /guest/sys
cp -a /lib /guest/
cp -a /usr/lib /guest/usr/
cp -L /bin/busybox /bin/kmod /guest/bin/
tar -xzf /out/relay-openwrt.tar.gz -C /guest/openwrt
mkdir -p /guest/openwrt/dev /guest/openwrt/proc /guest/openwrt/sys /guest/openwrt/tmp /guest/openwrt/w
cp /w/build.sh /w/tcp-relay /w/tcp-relay.init /w/tcp-relay.config /w/verify.sh /guest/openwrt/w/
chmod 1777 /guest/openwrt/tmp
mknod /guest/dev/console c 5 1
cat > /guest/init <<'EOF'
#!/bin/busybox sh
set -eu
/bin/busybox --install -s /bin
ln -sf kmod /bin/modprobe
mkdir -p /sbin
ln -sf /bin/modprobe /sbin/modprobe
mount -t proc proc /proc
mount -t sysfs sysfs /sys
mount -t devtmpfs devtmpfs /dev
mount --bind /openwrt /openwrt
mount --bind /dev /openwrt/dev
mount --bind /sys /openwrt/sys
uname -r
for module in veth nft_chain_nat nft_ct nft_redir nft_fib_inet nft_reject_inet; do
	/bin/modprobe "$module"
done
status=0
unshare -m -n -p -f chroot /openwrt /bin/sh -ec 'mount -t proc proc /proc; sh /w/verify.sh' || status=$?
echo "tcp-relay integration exit=$status"
poweroff -f
EOF
chmod 755 /guest/init
(cd /guest; find . | cpio -o -H newc | gzip -1 > /tmp/relay-initramfs.gz)
timeout 180 qemu-system-x86_64 -accel kvm -accel tcg -smp 2 -m 1536 \
	-nodefaults -nographic -serial stdio -monitor none -nic none -no-reboot \
	-kernel /boot/vmlinuz-virt -initrd /tmp/relay-initramfs.gz \
	-append 'console=ttyS0 rdinit=/init quiet panic=1' > /tmp/relay-vm.log 2>&1 ||
	{ cat /tmp/relay-vm.log; exit 1; }
cat /tmp/relay-vm.log
grep -q 'tcp-relay integration exit=0' /tmp/relay-vm.log
