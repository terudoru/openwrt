# OpenWrt 25.12.6 の WAN 高速化試験

このフォークの `wan-lab` ブランチは、x86/64 の OpenWrt で BBRv3 と透過 TCP リレーを組み合わせて試すためのものです。通常の OpenWrt ビルドと分けてあり、`make` だけでは試験用の変更は有効になりません。生成するカーネルは隔離 VM 専用です。

[上流の v25.12.6](https://github.com/openwrt/openwrt/tree/v25.12.6) を基準に、Linux 6.12.112 と OpenWrt の SDK を固定しています。[ビルドスクリプト](bbr3/build-lab.sh)は SDK、rootfs、OpenWrt と Linux のソースをそれぞれハッシュで検証して作業ディレクトリに展開します。作業ツリー内の未コミットのカーネル変更は取り込みません。

## 上下同時の下りを改善した条件

[試験用カーネル](bbr3/wan-pace-shift.patch)は、仮想ルーターの WAN 側で上りの各接続が 64 KiB を送ってから 16 MiB に達するまで、送信待ちのデータ量に余裕を持たせます。その後は標準の値に戻します。リレーに固定の帯域上限は設けていません。

| 64 組の比較 | 標準 | 16 MiB 案 |
|---|---:|---:|
| 下り中央値 | 9.0345 Gb/s | 9.0553 Gb/s |
| 上り中央値 | 8.9594 Gb/s | 8.9553 Gb/s |
| 下り 9 Gb/s 以上 | 46 回 | 52 回 |

下りは 45 組、上下ともに速くなったのは 16 組でした。仮想回線は上下各 10 Gb/s、往復 15 ms です。各方向に IPv4 over IPv6 と IPv6 を 4 本ずつ 10 秒間流した結果です。実回線や物理 NIC の性能はこの測定からは分かりません。[測定方法と全比較](tcp-relay/README.md)に起動順、再測定、除外した試行も記録しています。

## BBRv3の隔離試験

Debian 12 x86_64、Go 1.23 以降、KVM、ゲスト用の 8 vCPU と 9 GiB のメモリを用意します。リポジトリのルートから Bash で実行してください。ビルド時にネットワークを使い、QEMU は外部 NIC を付けずに起動します。

```bash
sudo apt-get install build-essential bc bison flex libelf-dev libssl-dev pkg-config gawk \
    curl ca-certificates xz-utils zstd patch perl python3 cpio iproute2 qemu-system-x86 \
    ethtool file rsync kmod libncurses-dev
```

```bash
set -euo pipefail
lab=tools/openwrt-gw
out="$PWD/output/relay-replay"
mkdir -p "$out/downloads"
cp "$lab/bbr3/bbr3.patch" "$out/downloads/"
bash "$lab/bbr3/build-lab.sh" --relay-pace-shift "$out/dwell" "$out/downloads"
(cd "$out/dwell" && sha256sum -c SHA256SUMS)
RELAY_HANDOFF=probe-wan-start16 RELAY_CLIENT_START=1 \
    bash "$lab/tcp-relay/lab/compare-start.sh" "$out" coast8
(cd "$out/wan-start16-client" && sha256sum -c SHA256SUMS)
```

1 回の実行で 4 回起動し、標準と 16 MiB 案を 32 組比較します。結果は `output/relay-replay/wan-start16-client/comparison.csv` に入ります。`direction=both` の行で `wan_start_MiB` が 0 なら標準、16 なら試験案です。再測定では別の出力先を使います。2 MiB 案の指定は `probe-wan-start2` です。

[BBRv3 の移植差分](bbr3/bbr3.patch)は [Google BBR](https://github.com/google/bbr/tree/v3) の[18 件のコミット](bbr3/series.sha256)を OpenWrt のパッチ適用後の Linux 6.12.112 に合わせたものです。差分を生成し直し、両端のソケットで BBR のバージョンを確認する場合は次を実行します。

```bash
set -euo pipefail
lab=tools/openwrt-gw
bash "$lab/bbr3/build-lab.sh" output/bbr3
cmp "$lab/bbr3/bbr3.patch" output/bbr3/bbr3.patch
(cd output/bbr3 && sha256sum -c SHA256SUMS)
```

試験用カーネルは TCP の内部領域のサイズを変更します。公式カーネル用モジュールとの互換性は保証されません。生成物は sysupgrade 用のイメージではありません。

## 関連する調整と検証ツール

- [TCP リレー](tcp-relay/)には Go の実装、UCI 設定例、procd と fw4 の連携、試験用パッチが入っています。サービスは初期状態で無効です。実験用の差分は比較スクリプトが一時ディレクトリで適用します。
- 物理 NIC で試した値は LAN 側の `rx-gro-list off` と RX リング 4096、WAN 側の `adaptive-rx off`、`rx-usecs 8`、`rx-frames 64` です。RSS を使う構成では `network.globals.packet_steering=0` とし、CPU の深いアイドル状態 C6、C8、C10 も無効にして比較しました。機種に依存するため自動適用はしません。
- [Windows の測定用スクリプト](bench/bench.ps1)は外部のサーバーと実際に通信します。上記の VM 試験には使用しません。
