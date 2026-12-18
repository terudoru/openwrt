#!/bin/bash
# Test kernels only. No profile produces a sysupgrade image.
set -euo pipefail
export LC_ALL=C
profile=bbr3
pace_shift=0
if [[ ${1:-} == --relay ]]; then
    profile=relay
    shift
elif [[ ${1:-} == --relay-bbr3 ]]; then
    profile=relay3
    shift
elif [[ ${1:-} == --relay-margin ]]; then
    profile=relaypace
    shift
elif [[ ${1:-} == --relay-probeup ]]; then
    profile=relayprobeup
    shift
elif [[ ${1:-} == --relay-launch ]]; then
    profile=relaylaunch
    shift
elif [[ ${1:-} == --relay-ease ]]; then
    profile=relayease
    shift
elif [[ ${1:-} == --relay-rounds ]]; then
    profile=relayrounds
    shift
elif [[ ${1:-} == --relay-rttdip ]]; then
    profile=relayrttdip
    shift
elif [[ ${1:-} == --relay-pace-shift ]]; then
    profile=relayrttdip
    pace_shift=1
    shift
elif [[ ${1:-} == --relay-earlyup ]]; then
    profile=relayearlyup
    shift
elif [[ ${1:-} == --relay-softdown ]]; then
    profile=relaysoftdown
    shift
elif [[ ${1:-} == --relay-buffer20 ]]; then
    profile=relaybuffer20
    shift
elif [[ ${1:-} == --relay-rampback ]]; then
    profile=relayrampback
    shift
elif [[ ${1:-} == --relay-queue ]]; then
    profile=relayqueue
    shift
elif [[ ${1:-} == --relay-delay ]]; then
    profile=relaydelay
    shift
elif [[ ${1:-} == --relay-wire ]]; then
    profile=relaywire
    shift
elif [[ ${1:-} == --relay-ack ]]; then
    profile=relayack
    shift
elif [[ ${1:-} == --relay-gain ]]; then
    profile=relaygain
    shift
fi
if (( $# < 1 || $# > 2 )); then
    echo "usage: $0 [--relay|--relay-bbr3|--relay-gain|--relay-ack|--relay-margin|--relay-wire|--relay-probeup|--relay-delay|--relay-queue|--relay-launch|--relay-ease|--relay-rounds|--relay-rttdip|--relay-pace-shift|--relay-earlyup|--relay-softdown|--relay-buffer20|--relay-rampback] output-directory [cache-directory]" >&2
    exit 2
fi
here=$(cd "$(dirname "$0")" && pwd)
mkdir -p "$1"
out=$(realpath "$1")
cache=$(realpath -m "${2:-$out/downloads}")
mkdir -p "$cache"
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
cd "$work"
fetch() {
    local name=$1 sha=$2 url=$3
    if [[ ! -f "$cache/$name" ]]; then
        curl -fsSL --proto '=https' --retry 3 "$url" -o "$work/$name"
        echo "$sha  $work/$name" | sha256sum -c -
        mv "$work/$name" "$cache/$name"
    fi
    echo "$sha  $cache/$name" | sha256sum -c -
}

base=https://downloads.openwrt.org/releases/25.12.6/targets/x86/64
sdk=openwrt-sdk-25.12.6-x86-64_gcc-14.3.0_musl.Linux-x86_64.tar.zst
fs=openwrt-25.12.6-x86-64-generic-targz-rootfs.tar.gz
fetch "$sdk" 1864152619092e781fa36a401960c8e9ae42d6a364c44ee5f0b197ca5f3c0fcc "$base/$sdk"
fetch "$fs" d09cb68dd78a7f7b1c4ed788ad42162e07ec094b20f66b382cd4f91c9443970f "$base/$fs"
fetch openwrt-25.12.6.tar.gz f5ff8258572a82df960470608ceb025655a42bc94b8e7e2a77a4373db46263d9 \
    https://codeload.github.com/openwrt/openwrt/tar.gz/refs/tags/v25.12.6
fetch linux-6.12.112.tar.xz 164dc9d1f6c93c61a15e1f071c48379b467f2b17c469cce7223471968208ed03 \
    https://cdn.kernel.org/pub/linux/kernel/v6.x/linux-6.12.112.tar.xz
if [[ $profile == bbr3 ]]; then
    while read -r hash name; do
        commit=${name:3:40}
        fetch "$name" "$hash" "https://github.com/google/bbr/commit/$commit.patch"
    done <"$here/series.sha256"
fi

mkdir sdk
tar --zstd -xf "$cache/$sdk" --strip-components=1 -C sdk
tar xzf "$cache/openwrt-25.12.6.tar.gz"
tar xJf "$cache/linux-6.12.112.tar.xz"
kernel=$work/linux-6.12.112
ow=$work/openwrt-25.12.6
cd "$ow/target/linux"
cp -a generic/files/. "$kernel/"
for dir in generic/backport-6.12 generic/pending-6.12 generic/hack-6.12 x86/patches-6.12; do
    sh "$ow/scripts/patch-kernel.sh" "$kernel" "$dir" >>"$out/openwrt.log"
done
cd "$kernel"
if [[ $profile == bbr3 ]]; then
    # Preserve the exact OpenWrt preimage of the files touched by Google.
    mkdir "$work/before"
    while read -r hash name; do
        grep '^diff --git ' "$cache/$name" | cut -d' ' -f3 | cut -c3-
    done <"$here/series.sha256" | sort -u >"$work/files"
    while read -r file; do cp --parents "$file" "$work/before/"; done <"$work/files"
    while read -r hash name; do
        # Only context differs between Google 6.13.7 and the 6.12 TCP layout.
        case "$name" in
            12-*) sed -e '/^@@ -301,7 +301,8 /,+2c\@@ -285,3 +285,4 @@ struct tcp_sock {' \
                      -e '/^ \s*__cacheline_group_end(tcp_sock_write_txrx);/,+2c\ \t__be32\tpred_flags;' "$cache/$name" ;;
            14-*) sed 's/^ \ttcp_rack_update_reo_wnd(sk, &rs);$/ \ttcp_in_ack_event(sk, flag);/' "$cache/$name" ;;
            *) cat "$cache/$name" ;;
        esac | patch -p1 --fuzz=0 --batch --forward --no-backup-if-mismatch >>"$out/bbr.log"
    done <"$here/series.sha256"
    # Standalone patch for a matching, fully patched OpenWrt kernel tree.
    while read -r file; do
        diff -u --label "a/$file" --label "b/$file" "$work/before/$file" "$file" ||
            test $? -eq 1
    done <"$work/files" >"$work/bbr3.patch"
    (cd "$work/before" && patch --batch --fuzz=0 -p1 <"$work/bbr3.patch")
    while read -r file; do cmp "$work/before/$file" "$file"; done <"$work/files"
elif [[ $profile == relay3 || $profile == relaygain || $profile == relayack || $profile == relaypace || $profile == relaywire || $profile == relaydelay || $profile == relayrounds || $profile == relayrttdip || $profile == relaysoftdown || $profile == relayearlyup || $profile == relaybuffer20 || $profile == relayrampback || $profile == relayqueue || $profile == relaylaunch || $profile == relayease || $profile == relayprobeup ]]; then
    # Reuse only the exact backport produced by the isolated BBRv3 build.
    echo "060d6faee4f29e8bfe4273dbf84e4b62b5bbccd73b85604b4348e4cfced0437f  $cache/bbr3.patch" | sha256sum -c -
    patch --batch --forward --fuzz=0 -p1 <"$cache/bbr3.patch" >"$out/bbr.log"
    if [[ $profile == relaypace || $profile == relaywire || $profile == relaydelay || $profile == relayrounds || $profile == relayrttdip || $profile == relaysoftdown || $profile == relayearlyup || $profile == relaybuffer20 || $profile == relayrampback || $profile == relayqueue || $profile == relaylaunch || $profile == relayease || $profile == relayprobeup ]]; then
        patch --batch --forward --fuzz=0 -p1 <"$here/wan-margin.patch" >>"$out/bbr.log"
    fi
    if [[ $profile == relaydelay || $profile == relayrounds || $profile == relayrttdip || $profile == relaysoftdown || $profile == relayearlyup || $profile == relaybuffer20 || $profile == relayrampback || $profile == relayqueue || $profile == relaylaunch || $profile == relayease ]]; then
        patch --batch --forward --fuzz=0 -p1 <"$here/wan-delay.patch" >>"$out/bbr.log"
    fi
    if [[ $profile == relaylaunch || $profile == relayease ]]; then
        patch --batch --forward --fuzz=0 -p1 <"$here/wan-launch.patch" >>"$out/bbr.log"
    fi
    if [[ $profile == relayease ]]; then
        patch --batch --forward --fuzz=0 -p1 <"$here/wan-ease.patch" >>"$out/bbr.log"
    fi
    if [[ $profile == relayrounds ]]; then
        patch --batch --forward --fuzz=0 -p1 <"$here/wan-rounds.patch" >>"$out/bbr.log"
    fi
    if [[ $profile == relayrttdip || $profile == relaysoftdown || $profile == relayearlyup || $profile == relaybuffer20 || $profile == relayrampback ]]; then
        patch --batch --forward --fuzz=0 -p1 <"$here/wan-rttdip.patch" >>"$out/bbr.log"
    fi
    if [[ $profile == relaysoftdown ]]; then
        patch --batch --forward --fuzz=0 -p1 <"$here/wan-softdown.patch" >>"$out/bbr.log"
    fi
    if [[ $profile == relayearlyup ]]; then
        patch --batch --forward --fuzz=0 -p1 <"$here/wan-earlyup.patch" >>"$out/bbr.log"
    fi
    if [[ $profile == relaybuffer20 || $profile == relayrampback ]]; then
        patch --batch --forward --fuzz=0 -p1 <"$here/wan-buffer20.patch" >>"$out/bbr.log"
    fi
    if [[ $profile == relayrampback ]]; then
        patch --batch --forward --fuzz=0 -p1 <"$here/wan-rampback.patch" >>"$out/bbr.log"
    fi
    if [[ $profile == relayqueue ]]; then
        patch --batch --forward --fuzz=0 -p1 <"$here/wan-queue.patch" >>"$out/bbr.log"
    fi
    if [[ $profile == relayprobeup ]]; then
        patch --batch --forward --fuzz=0 -p1 <"$here/wan-probe-up.patch" >>"$out/bbr.log"
    fi
    if [[ $profile == relaywire || $profile == relaydelay || $profile == relayrounds || $profile == relayrttdip || $profile == relaysoftdown || $profile == relayearlyup || $profile == relaybuffer20 || $profile == relayrampback || $profile == relayqueue || $profile == relaylaunch || $profile == relayease || $profile == relayprobeup ]]; then
        patch --batch --forward --fuzz=0 -p1 <"$here/tbf-wire.patch" >>"$out/bbr.log"
    fi
    if [[ $profile == relayack ]]; then
        patch --batch --forward --fuzz=0 -p1 <"$here/wan-ack-gap.patch" >>"$out/bbr.log"
    fi
    if [[ $profile == relaygain ]]; then
        patch --batch --forward --fuzz=0 -p1 <"$here/wan-gain.patch" >>"$out/bbr.log"
    fi
fi

if (( pace_shift )); then
    patch --batch --forward --fuzz=0 -p1 <"$here/wan-pace-shift.patch" >>"$out/bbr.log"
    profile=relayshift
fi

export STAGING_DIR=$work/sdk/staging_dir/target-x86_64_musl
export PATH=$work/sdk/staging_dir/toolchain-x86_64_gcc-14.3.0_musl/bin:$PATH
export ARCH=x86_64 CROSS_COMPILE=x86_64-openwrt-linux-musl-
export KBUILD_BUILD_USER=local KBUILD_BUILD_HOST=openwrt-lab KBUILD_BUILD_VERSION=1
export KBUILD_BUILD_TIMESTAMP='2026-10-18 00:11:00 UTC'
cp "$work/sdk/build_dir/target-x86_64_musl/linux-x86_64/linux-6.12.112/.config" .config
scripts/config --set-str LOCALVERSION "-${profile}lab" -e TCP_CONG_BBR -e NET_SCH_FQ \
    -e NET_SCH_NETEM -e VETH -e INET6_TUNNEL -e IPV6_TUNNEL -e INET_TUNNEL \
    -e NET_IP_TUNNEL -e DEBUG_INFO_NONE -d DEBUG_INFO_DWARF_TOOLCHAIN_DEFAULT \
    -d DEBUG_INFO_DWARF4 -d DEBUG_INFO_DWARF5 -d DEBUG_INFO_BTF \
    -d DEBUG_INFO_REDUCED -d DEBUG_INFO_SPLIT -e RD_GZIP
if [[ $profile == relay* ]]; then
    scripts/config -e NETFILTER_NETLINK -e NF_DEFRAG_IPV4 -e NF_DEFRAG_IPV6 -e NF_CONNTRACK \
        -e NF_NAT -e NF_TABLES -e NFT_REDIR -e NFT_NAT -e NFT_CT -e NFT_FIB -e NFT_FIB_IPV4 \
        -e NFT_FIB_IPV6 -e NFT_FIB_INET -e NET_SCH_TBF -e LIBCRC32C -e NET_SCH_HTB
fi
make olddefconfig
make -j"${JOBS:-4}" bzImage
if [[ $profile == relay* ]]; then
    cp .config "$out/kernel-config-lab"
    cp arch/x86/boot/bzImage "$out/bzImage-$profile-lab"
    cd "$out"
    sha256sum "bzImage-$profile-lab" kernel-config-lab >SHA256SUMS
    exit 0
fi
make -j"${JOBS:-4}" drivers/net/ethernet/mellanox/mlx5/core/ \
    drivers/net/ethernet/intel/ixgbe/ drivers/net/wireguard/ \
    net/netfilter/ net/ipv4/netfilter/ net/ipv6/netfilter/
for obj in drivers/net/ethernet/mellanox/mlx5/core/mlx5_core.o \
           drivers/net/ethernet/intel/ixgbe/ixgbe.o drivers/net/wireguard/wireguard.o \
           net/netfilter/nf_tables.o; do
    test -s "$obj"
done
bash "$here/verify-vm.sh" arch/x86/boot/bzImage "$cache/$fs" | tee "$work/verification.log"
cp "$work/bbr3.patch" "$work/verification.log" "$out/"
cp .config "$out/kernel-config-lab"
cp arch/x86/boot/bzImage "$out/bzImage-bbr3-lab"
cd "$out"
sha256sum bzImage-bbr3-lab kernel-config-lab bbr3.patch verification.log >SHA256SUMS
