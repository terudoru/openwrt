#!/bin/sh
# Only under /init in a dedicated VM. No external interfaces or disks.
set -eu
export PATH=/usr/sbin:/usr/bin:/sbin:/bin
test "$$" -eq 1 || exit 1
trap 'echo RELAY-FAILED; /bin/busybox poweroff -f' EXIT
test -c /dev/null || mknod /dev/null c 1 3
mount -t proc proc /proc
mount -t sysfs sysfs /sys
grep -qw relay-lab /proc/cmdline
test "$(ls /sys/class/net | grep -vE '^(lo|sit0|ip6tnl0|tunl0|gre0|gretap0|ip6gre0|erspan0)$' | wc -l)" = 0
mkdir -p /var/run/netns /run/netns /etc/netns
. /etc/openwrt_release
echo "guest $DISTRIB_RELEASE $DISTRIB_TARGET $(uname -r)"
test "$DISTRIB_RELEASE" = 25.12.6
case "$(uname -r)" in
    6.12.112-relaypacelab|6.12.112-relaywirelab|6.12.112-relayprobeuplab|6.12.112-relaydelaylab|6.12.112-relayqueuelab|6.12.112-relaylaunchlab|6.12.112-relayeaselab|6.12.112-relayroundslab|6.12.112-relayrttdiplab|6.12.112-relayshiftlab|6.12.112-relayearlyuplab|6.12.112-relaybuffer20lab|6.12.112-relayrampbacklab|6.12.112-relaysoftdownlab)
        if [ "$(uname -r)" = 6.12.112-relayqueuelab ]; then
            test -s /test/queue8
            queue_switch=/sys/module/tcp_bbr/parameters/lab_queue_guard
            queue_stats=/sys/module/tcp_bbr/parameters/lab_queue_stats
            test "$(cat "$queue_switch")" = N
            test "$(cat "$queue_stats")" = '0 0 0'
        fi
        case "$(uname -r)" in
            6.12.112-relaylaunchlab|6.12.112-relayeaselab) extra=launch; extra_tag=LAUNCH ;;
            6.12.112-relayroundslab) extra=rounds; extra_tag=ROUNDS ;;
            6.12.112-relayrttdiplab|6.12.112-relayshiftlab|6.12.112-relayearlyuplab|6.12.112-relaybuffer20lab|6.12.112-relayrampbacklab|6.12.112-relaysoftdownlab) extra=rttdip; extra_tag=RTTDIP ;;
        esac
        case "$(uname -r)" in
            6.12.112-relayearlyuplab) variant=earlyup; variant_tag=EARLYUP ;;
            6.12.112-relaybuffer20lab) variant=buffer20; variant_tag=BUFFER20 ;;
            6.12.112-relayrampbacklab) variant=rampback; variant_tag=RAMPBACK ;;
            6.12.112-relaysoftdownlab) variant=softdown; variant_tag=SOFTDOWN ;;
        esac
        if [ -n "${variant:-}" ]; then
            test -s "/test/$variant"
            variant_switch="/sys/module/tcp_bbr/parameters/lab_${variant}_guard"
            variant_stats="/sys/module/tcp_bbr/parameters/lab_${variant}_stats"
            test "$(cat "$variant_switch")" = N
            variant_zero='0 0 0'
            if [ "$variant" = rampback ]; then variant_zero='0 0 0 0 0 0'; fi
            test "$(cat "$variant_stats")" = "$variant_zero"
        fi
        if [ -n "${extra:-}" ]; then
            test -s "/test/$extra"
            extra_switch="/sys/module/tcp_bbr/parameters/lab_${extra}_guard"
            extra_stats="/sys/module/tcp_bbr/parameters/lab_${extra}_stats"
            test "$(cat "$extra_switch")" = N
            test "$(cat "$extra_stats")" = '0 0 0'
        fi
        if [ "$(uname -r)" = 6.12.112-relaydelaylab ] || [ "$(uname -r)" = 6.12.112-relayqueuelab ] ||
           [ -n "${extra_switch:-}" ]; then
            test -s /test/delay8 && test -s /test/burst8 || exit 1
            delay_switch=/sys/module/tcp_bbr/parameters/lab_delay_guard
            delay_stats=/sys/module/tcp_bbr/parameters/lab_delay_stats
            test "$(cat "$delay_switch")" = N
            test "$(cat "$delay_stats")" = '0 0 0'
        fi
        if [ "$(uname -r)" = 6.12.112-relayprobeuplab ]; then
            test -s /test/probeup
            probe_switch=/sys/module/tcp_bbr/parameters/lab_half_probe
            probe_stats=/sys/module/tcp_bbr/parameters/lab_up_stats
            test "$(cat "$probe_switch")" = N
            test "$(cat "$probe_stats")" = '0 0'
        fi
        if [ "$(uname -r)" != 6.12.112-relaypacelab ]; then
            test -s /test/wire
            wire_stats=/sys/module/sch_tbf/parameters/lab_wire_stats
            wire_empty='0 0 0 0 0 0 0 0 0 0 0 0'
            test "$(cat "$wire_stats")" = "$wire_empty"
        fi
        test -s /test/margin
        margin_stats=/sys/module/tcp_bbr/parameters/lab_margin_stats
        test "$(cat "$margin_stats")" = '0 0 0'
        ;;
    6.12.112-relayacklab)
        test -s /test/ackgap
        ack_params=/sys/module/sch_fq/parameters
        test "$(cat "$ack_params/lab_ack_gap")" = 0
        ;;
    6.12.112-relaylab|6.12.112-relay3lab|6.12.112-relaygainlab)
        test ! -f /test/ackgap
        ;;
    *) exit 1 ;;
esac
for mode_file in earlyup buffer20 rampback softdown; do
    if [ -f "/test/$mode_file" ]; then test "${variant:-}" = "$mode_file"; fi
done
if [ -f /test/probeup ]; then test -n "${probe_switch:-}"; fi
if [ "$(uname -r)" = 6.12.112-relayshiftlab ]; then
    test -s /test/paceshift
    pace_switch=/sys/module/tcp_bbr/parameters/lab_pace_shift
    pace_stats=/sys/module/tcp_bbr/parameters/lab_shift_stats
    test "$(cat "$pace_switch")" = 10
    test "$(cat "$pace_stats")" = '0 0 0 0'
else
    test ! -f /test/paceshift
fi
if [ -f /test/pacestart ]; then
    test -s /test/paceshift
    start_switch=/sys/module/tcp_bbr/parameters/lab_start_mib
    start_stats=/sys/module/tcp_bbr/parameters/lab_start_stats
    test "$(cat "$start_switch")" = 0
    test "$(cat "$start_stats")" = '0 0 0 0 0'
fi
pace_extra() {
    if [ -f /test/pacestart ]; then
        echo " $start_mib $(cat "$start_switch") $(cat "$start_stats")"
    fi
}
if [ -f /test/launch ] || [ -f /test/rounds ] || [ -f /test/rttdip ]; then
    test -n "${extra_switch:-}"
    test ! -f /test/launch || test "$extra" = launch
    test ! -f /test/rounds || test "$extra" = rounds
    test ! -f /test/rttdip || test "$extra" = rttdip
    test -s /test/stamp8
elif [ -f /test/stamp8 ]; then
    test "$(uname -r)" = 6.12.112-relaydelaylab
fi
if [ -f /test/queue8 ]; then test -n "${queue_switch:-}"; fi
if [ -f /test/delay8 ]; then
    test -n "${delay_switch:-}"
    test -s /test/coast8
elif [ -f /test/coast8 ] || [ -f /test/stretch ] || [ -f /test/damp8 ] || [ -f /test/dampstart ]; then
    test "$(uname -r)" = 6.12.112-relaywirelab
fi
if [ -f /test/wire ]; then test -n "${wire_stats:-}"; fi
if [ -f /test/margin ]; then test -n "${margin_stats:-}"; fi
ip() { /test/lib/ld-linux-x86-64.so.2 --library-path /test/lib /test/ip "$@"; }
tc() { /test/lib/ld-linux-x86-64.so.2 --library-path /test/lib /test/tc "$@"; }
nsc() { ns=$1; shift; ip netns exec "$ns" /test/lib/ld-linux-x86-64.so.2 --library-path /test/lib /test/tc "$@"; }
for ns in client edge core server; do
    ip netns add "$ns"
    ip -n "$ns" link set lo up
    ip netns exec "$ns" sh -c 'echo cubic >/proc/sys/net/ipv4/tcp_congestion_control'
done
ip link set lo up
ip link add lan type veth peer name pc netns client
ip link add wan type veth peer name gw netns edge
ip -n edge link add uplink type veth peer name downlink netns core
ip -n core link add srv type veth peer name remote netns server
ip link set lan up
ip link set wan up
ip -n client link set pc up
ip -n edge link set gw up
ip -n edge link set uplink up
ip -n core link set downlink up
ip -n core link set srv up
ip -n server link set remote up
ip addr add 198.51.100.1/24 dev lan
ip -n client addr add 198.51.100.2/24 dev pc
ip -n client route add default via 198.51.100.1
ip -6 addr add 2001:db8:4::1/64 dev lan nodad
ip -n client -6 addr add 2001:db8:4::2/64 dev pc nodad
ip -n client -6 route add default via 2001:db8:4::1
ip -6 addr add 2001:db8:1::1/64 dev wan nodad
ip -n edge -6 addr add 2001:db8:1::2/64 dev gw nodad
ip -n edge -6 addr add 2001:db8:2::1/64 dev uplink nodad
ip -n core -6 addr add 2001:db8:2::2/64 dev downlink nodad
ip -n core -6 addr add 2001:db8:3::1/64 dev srv nodad
ip -n server -6 addr add 2001:db8:3::2/64 dev remote nodad
ip -6 route add 2001:db8:3::/64 via 2001:db8:1::2
ip -n edge -6 route add 2001:db8:3::/64 via 2001:db8:2::2
ip -n core -6 route add 2001:db8:1::/64 via 2001:db8:2::1
ip -n server -6 route add 2001:db8:1::/64 via 2001:db8:3::1
for ns in edge core; do
    ip netns exec "$ns" sh -c 'echo 1 >/proc/sys/net/ipv6/conf/all/forwarding'
done
ip -6 tunnel add mape mode ipip6 encaplimit none local 2001:db8:1::1 remote 2001:db8:3::2 dev wan
ip -n server -6 tunnel add mape mode ipip6 encaplimit none local 2001:db8:3::2 remote 2001:db8:1::1 dev remote
echo 1 >/proc/sys/net/ipv6/conf/mape/disable_ipv6
ip netns exec server sh -c 'echo 1 >/proc/sys/net/ipv6/conf/mape/disable_ipv6'
ip link set mape mtu 1460 up
ip -n server link set mape mtu 1460 up
ip addr add 192.0.2.1/30 dev mape
ip -n server addr add 192.0.2.2/30 dev mape
# Only the simulated ISP has a line rate. Keep delay off the sending host.
rate=8200
if grep -qw relay-10g /proc/cmdline; then rate=10000; fi
echo "ISP_MBIT $rate"
nsc edge qdisc add dev uplink root tbf rate "${rate}mbit" burst 512kb limit 2mb
nsc core qdisc add dev downlink root tbf rate "${rate}mbit" burst 512kb limit 2mb
nsc edge qdisc add dev gw root netem delay 7500us limit 32000
nsc core qdisc add dev srv root netem delay 7500us limit 32000
read_delay_us() {
    nsc "$1" qdisc show dev "$2" | awk '
        $1 == "qdisc" && $2 == "netem" && $4 == "root" {
            for (i=5; i<NF; i++) if ($i == "delay") {
                value=$(i+1)
                if (value ~ /ms$/) us=value*1000
                else if (value ~ /us$/) us=value+0
                else exit 1
                n++
            }
        }
        END {if (n != 1) exit 1; print us}'
}
flight_delay() {
    before=$(read_delay_us edge gw)
    reverse=$(read_delay_us core srv)
    test "$before" = 7500 && test "$reverse" = 7500 || exit 1
    start=$(/test/probe delay-start "$epoch")
    nsc edge qdisc change dev gw root netem delay "${flight_us}us" limit 32000
    end=$(/test/probe delay-end)
    after=$(read_delay_us edge gw)
    test "$after" = "$flight_us"
    echo "$epoch $start $end $before $reverse $after"
}
nsc edge -s qdisc show dev uplink
nsc core -s qdisc show dev downlink
# A packet during link setup would invalidate this boot in link_deltas.
if [ -f /test/wire ] && [ "$(cat "$wire_stats")" != "$wire_empty" ]; then
    echo "nonempty initial links" >&2
    exit 1
fi
sysctl -p /test/90-tcp-relay.conf
# Separate control run only. All five namespaces share the VM's TCP memory.
if grep -qw relay-more-memory /proc/cmdline; then
    echo '196608 262144 393216' >/proc/sys/net/ipv4/tcp_mem
    test "$(awk '{print $2}' /proc/sys/net/ipv4/tcp_mem)" = 262144
fi
memstat() {
    cat /proc/sys/net/ipv4/tcp_mem; grep 'TCP:' /proc/net/sockstat
    awk '$1=="TcpExt:" && !n{for(i=2;i<=NF;i++)if($i ~ /MemoryPressure|PruneCalled|RcvPruned|TCPToZeroWindowAdv|TCPRcvQDrop|TCPBacklogDrop/)k[i]=$i;n=1;next} $1=="TcpExt:" {for(i in k)print k[i],$i}' /proc/net/netstat
}
memstat
test "$(cat /proc/sys/net/ipv4/tcp_congestion_control)" = bbr
test "$(cat /proc/sys/net/ipv4/ip_forward)" = 0
test "$(cat /proc/sys/net/ipv6/conf/all/forwarding)" = 0
nft -f - <<'NFT'
table inet lab {
    chain dstnat {
        type nat hook prerouting priority dstnat; policy accept;
        iifname "lan" ip daddr 192.0.2.2 tcp dport 5100-8191 counter redirect to :18081
        iifname "lan" ip6 daddr 2001:db8:3::2 tcp dport 5100-8191 counter redirect to :18081
    }
}
NFT
retrans() {
    awk '$1=="Tcp:" && $2=="RtoAlgorithm"{for(i=2;i<=NF;i++)if($i=="RetransSegs")k=i;next}
         $1=="Tcp:" && k{print $k;exit}' /proc/net/snmp
}
check_tunnel() {
    for key in rx_errors tx_errors rx_dropped tx_dropped; do
        path=/sys/class/net/mape/statistics/$key
        near=$(cat "$path")
        far=$(ip netns exec server cat "$path")
        echo "TUNNEL $1 $key $near $far"
        test "$near" = 0
        test "$far" = 0
    done
}
check_ack_route() {
    # rtnetlink omits zero-valued route metrics. Require the exact device either way.
    awk -v dev="$1" -v quick="$2" -v initial="$3" -v cwnd="${4-}" '
        {print; for (i=1; i<NF; i++) {
            if ($i=="dev" && $(i+1)==dev) found=1
            if ($i=="quickack") value=$(i+1)
            if ($i=="initrwnd") wnd=$(i+1)
            if ($i=="initcwnd") flight=$(i+1)
        }}
        END {exit !(NR==1 && found && value+0==quick && wnd+0==initial && (cwnd=="" || flight==cwnd))}'
}
set_rps() {
    # Only the two router-side veth devices, including all their RX queues.
    for file in /sys/class/net/"$1"/queues/rx-*/rps_cpus; do
        echo "$2" >"$file"
        mask=$(sed 's/,//g;s/^0*//;s/^$/0/' "$file")
        test "$mask" = "$2"
    done
    echo "RPS_MASK $round $1 $mask"
}
# All RX queues on the two router veth devices. No physical interfaces.
rfs_queues() {
    local file actual count=0
    for file in /sys/class/net/"$1"/queues/rx-*/rps_flow_cnt; do
        if [ "$3" != after ]; then
            echo 0 >"$file"
            if [ "$2" != 0 ]; then echo "$2" >"$file"; fi
        fi
        actual=$(cat "$file")
        test "$actual" = "$2"
        count=$((count+1))
    done
    test "$count" = 1
    echo "RFS $round $3 $1 $actual"
}
rfs_config() {
    local global=0 wan=0 lan=0 path=/proc/sys/net/core/rps_sock_flow_entries
    case "$mode" in
        *pendingrfswanfine) global=32768; wan=32768 ;;
        *pendingrfslanfine) global=32768; lan=32768 ;;
        *pendingrfsbothfine) global=32768; wan=32768; lan=32768 ;;
        *pendingrfsofffine|*pendingrfssplitfine|*pendingrfsswapfine|*pendingrfsgo[248]fine|*pendingrfscpu[123]fine|*pendingrfsofo[012]fine|*pendingrfsgain*fine|*pendingrfstick*fine|*pendingrfsbuf*fine|*pendingrfsbdp*fine|*pendingrfsfront[01]fine|*pendingrfsstep*fine|*pendingrfscopy*fine) ;;
        *) exit 1 ;;
    esac
    if [ "$1" = before ]; then
        echo 0 >"$path"
        if [ "$global" != 0 ]; then echo "$global" >"$path"; fi
    fi
    test "$(cat "$path")" = "$global"
    echo "RFS $round $1 global $global"
    rfs_queues wan "$wan" "$1"
    rfs_queues lan "$lan" "$1"
}
# Reordering, WAN gain and opening timer suites. Reset cached TCP path metrics on the relay
# between arms, never on the simulated peers. No host sysctl is involved.
order_setup() {
    order=3
    pc_mask=0
    case "$mode" in
        *rfsofo1fine) order=128 ;;
        basepc|*rfsofo2fine|*rfsgain*fine|*rfstick*fine) pc_mask=ff ;;
    esac
    ip tcp_metrics flush
    echo "$order" >/proc/sys/net/ipv4/tcp_reordering
    test "$(cat /proc/sys/net/ipv4/tcp_reordering)" = "$order"
    for ns in client server; do
        test "$(ip netns exec "$ns" cat /proc/sys/net/ipv4/tcp_reordering)" = 3
    done
    ip netns exec client sh -ec 'echo "$1" >/sys/class/net/pc/queues/rx-0/rps_cpus' sh "$pc_mask"
}
# Only vary the fraglist bit in its own WAN veth test with generic GRO off.
wan_ethtool() { /test/lib/ld-linux-x86-64.so.2 --library-path /test/lib /test/ethtool "$@"; }
check_wan_gro() {
    wan_ethtool -k wan | awk -v round="$round" -v phase="$1" -v expected="$gro" -v want="$fraglist" '
        $1=="generic-receive-offload:" {active=$2}
        $1=="rx-gro-list:" {list=$2}
        END {
            print "WAN_GRO",round,phase,active,list
            if (active!=expected || list!=want) exit 1
        }'
}
order_sample() {
    local actual
    actual=$(ip netns exec client cat /sys/class/net/pc/queues/rx-0/rps_cpus | sed 's/,//g;s/^0*//;s/^$/0/')
    test "$actual" = "$pc_mask"
    test "$(cat /proc/sys/net/ipv4/tcp_reordering)" = "$order"
    ip netns exec client awk -v r="$round" -v phase="$1" -v mask="$actual" -v threshold="$order" '
        $1=="TcpExt:" && !header {
            for (i=2;i<=NF;i++) col[$i]=i
            header=1
            next
        }
        $1=="TcpExt:" && header {
            n=split("TCPOFOQueue TCPDSACKOldSent TCPDSACKOfoSent TCPRcvQDrop TCPBacklogDrop TCPOFODrop",names," ")
            printf "ORDER_PC %d %s %d %s",r,phase,threshold,mask
            for (i=1;i<=n;i++) {
                if (!(names[i] in col)) exit 1
                printf " %s",$(col[names[i]])
            }
            print ""
            found=1
        }
        END {if (!found) exit 1}' /proc/net/netstat
}
softnet() {
    # Linux 6.12, per CPU across the entire guest. Preserve hex values.
    awk -v r="$round" -v phase="$1" '
        NF!=15 {exit 1}
        {print "SOFTNET",r,phase,$13,$1,$2,$3,$10}
        END {if (NR!=8) exit 1}' /proc/net/softnet_stat
}
round=0
expected4=0
expected6=0
client_rx=$(ip netns exec client cat /proc/sys/net/ipv4/tcp_rmem)
server_rx=$(ip netns exec server cat /proc/sys/net/ipv4/tcp_rmem)
single_test=0
if grep -q '^single' /test/trials; then
    single_test=1
    if grep -Eq '^single(auto|bdp|peak)' /test/trials; then export RELAY_SINGLE_TRACE=1; fi
    if grep -Eq '^single(bdp|peak)' /test/trials; then export RELAY_BDP=1; fi
    if grep -Eq '^single(step|auto|bdp|peak)' /test/trials; then
        echo 16777216 >/proc/sys/net/core/rmem_max
        test "$(cat /proc/sys/net/core/rmem_max)" = 16777216
    fi
    server_tx=$(ip netns exec server cat /proc/sys/net/ipv4/tcp_wmem)
    client_tx=$(ip netns exec client cat /proc/sys/net/ipv4/tcp_wmem)
    relay_tx=$(cat /proc/sys/net/ipv4/tcp_wmem)
    echo "SINGLE_DEFAULT $server_tx"
fi
echo "DOWNLOAD_STATS 1"
rps_test=0
checked_modes='audit|quiet|sendcubic|lead120|direct|over(30|60)|reserve|batch(8|16|32)|flight(4|20|40)|rise(64|128|256)|each(64|256)|rank(1024|1280|1792)|boost7?|prompt|flush|promptflush|unmerged|first(4|6|dual2?)|credit(16|32|64)|soft32|early(32|128)|pending(16|64|256|1024|auto|hold|3x9|9x3|pace(0|8|16)|rfs(off|wan|lan|both|split|swap|go[248]|cpu[123]|ofo[012]|gain(277|200|150)|tick(1s2240r256w6p32c9250|2(iw(10|40|80)|rw10|s(2240(tx(0|24|32)|r(32|128|256(w(6(p(28|32(c(9000|9100|9250ts[01]|9250d(0|64|96|64a([012]l(15|20)|2v([012345]l(15|18|20)|2u(0e?|2048(e(q[0123])?)?|3840)l15)))ts1|9250(g[013]|m((0|1(j[01]|j1i[012])?)p?|1j1t[01])|b[012]|r(0|32|64|0i(640|896)))?))?|36))?|8|10))?))?|2336|2432))?|5|10)|buf(0|256)|bdp(0|3|12)|front[01]|step(24|40)|copy(0|16|64|2x(0|64))))|gap(875|1600|1875|mix)'
opening_modes="plain|wait|${checked_modes}"
adaptive_modes="watch|lift|mild|auto|edge|room|keep|wide|${opening_modes}"
if grep -Eq "^group3840(wan|lan|cubic|both(cubic|low|fq|fqlow|fq2304|fq2432(s(16|32|64)|lan|map|dual|(map|${adaptive_modes})?fine)?|fq2560|bulk|fqbulk|fqprio)?) " /test/trials; then
    test "$(cat /sys/devices/system/cpu/online)" = 0-7
    rps_test=1
fi
leg_test=0
if grep -Eq "^group3840(cubic|both(cubic|low|fq|fqlow|fq2304|fq2432(s(16|32|64)|lan|map|dual|(map|${adaptive_modes})?fine)?|fq2560|bulk|fqbulk|fqprio)) " /test/trials; then leg_test=1; fi
clamp_test=0
if grep -Eq "^group3840bothfq(2304|2432(s(16|32|64)|lan|map|dual|(map|${adaptive_modes})?fine)?|2560) " /test/trials; then
    clamp_test=1
    export RELAY_WINDOW_SAMPLE=1
fi
if grep -Eq '^group3840bothfq2432s(16|32|64) ' /test/trials; then
    export RELAY_EARLY=1
fi
path_test=0
if grep -Eq "^group3840bothfq2432(lan|map|dual|(map|${adaptive_modes})?fine) " /test/trials; then
    path_test=1
    export RELAY_EARLY=1
fi
steady_test=0
if grep -Eq "^group3840bothfq2432(map|${adaptive_modes})?fine " /test/trials; then
    steady_test=1
    export RELAY_STEADY=1
fi
flight_test=0
if grep -Eq '^group3840bothfq2432(flight(4|20|40)|pendingrfstick[12](iw(10|40|80)|rw10|s2240r256w(6(p(28|32(c(9000|9100|9250ts[01]|9250d(0|64|96|64a([012]l(15|20)|2v([012345]l(15|18|20)|2u(0e?|2048(e(q[0123])?)?|3840)l15)))ts1|9250(g[013]|m((0|1(j[01]|j1i[012])?)p?|1j1t[01])|b[012]|r(0|32|64|0i(640|896)))?))?|36))?|8|10)))fine ' /test/trials; then flight_test=1; fi
batch_test=0
if [ "$flight_test" = 1 ] || grep -Eq '^group3840bothfq2432batch(8|16|32)fine ' /test/trials; then
    batch_test=1
    export RELAY_START_RTT=1
fi
batch_stats() {
    for dev in wan mape; do
        stats="/sys/class/net/$dev/statistics"
        ip -d link show "$dev" | awk -v r="$round" -v dev="$dev" -v phase="$1" \
            -v bytes="$(cat "$stats/tx_bytes")" -v packets="$(cat "$stats/tx_packets")" \
            -v size="$size" -v segs="$segs" '
            {for(i=1;i<NF;i++) {
                if($i=="gso_max_size") s=$(i+1)
                if($i=="gso_max_segs") n=$(i+1)
            }}
            END {
                if(s!=size || n!=segs || bytes=="" || packets=="") exit 1
                print "BATCH",r,dev,phase,s,n,bytes,packets
            }'
    done
}
read_slack() {
    tc qdisc show dev "$1" | awk -v r="$round" -v dev="$1" -v want="${slack}us" '
        $1=="qdisc" && $2=="fq" && $4=="root" {
            for(i=1;i<NF;i++) if($i=="timer_slack" && $(i+1)==want) {
                print "SLACK",r,dev,$(i+1)
                n++
            }
        }
        END {if(n!=1) exit 1}'
}
path_queue() {
    # Recreate each queue to discard flow state between trials.
    if tc qdisc show dev "$1" | grep -q '^qdisc fq '; then
        tc qdisc del dev "$1" root
    fi
    tc qdisc show dev "$1" | grep -q '^qdisc noqueue '
    if [ "$2" = fq ]; then
        if [ "$steady_test" = 1 ]; then
            tc qdisc add dev "$1" root fq timer_slack "${slack}us"
            read_slack "$1"
        else
            tc qdisc add dev "$1" root fq
        fi
    fi
}
path_stats() {
    tc -s qdisc show dev "$1" | awk -v r="$round" -v dev="$1" -v want="$2" -v phase="$3" '
        $1=="qdisc" && $2==want && $4=="root" {kind=$2; handle=$3}
        $1=="Sent" && $3=="bytes" && $5=="pkt" && $6=="(dropped" && kind {
            sub(/,$/,"",$7)
            print "PATH_QUEUE",r,dev,phase,kind,handle,$2,$4,$7
            n++
        }
        END {if(n!=1) exit 1}'
}
bulk_test=0
if grep -Eq '^group3840both(bulk|fqbulk|fqprio) ' /test/trials; then
    bulk_test=1
    # Count packets at WAN egress after the IPv4 tunnel has encapsulated them.
    nft -f - <<'NFT'
table netdev upload {
    chain observe {
        type filter hook egress device "wan" priority 0; policy accept;
        ip6 nexthdr 4 counter
        ip6 nexthdr 4 meta priority 0:1 counter
        ip6 nexthdr 6 counter
        ip6 nexthdr 6 meta priority 0:1 counter
    }
}
NFT
fi
egress() {
    nft -n list chain netdev upload observe | awk -v r="$round" -v phase="$1" '
        /counter packets/ {for(i=1;i<NF;i++) if($i=="packets") p[++n]=$(i+1)}
        END {if(n!=4) exit 1; print "EGRESS",r,phase,p[1],p[2],p[3],p[4]}'
}
ack_test=0
if grep -Eq '^(ack|group|singleack)| down8 ' /test/trials; then
    ack_test=1
    export RELAY_ACK_SAMPLE=1
    echo "ACK_STATS 1"
fi
# Per-socket SO_RCVBUF requests are doubled. Keep this VM ceiling constant across controls and candidates.
if grep -Eq '^(ramp|group)' /test/trials; then
    echo 16777216 >/proc/sys/net/core/rmem_max
    test "$(cat /proc/sys/net/core/rmem_max)" = 16777216
    echo "RAMP_MAX 16777216"
fi
if grep -Eq '^group3840bothfq2432pendingrfstick2s2240tx(0|24|32)fine ' /test/trials; then
    # Same socket request ceiling for controls and candidates, inside the guest only.
    echo 16777216 >/proc/sys/net/core/wmem_max
    test "$(cat /proc/sys/net/core/wmem_max)" = 16777216
    test "$(awk '{print $3}' /proc/sys/net/ipv4/tcp_wmem)" = 33554432
    echo "TX_MAX 16777216 33554432"
fi
if [ -x /test/lift-test ]; then
    # Run the complete suite after the VM socket limits are in effect.
    ip addr replace 127.0.0.1/8 dev lo
    /test/lift-test -test.v -test.timeout=30s >/tmp/tests.log 2>&1 || { cat /tmp/tests.log; exit 1; }
    if [ -f /test/active8 ]; then
        grep -q '^--- PASS: TestActiveWindow ' /tmp/tests.log
        if grep -qx 2 /test/active8; then grep -q '^--- PASS: TestActiveStep ' /tmp/tests.log; fi
        if grep -qx 3 /test/active8; then grep -q '^--- PASS: TestActiveRestore ' /tmp/tests.log; fi
        if grep -qx 4 /test/active8; then grep -q '^--- PASS: TestActiveOffset ' /tmp/tests.log; fi
        if grep -qx 5 /test/active8; then grep -q '^--- PASS: TestFamilySchedule ' /tmp/tests.log; fi
        if [ -f /test/share8 ]; then grep -q '^--- PASS: TestShareWindow ' /tmp/tests.log; fi
        if grep -qx 8 /test/active8; then grep -q '^--- PASS: TestStableWindow ' /tmp/tests.log; fi
        if grep -qx 9 /test/active8; then grep -q '^--- PASS: TestQuickWindow ' /tmp/tests.log; fi
        if grep -qx 10 /test/active8; then grep -q '^--- PASS: TestExpireWindow ' /tmp/tests.log; fi
        if grep -qx 11 /test/active8; then grep -q '^--- PASS: TestEaseWindow ' /tmp/tests.log; fi
        if grep -qx 13 /test/active8; then grep -q '^--- PASS: TestLendWindow ' /tmp/tests.log; fi
        if grep -qx 12 /test/active8; then grep -q '^--- PASS: TestFinishWindow ' /tmp/tests.log; fi
    fi
    if [ -f /test/minflow ]; then grep -q '^--- PASS: TestMinFlowWindow ' /tmp/tests.log; fi
    if [ -f /test/coast8 ]; then
        grep -q '^--- PASS: TestCoast8 ' /tmp/tests.log
        if [ -f /test/handoff8 ]; then
            grep -q '^--- PASS: TestDuplexHandoff ' /tmp/tests.log
            if grep -qx 8 /test/coast8; then grep -q '^--- PASS: TestBalancedProbe ' /tmp/tests.log; fi
        fi
        if [ -f /test/windowlead ]; then grep -q '^--- PASS: TestWindowLead ' /tmp/tests.log; fi
        if [ -f /test/bend8 ]; then grep -q '^--- PASS: TestBendCredit ' /tmp/tests.log; fi
        if [ -f /test/clock8 ]; then grep -q '^--- PASS: TestFrontTimer ' /tmp/tests.log; fi
        if [ -f /test/front8 ]; then grep -q '^--- PASS: TestFrontSchedule ' /tmp/tests.log; fi
        if [ -f /test/phase8 ]; then grep -q '^--- PASS: TestEarlyWindowSpacing ' /tmp/tests.log; fi
        if [ -f /test/pick8 ]; then grep -q '^--- PASS: TestQueuedDialOrder ' /tmp/tests.log; fi
        if [ -f /test/smooth8 ]; then grep -q '^--- PASS: TestSmoothCredit ' /tmp/tests.log; fi
        if [ -f /test/even8 ]; then grep -q '^--- PASS: TestEvenWindow ' /tmp/tests.log; fi
        if [ -f /test/fdwarm ]; then grep -q '^--- PASS: TestWarmFDTable ' /tmp/tests.log; fi
        if [ -f /test/openup ]; then grep -q '^--- PASS: TestDuplexFloor ' /tmp/tests.log; fi
        if grep -qx 7 /test/coast8; then grep -q '^--- PASS: TestCross8 ' /tmp/tests.log; fi
    fi
    if [ -f /test/dampstart ]; then grep -q '^--- PASS: TestDampStart ' /tmp/tests.log; fi
    if [ -f /test/damp8 ] || [ -f /test/dampstart ]; then grep -q '^--- PASS: TestDamp8 ' /tmp/tests.log; fi
    if [ -f /test/stretch ]; then grep -q '^--- PASS: TestStretch ' /tmp/tests.log; fi
    grep -q '^--- PASS: TestLiftRecovery ' /tmp/tests.log
    if grep -Eq "^group3840bothfq2432(${opening_modes})fine " /test/trials; then
        grep -q '^--- PASS: TestOpeningWindow ' /tmp/tests.log
        grep -q '^--- PASS: TestOpeningCancellation ' /tmp/tests.log
    fi
    if grep -Eq "^group3840bothfq2432(${checked_modes})fine " /test/trials; then
        grep -q '^--- PASS: TestOpeningUploadDetection ' /tmp/tests.log
    fi
    if grep -q '^group3840bothfq2432reservefine ' /test/trials; then
        grep -q '^--- PASS: TestReserveWindow ' /tmp/tests.log
        grep -q '^--- PASS: TestReserveBuffer ' /tmp/tests.log
    fi
    if grep -q '^group3840bothfq2432gapmixfine ' /test/trials; then
        grep -q '^--- PASS: TestShortenSchedule ' /tmp/tests.log
    fi
    if grep -Eq '^group3840bothfq2432(direct|over(30|60))fine ' /test/trials; then
        grep -q '^--- PASS: TestOverlapDecision ' /tmp/tests.log
    fi
    if grep -q '^group3840bothfq2432lead120fine ' /test/trials; then
        grep -q '^--- PASS: TestUploadLead ' /tmp/tests.log
    fi
    if grep -q '^group3840bothfq2432sendcubicfine ' /test/trials; then
        grep -q '^--- PASS: TestWANControl ' /tmp/tests.log
    fi
    if grep -Eq '^group3840bothfq2432boost7?fine ' /test/trials; then
        grep -q '^--- PASS: TestBoostWindow ' /tmp/tests.log
    fi
    if grep -Eq '^group3840bothfq2432rank(1024|1280|1792)fine ' /test/trials; then
        grep -q '^--- PASS: TestRankWindow ' /tmp/tests.log
    fi
    if grep -Eq '^group3840bothfq2432each(64|256)fine ' /test/trials; then
        grep -q '^--- PASS: TestPerFlowOpening ' /tmp/tests.log
    fi
    if grep -Eq '^group3840bothfq2432(rise(64|128|256)|each(64|256))fine ' /test/trials; then
        grep -q '^--- PASS: TestRiseWindow ' /tmp/tests.log
        grep -q '^--- PASS: TestRiseUploadDetection ' /tmp/tests.log
        export RELAY_GROWTH=1
    fi
    if grep -Eq '^group3840bothfq2432pending(pace(0|8|16)|rfs(off|wan|lan|both|split|swap|go[248]|cpu[123]|ofo[012]|gain(277|200|150)|tick(1s2240r256w6p32c9250|2(iw(10|40|80)|rw10|s(2240(tx(0|24|32)|r(32|128|256(w(6(p(28|32(c(9000|9100|9250ts[01]|9250d(0|64|96|64a([012]l(15|20)|2v([012345]l(15|18|20)|2u(0e?|2048(e(q[0123])?)?|3840)l15)))ts1|9250(g[013]|m((0|1(j[01]|j1i[012])?)p?|1j1t[01])|b[012]|r(0|32|64|0i(640|896)))?))?|36))?|8|10))?))?|2336|2432))?|5|10)|buf(0|256)|bdp(0|3|12)|front[01]|step(24|40)|copy(0|16|64|2x(0|64))))fine ' /test/trials; then
        grep -q '^--- PASS: TestRestartSlots ' /tmp/tests.log
    fi
    if grep -Eq '^group3840bothfq2432pendingrfstick[12]s(2240(tx(0|24|32)|r(32|128|256(w(6(p(28|32(c(9000|9100|9250ts[01]|9250d(0|64|96|64a([012]l(15|20)|2v([012345]l(15|18|20)|2u(0e?|2048(e(q[0123])?)?|3840)l15)))ts1|9250(g[013]|m((0|1(j[01]|j1i[012])?)p?|1j1t[01])|b[012]|r(0|32|64|0i(640|896)))?))?|36))?|8|10))?))?|2336|2432)fine ' /test/trials; then
        grep -q '^--- PASS: TestSettleWindow ' /tmp/tests.log
    fi
    if grep -Eq '^group3840bothfq2432pendingrfstick[12]s2240r256w6p32c(9000|9100|9250ts[01]|9250d(0|64|96|64a([012]l(15|20)|2v([012345]l(15|18|20)|2u(0e?|2048(e(q[0123])?)?|3840)l15)))ts1|9250(g[013]|m((0|1(j[01]|j1i[012])?)p?|1j1t[01])|b[012]|r(0|32|64|0i(640|896)))?)fine ' /test/trials; then
        grep -q '^--- PASS: TestCruiseThreshold ' /tmp/tests.log
    fi
    if grep -Eq 'c9250d(0|64|96|64a([012]l(15|20)|2v([012345]l(15|18|20)|2u(0e?|2048(e(q[0123])?)?|3840)l15)))ts1fine ' /test/trials; then
        grep -q '^--- PASS: TestDownloadWindow ' /tmp/tests.log
    fi
    if grep -q 'c9250d64a' /test/trials; then
        grep -q '^--- PASS: TestFlight8 ' /tmp/tests.log
    fi
    if grep -q 'c9250d64a2v' /test/trials; then
        grep -q '^--- PASS: TestRebound ' /tmp/tests.log
    fi
    if grep -q 'c9250d64a2v[45]l' /test/trials; then
        grep -q '^--- PASS: TestSnap8 ' /tmp/tests.log
    fi
    if grep -q 'c9250d64a2v2u' /test/trials; then
        grep -q '^--- PASS: TestInlet ' /tmp/tests.log
    fi
    if grep -q 'c9250d64a2v2u2048eq' /test/trials; then
        grep -q '^--- PASS: TestGuard8 ' /tmp/tests.log
    fi
    if grep -Eq '^group3840bothfq2432pendingrfstick2s2240r256w6p32c9250(g[013]|m((0|1(j[01]|j1i[012])?)p?|1j1t[01])|b[012]|r(0|32|64|0i(640|896)))fine ' /test/trials; then
        grep -q '^--- PASS: TestStaggerWindow ' /tmp/tests.log
    fi
    if grep -q 'c9250m1j1i2' /test/trials; then
        grep -q '^--- PASS: TestIdleHold ' /tmp/tests.log
    fi
    if grep -q 'c9250m1j1i' /test/trials; then
        grep -q '^--- PASS: TestIdleStep ' /tmp/tests.log
    fi
    if grep -q 'c9250m1j1t' /test/trials; then
        grep -q '^--- PASS: TestTrim ' /tmp/tests.log
    fi
    if grep -q 'c9250m1j' /test/trials; then
        grep -q '^--- PASS: TestRejoin ' /tmp/tests.log
    fi
    if grep -Eq 'c9250m((0|1(j[01]|j1i[012])?)p?|1j1t[01])fine ' /test/trials; then
        grep -q '^--- PASS: TestRecoveryBuffer ' /tmp/tests.log
    fi
    if grep -Eq '^group3840bothfq2432pendingrfstick2s2240r256w6p32c9250b[012]fine ' /test/trials; then
        grep -q '^--- PASS: TestOpeningBalance ' /tmp/tests.log
    fi
    if grep -Eq '^group3840bothfq2432pendingrfstick2s2240r256w6p32c9250r(0|32|64|0i(640|896))fine ' /test/trials; then
        grep -q '^--- PASS: TestRescueWindow ' /tmp/tests.log
    fi
    if grep -Eq 'c9250r0i(640|896)fine ' /test/trials; then
        grep -q '^--- PASS: TestEntryWindow ' /tmp/tests.log
    fi
    if grep -Eq '^group3840bothfq2432pendingrfstick2s2240tx(0|24|32)fine ' /test/trials; then
        grep -q '^--- PASS: TestWANSendMemory ' /tmp/tests.log
    fi
    if grep -Eq '^group3840bothfq2432pendingrfstick[12]s2240r(32|128|256(w(6(p(28|32(c(9000|9100|9250ts[01]|9250d(0|64|96|64a([012]l(15|20)|2v([012345]l(15|18|20)|2u(0e?|2048(e(q[0123])?)?|3840)l15)))ts1|9250(g[013]|m((0|1(j[01]|j1i[012])?)p?|1j1t[01])|b[012]|r(0|32|64|0i(640|896)))?))?|36))?|8|10))?)fine ' /test/trials; then
        grep -q '^--- PASS: TestTaperWindow ' /tmp/tests.log
    fi
    if grep -Eq '^group3840bothfq2432pendingrfsbdp(0|3|12)fine ' /test/trials; then
        grep -q '^--- PASS: TestGroupFlight ' /tmp/tests.log
    fi
    if grep -Eq '^group3840bothfq2432pendingrfsstep(24|40)fine ' /test/trials; then
        grep -q '^--- PASS: TestTakeoffWindow ' /tmp/tests.log
    fi
    if grep -Eq '^group3840bothfq2432pendingrfsfront[01]fine ' /test/trials; then
        grep -q '^--- PASS: TestFrontWindow ' /tmp/tests.log
        grep -q '^--- PASS: TestFrontRecovery ' /tmp/tests.log
    fi
    if grep -Eq '^group3840bothfq2432pendingrfscopy(0|16|64|2x(0|64))fine ' /test/trials; then
        grep -q '^--- PASS: TestUploadPrefix ' /tmp/tests.log
    fi
    if grep -Eq '^group3840bothfq2432pending(auto|hold)fine ' /test/trials; then
        grep -q '^--- PASS: TestSoloQueue ' /tmp/tests.log
    fi
    if grep -Eq '^group3840bothfq2432pending(16|64|256|1024|auto|hold|3x9|9x3|pace(0|8|16)|rfs(off|wan|lan|both|split|swap|go[248]|cpu[123]|ofo[012]|gain(277|200|150)|tick(1s2240r256w6p32c9250|2(iw(10|40|80)|rw10|s(2240(tx(0|24|32)|r(32|128|256(w(6(p(28|32(c(9000|9100|9250ts[01]|9250d(0|64|96|64a([012]l(15|20)|2v([012345]l(15|18|20)|2u(0e?|2048(e(q[0123])?)?|3840)l15)))ts1|9250(g[013]|m((0|1(j[01]|j1i[012])?)p?|1j1t[01])|b[012]|r(0|32|64|0i(640|896)))?))?|36))?|8|10))?))?|2336|2432))?|5|10)|buf(0|256)|bdp(0|3|12)|front[01]|step(24|40)|copy(0|16|64|2x(0|64))))fine ' /test/trials; then
        grep -q '^--- PASS: TestUnsent ' /tmp/tests.log
    fi
    if grep -Eq '^group3840bothfq2432(soft32|early(32|128)|pending(16|64|256|1024|auto|hold|3x9|9x3|pace(0|8|16)|rfs(off|wan|lan|both|split|swap|go[248]|cpu[123]|ofo[012]|gain(277|200|150)|tick(1s2240r256w6p32c9250|2(iw(10|40|80)|rw10|s(2240(tx(0|24|32)|r(32|128|256(w(6(p(28|32(c(9000|9100|9250ts[01]|9250d(0|64|96|64a([012]l(15|20)|2v([012345]l(15|18|20)|2u(0e?|2048(e(q[0123])?)?|3840)l15)))ts1|9250(g[013]|m((0|1(j[01]|j1i[012])?)p?|1j1t[01])|b[012]|r(0|32|64|0i(640|896)))?))?|36))?|8|10))?))?|2336|2432))?|5|10)|buf(0|256)|bdp(0|3|12)|front[01]|step(24|40)|copy(0|16|64|2x(0|64)))))fine ' /test/trials; then
        grep -q '^--- PASS: TestHeadroom ' /tmp/tests.log
    fi
    if grep -Eq '^group3840bothfq2432(credit(16|32|64)|soft32|early(32|128)|pending(16|64|256|1024|auto|hold|3x9|9x3|pace(0|8|16)|rfs(off|wan|lan|both|split|swap|go[248]|cpu[123]|ofo[012]|gain(277|200|150)|tick(1s2240r256w6p32c9250|2(iw(10|40|80)|rw10|s(2240(tx(0|24|32)|r(32|128|256(w(6(p(28|32(c(9000|9100|9250ts[01]|9250d(0|64|96|64a([012]l(15|20)|2v([012345]l(15|18|20)|2u(0e?|2048(e(q[0123])?)?|3840)l15)))ts1|9250(g[013]|m((0|1(j[01]|j1i[012])?)p?|1j1t[01])|b[012]|r(0|32|64|0i(640|896)))?))?|36))?|8|10))?))?|2336|2432))?|5|10)|buf(0|256)|bdp(0|3|12)|front[01]|step(24|40)|copy(0|16|64|2x(0|64)))))fine ' /test/trials; then
        export RELAY_TIMED_GROWTH=1
        grep -q '^--- PASS: TestCreditWindow ' /tmp/tests.log
        grep -q '^--- PASS: TestCreditUploadDetection ' /tmp/tests.log
    fi
    if grep -Eq '^group3840bothfq2432(prompt|flush|promptflush|unmerged|first(4|6|dual2?)|credit(16|32|64)|soft32|early(32|128)|pending(16|64|256|1024|auto|hold|3x9|9x3|pace(0|8|16)|rfs(off|wan|lan|both|split|swap|go[248]|cpu[123]|ofo[012]|gain(277|200|150)|tick(1s2240r256w6p32c9250|2(iw(10|40|80)|rw10|s(2240(tx(0|24|32)|r(32|128|256(w(6(p(28|32(c(9000|9100|9250ts[01]|9250d(0|64|96|64a([012]l(15|20)|2v([012345]l(15|18|20)|2u(0e?|2048(e(q[0123])?)?|3840)l15)))ts1|9250(g[013]|m((0|1(j[01]|j1i[012])?)p?|1j1t[01])|b[012]|r(0|32|64|0i(640|896)))?))?|36))?|8|10))?))?|2336|2432))?|5|10)|buf(0|256)|bdp(0|3|12)|front[01]|step(24|40)|copy(0|16|64|2x(0|64)))))fine ' /test/trials; then
        export RELAY_ACK_TIMING=1 RELAY_GROWTH=1
        if grep -Eq '^group3840bothfq2432(first(4|6|dual2?)|credit(16|32|64)|soft32|early(32|128)|pending(16|64|256|1024|auto|hold|3x9|9x3|pace(0|8|16)|rfs(off|wan|lan|both|split|swap|go[248]|cpu[123]|ofo[012]|gain(277|200|150)|tick(1s2240r256w6p32c9250|2(iw(10|40|80)|rw10|s(2240(tx(0|24|32)|r(32|128|256(w(6(p(28|32(c(9000|9100|9250ts[01]|9250d(0|64|96|64a([012]l(15|20)|2v([012345]l(15|18|20)|2u(0e?|2048(e(q[0123])?)?|3840)l15)))ts1|9250(g[013]|m((0|1(j[01]|j1i[012])?)p?|1j1t[01])|b[012]|r(0|32|64|0i(640|896)))?))?|36))?|8|10))?))?|2336|2432))?|5|10)|buf(0|256)|bdp(0|3|12)|front[01]|step(24|40)|copy(0|16|64|2x(0|64)))))fine ' /test/trials; then
            export RELAY_SYN_WINDOW=1
        fi
    fi
    grep -qx PASS /tmp/tests.log
    echo "LIFT_TESTS PASS"
fi
compressed_acks() {
    awk '$1=="TcpExt:" && !k {for(i=2;i<=NF;i++)if($i=="TCPAckCompressed")k=i;next}
         $1=="TcpExt:" && k {print $k;exit}' /proc/net/netstat
}
sack_snapshot() {
    local phase=$1 target=$2 actual slack nr sack client server count
    actual=$(cat "$sack_path")
    slack=$(cat /proc/sys/net/ipv4/tcp_comp_sack_slack_ns)
    nr=$(cat /proc/sys/net/ipv4/tcp_comp_sack_nr)
    sack=$(cat /proc/sys/net/ipv4/tcp_sack)
    client=$(ip netns exec client cat "$sack_path")
    server=$(ip netns exec server cat "$sack_path")
    count=$(compressed_acks)
    test "$actual" = "$target"
    test "$slack" = 100000
    test "$nr" = "${3:-44}"
    test "$sack" = 1
    test "$client" = 1000000
    test "$server" = 1000000
    test -n "$count"
    if [ -f /test/sacknr ]; then
        client_nr=$(ip netns exec client cat "$nr_path")
        server_nr=$(ip netns exec server cat "$nr_path")
        test "$client_nr" = 44 && test "$server_nr" = 44 || exit 1
        echo "SACK_LIMIT $round $phase $actual $slack $nr $sack $client $server $client_nr $server_nr $count"
    else
        echo "SACK_TIMER $round $phase $actual $slack $nr $sack $client $server $count"
    fi
}
if [ -f /test/sackus ] || [ -f /test/sacknr ]; then
    if [ -f /test/sacknr ]; then
        test "$(uname -r)" = 6.12.112-relayrttdiplab
        test ! -f /test/sackus
        nr_path=/proc/sys/net/ipv4/tcp_comp_sack_nr
        test "$(cat "$nr_path")" = 44
    else
        test "$(uname -r)" = 6.12.112-relaydelaylab
    fi
    test -s /test/stamp8
    test ! -f /test/batch8
    sack_path=/proc/sys/net/ipv4/tcp_comp_sack_delay_ns
    test "$(cat "$sack_path")" = 1000000
fi
sack_default=
if grep -q '^group3840bothfq2432unmergedfine ' /test/trials; then
    sack_default=$(cat /proc/sys/net/ipv4/tcp_comp_sack_nr)
    test "$sack_default" -gt 0
fi
while read -r mode direction mib; do
    round=$((round+1))
    case_mode=$mode
    if [ -f /test/ackgap ] && [ "$round" -gt 1 ]; then
        ack_trial=$(sed -n "${round}p" /test/ackgap)
        requested=${ack_trial%% *}
        case_mode=${ack_trial#* }
    elif [ -f /test/wire ]; then
        case_mode=$(sed -n "${round}p" /test/wire)
    elif [ -f /test/downstart ]; then
        test "$(uname -r)" = 6.12.112-relay3lab
        case_mode=$(sed -n "${round}p" /test/downstart)
    fi
    lowat=4294967295
    wan=0
    policy=all
    stage=0
    initial=131072
    maxrx=33554432
    server_cc=cubic
    gap=0
    ramp=
    group=
    quick=0
    defer=1
    case "$mode" in
        start500|start1250|start2000) queue=fq_codel; size=65536; gap=${mode#start} ;;
        group3200|group3840|group3840wan|group3840lan|group3840both|group3840cubic|group3840bothcubic|\
        group3840bothfq2432directfine|group3840bothfq2432over30fine|group3840bothfq2432over60fine|\
        group3840bothfq2432lead120fine|group3840bothfq2432sendcubicfine|\
        group3840bothfq2432pendingrfsbdp0fine|group3840bothfq2432pendingrfsbdp3fine|group3840bothfq2432pendingrfsbdp12fine|\
        group3840bothfq2432pendingrfsstep24fine|group3840bothfq2432pendingrfsstep40fine|\
        group3840bothfq2432pendingrfsfront[01]fine|\
        group3840bothfq2432pendingrfsofo[012]fine|group3840bothfq2432pendingrfsgain*fine|group3840bothfq2432pendingrfstick*fine|\
        group3840bothfq2432pendingrfscpu[123]fine|group3840bothfq2432pendingrfsbuf*fine|\
        group3840bothfq2432pendingrfsgo[248]fine|group3840bothfq2432pendingrfscopy0fine|\
        group3840bothfq2432pendingrfscopy16fine|group3840bothfq2432pendingrfscopy64fine|\
        group3840bothfq2432pendingrfscopy2x0fine|group3840bothfq2432pendingrfscopy2x64fine|\
        group3840bothfq2432pendingrfssplitfine|group3840bothfq2432pendingrfsswapfine|\
        group3840bothfq2432pendingrfsofffine|group3840bothfq2432pendingrfswanfine|\
        group3840bothfq2432pendingrfslanfine|group3840bothfq2432pendingrfsbothfine|\
        group3840bothfq2432pendingpace0fine|group3840bothfq2432pendingpace8fine|group3840bothfq2432pendingpace16fine|\
        group3840bothfq2432pending3x9fine|group3840bothfq2432pending9x3fine|\
        group3840bothfq2432pendingholdfine|group3840bothfq2432pendingautofine|\
        group3840bothfq2432pending16fine|group3840bothfq2432pending64fine|\
        group3840bothfq2432pending256fine|group3840bothfq2432pending1024fine|\
        group3840bothfq2432soft32fine|group3840bothfq2432early32fine|group3840bothfq2432early128fine|\
        group3840bothfq2432credit16fine|group3840bothfq2432credit32fine|group3840bothfq2432credit64fine|\
        group3840bothfq2432first4fine|group3840bothfq2432first6fine|group3840bothfq2432firstdualfine|group3840bothfq2432firstdual2fine|\
        group3840bothfq2432promptfine|group3840bothfq2432flushfine|group3840bothfq2432promptflushfine|group3840bothfq2432unmergedfine|\
        group3840bothfq2432boostfine|group3840bothfq2432boost7fine|\
        group3840bothfq2432rank1024fine|group3840bothfq2432rank1280fine|group3840bothfq2432rank1792fine|\
        group3840bothfq2432each64fine|group3840bothfq2432each256fine|\
        group3840bothfq2432rise64fine|group3840bothfq2432rise128fine|group3840bothfq2432rise256fine|\
        group3840bothfq2432flight4fine|group3840bothfq2432flight20fine|group3840bothfq2432flight40fine|\
        group3840bothfq2432batch8fine|group3840bothfq2432batch16fine|group3840bothfq2432batch32fine|\
        group3840bothfq2432gapmixfine|group3840bothfq2432gap875fine|group3840bothfq2432gap1600fine|group3840bothfq2432gap1875fine|\
        group3840bothfq2432auditfine|group3840bothfq2432quietfine|group3840bothfq2432reservefine|\
        group3840bothfq2432plainfine|group3840bothfq2432waitfine|\
        group3840bothfq2432keepfine|group3840bothfq2432widefine|\
        group3840bothfq2432autofine|group3840bothfq2432edgefine|\
        group3840bothfq2432roomfine|group3840bothfq2432mildfine|\
        group3840bothfq2432watchfine|group3840bothfq2432liftfine|\
        group3840bothfq2432fine|group3840bothfq2432mapfine|\
        group3840bothfq2432lan|group3840bothfq2432map|group3840bothfq2432dual|\
        group3840bothfq2432s16|group3840bothfq2432s32|group3840bothfq2432s64|\
        group3840bothfq2304|group3840bothfq2432|group3840bothfq2560|\
        group3840bothlow|group3840bothfq|group3840bothfqlow|group3840bothbulk|group3840bothfqbulk|group3840bothfqprio)
            queue=fq_codel; size=65536; gap=1250; group=${mode#group}; group=${group%%[a-z]*}
            case "$mode" in
                *2432promptfine) quick=1 ;;
                *2432flushfine) defer=0 ;;
                *2432promptflushfine) quick=1; defer=0 ;;
            esac
            case "$mode" in *bothfq*) queue=fq ;; esac
            case "$mode" in *2432gapmixfine) gap=1875 ;; *2432gap*fine) gap=${mode##*gap}; gap=${gap%fine} ;; esac
            case "$mode" in
                *2432pendingrfs*fine|*2432pendingpace*fine|*2432pendingholdfine|*2432pendingautofine|*2432pending3x9fine|*2432pending9x3fine) wan=262144 ;;
                *2432pending*fine) mark=${mode##*pending}; wan=$((${mark%fine} * 1024)) ;;
                *low|*fq[0-9]*) wan=262144 ;;
                *bulk) wan=262144; policy=bulk ;;
                *prio) wan=262144; policy=prio ;;
            esac
            ;;
        ackquick|acknodefer|ackboth)
            queue=fq_codel; size=65536; gap=1250
            if [ "$mode" != acknodefer ]; then quick=1; fi
            if [ "$mode" != ackquick ]; then defer=0; fi
            ;;
        ramp*x*)
            queue=fq_codel; size=65536; gap=1250
            ramp=${mode#ramp}
            ;;
        rx3start1250) queue=fq_codel; size=65536; gap=1250; maxrx=3145728 ;;
        rx4start1250) queue=fq_codel; size=65536; gap=1250; maxrx=4194304 ;;
        fqwan1250) queue=fq; size=65536; wan=262144; gap=1250 ;;
        single|single16|single96|singlepeer|single16peer|single96peer|singleack|singleackpeer|\
        singlebdp3|singlebdp6|singlebdp3peer|singlebdp6peer|\
        singlepeak90|singlepeak95|singlepeak90peer|singlepeak95peer|\
        singleauto4|singleauto8|singleauto4peer|singleauto8peer|\
        singleauto16|singleauto32|singleauto16peer|singleauto32peer|\
        singlestep0|singlestep512|singlestep1536|singlestep0peer|singlestep512peer|singlestep1536peer)
            queue=fq_codel; size=65536
            case "$mode" in
                singleack*) quick=1; defer=0 ;;
                single16*) maxrx=16777216 ;;
                single96*) maxrx=100663296 ;;
            esac
            ;;
        peerbbr) queue=fq_codel; size=65536; server_cc=bbr ;;
        rx4) queue=fq_codel; size=65536; maxrx=4194304 ;;
        wan) queue=fq_codel; size=65536; wan=262144 ;;
        lowat) queue=fq_codel; size=65536; lowat=262144 ;;
        rmem) queue=fq_codel; size=65536; initial=1048576 ;;
        buffers) queue=fq_codel; size=65536; initial=1048576; lowat=262144 ;;
        base|basepc) queue=fq_codel; size=65536 ;;
        fq) queue=fq; size=65536 ;;
        small) queue=fq_codel; size=16384 ;;
        smallfq) queue=fq; size=16384 ;;
        *) exit 1 ;;
    esac
    echo "4096 $initial $maxrx" >/proc/sys/net/ipv4/tcp_rmem
    echo "$lowat" >/proc/sys/net/ipv4/tcp_notsent_lowat
    test "$(cat /proc/sys/net/ipv4/tcp_notsent_lowat)" = "$lowat"
    test "$(awk '{print $1,$2,$3}' /proc/sys/net/ipv4/tcp_rmem)" = "4096 $initial $maxrx"
    test "$(ip netns exec client cat /proc/sys/net/ipv4/tcp_rmem)" = "$client_rx"
    test "$(ip netns exec server cat /proc/sys/net/ipv4/tcp_rmem)" = "$server_rx"
    echo "RECEIVE_BUFFER $round $initial $maxrx"
    if [ -n "$sack_default" ]; then
        sack_nr=$sack_default
        if [ "$mode" = group3840bothfq2432unmergedfine ]; then sack_nr=0; fi
        echo "$sack_nr" >/proc/sys/net/ipv4/tcp_comp_sack_nr
        test "$(cat /proc/sys/net/ipv4/tcp_comp_sack_nr)" = "$sack_nr"
        test "$(cat /proc/sys/net/ipv4/tcp_sack)" = 1
        for ns in client server; do
            test "$(ip netns exec "$ns" cat /proc/sys/net/ipv4/tcp_comp_sack_nr)" = "$sack_default"
        done
        compressed_before=$(compressed_acks)
        test -n "$compressed_before"
    fi
    if [ "$ack_test" = 1 ]; then
        # Install fresh host routes on the relay only, including the controls.
        echo "$defer" >/proc/sys/net/ipv4/tcp_backlog_ack_defer
        test "$(cat /proc/sys/net/ipv4/tcp_backlog_ack_defer)" = "$defer"
        for ns in client server; do
            test "$(ip netns exec "$ns" cat /proc/sys/net/ipv4/tcp_backlog_ack_defer)" = 1
        done
        set -- quickack "$quick"
        cwnd=10
        if [ -f /test/crestiw ] && [ "$round" -gt 1 ]; then
            cwnd=$(sed -n "${round}p" /test/crestiw)
            case "$cwnd" in 10|14) ;; *) exit 1 ;; esac
        fi
        case "$mode" in
            *rfstick2rw10fine|*rfstick[12]s2240r256w*fine) set -- "$@" initcwnd "$cwnd" ;;
            *rfstick2iw*fine)
                cwnd=${mode##*iw}
                cwnd=${cwnd%fine}
                set -- "$@" initcwnd "$cwnd"
                ;;
            *2432flight*fine)
                cwnd=${mode##*flight}
                cwnd=${cwnd%fine}
                set -- "$@" initcwnd "$cwnd"
                ;;
        esac
        first4=0
        first6=0
        case "$mode" in
            *2432first4fine) first4=6 ;;
            *2432first6fine) first6=6 ;;
            *2432pending3x9fine) first4=3; first6=9 ;;
            *2432pending9x3fine) first4=9; first6=3 ;;
            *rfstick2rw10fine) first4=10; first6=10 ;;
            *rfstick[12]s2240r256w*fine)
                first4=${case_mode##*w}
                first4=${first4%fine}
                first4=${first4%%p*}
                first6=$first4
                if [ -f /test/wide10 ]; then
                    test -s /test/stamp8
                    test "$first4" = "$(sed -n "${round}p" /test/wide10)"
                fi
                ;;
            *2432firstdualfine|*2432credit*fine|*2432soft32fine|*2432early*fine|*2432pending*fine) first4=6; first6=6 ;;
            *2432firstdual2fine) first4=2; first6=2 ;;
        esac
        # Keep the same total initial segments across four uploads per family.
        iw4=
        iw6=
        if [ -f /test/crestsplit ] && [ "$round" -gt 1 ]; then
            test "$cwnd" = 10 && test "$first4:$first6" = 10:10 || exit 1
            case "$(sed -n "${round}p" /test/crestsplit)" in
                0) iw4=10; iw6=10 ;;
                4) iw4=12; iw6=8 ;;
                6) iw4=8; iw6=12 ;;
                *) exit 1 ;;
            esac
            set -- quickack "$quick" initcwnd "$iw4"
        fi
        ip route replace 192.0.2.2/32 dev mape src 192.0.2.1 "$@" initrwnd "$first4"
        if [ -n "$iw6" ]; then set -- quickack "$quick" initcwnd "$iw6"; fi
        ip -6 route replace 2001:db8:3::2/128 via 2001:db8:1::2 dev wan "$@" initrwnd "$first6"
        ip route show exact 192.0.2.2/32 | check_ack_route mape "$quick" "$first4" "$iw4"
        ip -6 route show exact 2001:db8:3::2/128 | check_ack_route wan "$quick" "$first6" "$iw6"
        if [ -n "$iw4" ]; then echo "WAN_IW $round $iw4 $iw6"; fi
        echo "ACK_OPTIONS $round $quick $defer"
    fi
    # The peer comparison changes only the simulated server. Reset on every trial.
    ip netns exec server sysctl -q -w "net.ipv4.tcp_congestion_control=$server_cc"
    test "$(ip netns exec server cat /proc/sys/net/ipv4/tcp_congestion_control)" = "$server_cc"
    if [ "$steady_test" = 1 ] && [ "$queue" = fq ]; then
        case "$mode" in *fine) slack=1 ;; *) slack=10 ;; esac
        tc qdisc replace dev wan root fq timer_slack "${slack}us"
    else
        tc qdisc replace dev wan root "$queue"
    fi
    if [ "$batch_test" = 1 ]; then
        segs=65535
        case "$mode" in *2432batch*fine) segs=${mode##*batch}; segs=${segs%fine} ;; esac
        if [ -f /test/batch8 ] && [ "$round" -gt 1 ]; then
            test -s /test/stamp8
            segs=$(sed -n "${round}p" /test/batch8)
            case "$segs" in 65535|24) ;; *) exit 1 ;; esac
        fi
        ip link set wan gso_max_segs "$segs"
        ip link set mape gso_max_segs "$segs"
    fi
    ip link set wan gso_max_size "$size"
    ip link set mape gso_max_size "$size"
    tc qdisc show dev wan | grep "^qdisc $queue "
    echo "WAN_OPTIONS $round $queue $wan"
    ip -d link show wan | grep "gso_max_size $size "
    ip -d link show mape | grep "gso_max_size $size "
    echo "CASE $round $case_mode $direction $mib"
    if [ -f /test/crestgro ] && [ "$round" -gt 1 ]; then
        case "$(sed -n "${round}p" /test/crestgro)" in 0) gro=off ;; 1) gro=on ;; *) exit 1 ;; esac
        fraglist=off
        if [ -f /test/crestlist ]; then
            test "$gro" = off
            fraglist=$(sed -n "${round}p" /test/crestlist)
            case "$fraglist" in on|off) ;; *) exit 1 ;; esac
            echo "WAN_LIST $round $fraglist"
        fi
        wan_ethtool -K wan gro "$gro" rx-gro-list "$fraglist"
        check_wan_gro before
    fi
    if [ -f /test/batch8 ] && [ "$round" -gt 1 ]; then
        echo "BATCH8 $round $segs"
    fi
    if [ -f /test/margin ] && [ "$round" -gt 1 ]; then
        margin=$(sed -n "${round}p" /test/margin)
        case "$margin" in 0|1|2) ;; *) exit 1 ;; esac
        echo "WAN_MARGIN $round before $margin $(cat "$margin_stats")"
        if [ -f /test/delay8 ]; then
            delay_guard=$(sed -n "${round}p" /test/delay8)
            case "$delay_guard" in 0) delay_requested=N ;; 1) delay_requested=Y ;; *) exit 1 ;; esac
            test "$margin" = 1
            test "$(cat "$delay_switch")" = N
            echo "$delay_requested" >"$delay_switch"
            test "$(cat "$delay_switch")" = "$delay_requested"
            echo "DELAY8 $round before $delay_guard $(cat "$delay_switch") $(cat "$delay_stats")"
        fi
        if [ -f /test/sackus ]; then
            test "$delay_guard" = 1
            sack_us=$(sed -n "${round}p" /test/sackus)
            case "$sack_us" in 1000|100) ;; *) exit 1 ;; esac
            test "$(cat "$sack_path")" = 1000000
            echo "$((sack_us * 1000))" >"$sack_path"
            sack_snapshot before "$((sack_us * 1000))"
        elif [ -f /test/sacknr ]; then
            sack_limit=$(sed -n "${round}p" /test/sacknr)
            case "$sack_limit" in 44|8) ;; *) exit 1 ;; esac
            test "$(cat "$nr_path")" = 44
            echo "$sack_limit" >"$nr_path"
            sack_snapshot before 1000000 "$sack_limit"
        fi
        if [ -f /test/queue8 ]; then
            test "$delay_guard" = 1
            queue_guard=$(sed -n "${round}p" /test/queue8)
            case "$queue_guard" in 0) queue_requested=N ;; 1) queue_requested=Y ;; *) exit 1 ;; esac
            test "$(cat "$queue_switch")" = N
            echo "$queue_requested" >"$queue_switch"
            test "$(cat "$queue_switch")" = "$queue_requested"
            echo "QUEUE8 $round before $queue_guard $(cat "$queue_switch") $(cat "$queue_stats")"
        fi
        if [ -n "${extra_switch:-}" ]; then
            test "$delay_guard" = 1
            extra_guard=$(sed -n "${round}p" "/test/$extra")
            case "$extra_guard" in 0) extra_requested=N ;; 1) extra_requested=Y ;; *) exit 1 ;; esac
            test "$(cat "$extra_switch")" = N
            echo "$extra_requested" >"$extra_switch"
            test "$(cat "$extra_switch")" = "$extra_requested"
            echo "$extra_tag $round before $extra_guard $(cat "$extra_switch") $(cat "$extra_stats")"
            if [ -f /test/paceshift ]; then
                test "$extra_guard" = 1
                pace=$(sed -n "${round}p" /test/paceshift)
                case "$pace" in 9|10|12|13) ;; *) exit 1 ;; esac
                test "$(cat "$pace_switch")" = 10
                echo "$pace" >"$pace_switch"
                test "$(cat "$pace_switch")" = "$pace"
                if [ -f /test/pacestart ]; then
                    test "$pace" = 10
                    start_mib=$(sed -n "${round}p" /test/pacestart)
                    case "$start_mib" in 0|2|16) ;; *) exit 1 ;; esac
                    test "$(cat "$start_switch")" = 0
                    echo "$start_mib" >"$start_switch"
                    test "$(cat "$start_switch")" = "$start_mib"
                fi
                echo "PACE_SHIFT $round before $pace $(cat "$pace_switch") $(cat "$pace_stats")$(pace_extra)"
            fi
            if [ -n "${variant:-}" ]; then
                test "$extra_guard" = 1
                choice=$(sed -n "${round}p" "/test/$variant")
                case "$choice" in 0) variant_requested=N ;; 1) variant_requested=Y ;; *) exit 1 ;; esac
                test "$(cat "$variant_switch")" = N
                echo "$variant_requested" >"$variant_switch"
                test "$(cat "$variant_switch")" = "$variant_requested"
                echo "$variant_tag $round before $choice $(cat "$variant_switch") $(cat "$variant_stats")"
            fi
        fi
        if [ -f /test/probeup ]; then
            gain=$(sed -n "${round}p" /test/probeup)
            case "$gain" in 320) half=N ;; 288) half=Y ;; *) exit 1 ;; esac
            test "$margin" = 1
            test "$(cat "$probe_switch")" = N
            echo "$half" >"$probe_switch"
            test "$(cat "$probe_switch")" = "$half"
            echo "PROBE_UP $round before $gain $(cat "$probe_switch") $(cat "$probe_stats")"
        fi
    fi
    if [ -f /test/ackgap ] && [ "$round" -gt 1 ]; then
        case "$requested" in
            0) ack_setting=1 ;; # Observe with the same counters as the variants.
            20|40) ack_setting=$requested ;;
            *) exit 1 ;;
        esac
        test "$(cat "$ack_params/lab_ack_gap")" = 0
        echo "$ack_setting" >"$ack_params/lab_ack_gap"
        applied=$(cat "$ack_params/lab_ack_gap")
        test "$applied" = "$ack_setting"
        echo "ACK_GAP $round before $requested $applied $(cat "$ack_params/lab_ack_stats")"
    fi
    flight_us=
    rebound=
    inlet=
    guard8=
    case "$mode" in
        *c9250ts[01]fine|*c9250d*ts1fine)
            # Only the guest router's namespace. Check the original setting
            # between rounds, including when the control follows the variant.
            stamp_path=/proc/sys/net/ipv4/tcp_timestamps
            test "$(cat "$stamp_path")" = 1
            stamp=${mode##*ts}
            if [ -f /test/stamp8 ]; then
                test "$delay_guard" = 1
                stamp=${case_mode##*ts}
                test "${stamp%fine}" = "$(sed -n "${round}p" /test/stamp8)"
            fi
            if [ -f /test/down_ts ]; then
                test "$(uname -r)" = 6.12.112-relaywirelab
                test "$direction" = down8
                test "$first4" = 10
                stamp=${case_mode##*ts}
                test "${stamp%fine}" = "$(sed -n "${round}p" /test/down_ts)"
                echo "DOWN_TS $round ${stamp%fine}"
                if [ -f /test/down_gap ]; then
                    test "${stamp%fine}" = 0
                    test "$gap" = 1250
                    gap=$(sed -n "${round}p" /test/down_gap)
                    case "$gap" in 625|1250|1875) ;; *) exit 1 ;; esac
                    echo "DOWN_GAP $round $gap"
                fi
            fi
            export RELAY_STAMP=${stamp%fine}
            echo "$RELAY_STAMP" >"$stamp_path"
            test "$(cat "$stamp_path")" = "$RELAY_STAMP"
            for ns in client server; do
                test "$(ip netns exec "$ns" cat "$stamp_path")" = 1
            done
            echo "STAMP_SETTING $round $RELAY_STAMP"
            ;;
    esac
    if [ "$single_test" = 1 ]; then
        # Reset only the synthetic server's send ceiling before each connection.
        unset RELAY_SINGLE
        tx=$server_tx
        case "$mode" in
            single*peer) tx=$(echo "$server_tx" | awk '{print $1,$2,100663296}') ;;
        esac
        ip netns exec server sysctl -q -w "net.ipv4.tcp_wmem=$tx"
        actual=$(ip netns exec server cat /proc/sys/net/ipv4/tcp_wmem)
        test "$(echo "$actual" | awk '{print $1,$2,$3}')" = "$(echo "$tx" | awk '{print $1,$2,$3}')"
        test "$(ip netns exec client cat /proc/sys/net/ipv4/tcp_wmem)" = "$client_tx"
        test "$(cat /proc/sys/net/ipv4/tcp_wmem)" = "$relay_tx"
        case "$mode" in single*) echo "SINGLE_TX $round $actual"; export RELAY_SINGLE=1 ;; esac
    fi
    if [ -n "${RELAY_SYN_WINDOW:-}" ]; then echo "SYN_OPTIONS $round $first4 $first6"; fi
    if [ "$path_test" = 1 ]; then
        case "$mode" in *2432lan|*2432dual) lan_queue=fq ;; *) lan_queue=noqueue ;; esac
        if [ "$steady_test" = 1 ] && [ "$queue" = fq ]; then read_slack wan; fi
        case "$mode" in *2432map|*2432mapfine|*2432dual) map_queue=fq ;; *) map_queue=noqueue ;; esac
        path_queue lan "$lan_queue"
        path_queue mape "$map_queue"
        path_stats lan "$lan_queue" before
        path_stats mape "$map_queue" before
    fi
    case "$mode" in
        basepc|*pendingrfsofo[012]fine|*pendingrfsgain*fine|*pendingrfstick*fine) order_setup; order_sample before ;;
    esac
    if [ "$rps_test" = 1 ]; then
        case "$mode" in
            *pendingrfssplitfine) set_rps wan 55; set_rps lan aa ;;
            *pendingrfsswapfine) set_rps wan aa; set_rps lan 55 ;;
            *)
                if [ -f /test/crestrps ] && [ "$round" -gt 1 ]; then
                    wan_mask=$(sed -n "${round}p" /test/crestrps)
                    case "$wan_mask" in 0|ff) ;; *) exit 1 ;; esac
                    set_rps wan "$wan_mask"
                else
                    case "$mode" in group3840wan|group3840both*) set_rps wan ff ;; *) set_rps wan 0 ;; esac
                fi
                case "$mode" in group3840lan|group3840both*) set_rps lan ff ;; *) set_rps lan 0 ;; esac
                ;;
        esac
    fi
    case "$direction" in
        solo4) ids=0; expected4=$((expected4+1)); direction=down ;;
        solo6) ids=1; expected6=$((expected6+1)); direction=down ;;
        down8) ids=$(seq 8 15); expected4=$((expected4+4)); expected6=$((expected6+4)); direction=down ;;
        *) ids=$(seq 0 15); expected4=$((expected4+8)); expected6=$((expected6+8)) ;;
    esac
    # Use the same binary for the control and candidate, with fresh sockets.
    set -- -ready-file "/tmp/ready-$round" -lab-wan-lowat "$wan"
    case "$mode" in
        singlepeak*) peak=${mode#singlepeak}; set -- "$@" -lab-single-divisor 16 -lab-single-margin 6 -lab-single-peak "${peak%peer}" ;;
        singlebdp*) margin=${mode#singlebdp}; set -- "$@" -lab-single-divisor 16 -lab-single-margin "${margin%peer}" ;;
        singleauto*) divisor=${mode#singleauto}; set -- "$@" -lab-single-divisor "${divisor%peer}" ;;
        singlestep*) step=${mode#singlestep}; set -- "$@" -lab-single-step-kib "${step%peer}" ;;
    esac
    if [ "$bulk_test" = 1 ]; then set -- "$@" -lab-upload "$policy"; fi
    if [ "$leg_test" = 1 ]; then
        case "$mode" in *cubic) lan_cc=cubic ;; *) lan_cc=bbr ;; esac
        set -- "$@" -lab-lan-cc "$lan_cc"
        if [ "$mode" = group3840bothfq2432sendcubicfine ]; then set -- "$@" -lab-wan-cc cubic; fi
        if [ "$mode" = group3840bothfq2432lead120fine ]; then set -- "$@" -lab-lead; fi
        case "$mode" in
            *2432over*fine) ms=${mode##*over}; set -- "$@" -lab-overlap-ms "${ms%fine}" ;;
        esac
    fi
    if [ -f /test/active8 ]; then
        active=$(sed -n "${round}p" /test/active8)
        if [ "$active" = 6 ]; then gap=1875; fi
    fi
    if [ -f /test/gap8 ] && [ "$round" -gt 1 ]; then
        test "$gap" = 1250
        test "$direction" = both
        test "$(sed -n "${round}p" /test/fdwarm)" = 1
        gap=$(sed -n "${round}p" /test/gap8)
        case "$gap" in 0|1000|1250) ;; *) exit 1 ;; esac
        echo "GAP8 $round $gap"
        if [ -f /test/crestiw ]; then echo "CREST_IW $round $cwnd"; fi
    fi
    if [ "$gap" -gt 0 ]; then set -- "$@" -lab-start-us "$gap"; fi
    dial_count=0
    if [ "$mode" = group3840bothfq2432gapmixfine ]; then
        set -- "$@" -lab-shorten
        dial_count=$(echo "$ids" | wc -w)
    fi
    if [ -n "$group" ]; then
        set -- "$@" -lab-group-kib "$group"
        if [ "$clamp_test" = 1 ]; then
            case "$mode" in
                group3840bothfqlow) clamp=2880 ;;
                group3840bothfq2432s[0-9]*) clamp=2432; stage=${mode##*s} ;;
                group3840bothfq2432*) clamp=2432 ;;
                group3840bothfq[0-9]*) clamp=${mode##*fq} ;;
                *) exit 1 ;;
            esac
            set -- "$@" -lab-clamp-kib "$clamp"
            case "$mode" in
                *2432reservefine) set -- "$@" -lab-lift-kib 5504 -lab-opening-kib 1536 -lab-check-uploads ;;
                *2432auditfine) set -- "$@" -lab-lift-kib 3200 -lab-opening-kib 2432 -lab-check-uploads ;;
                *2432boostfine|*2432boost7fine)
                    threshold=8000
                    if [ "$mode" = group3840bothfq2432boost7fine ]; then threshold=7000; fi
                    set -- "$@" -lab-lift-kib 3200 -lab-opening-kib 1536 -lab-check-uploads -lab-boost-mbps "$threshold"
                    ;;
                *2432credit*fine|*2432soft32fine|*2432early*fine|*2432pending*fine)
                    ratio=32
                    case "$mode" in
                        *credit*fine) value=${mode##*credit}; ratio=${value%fine} ;;
                        *soft32fine) set -- "$@" -lab-soft-step ;;
                        *early128fine) set -- "$@" -lab-early-step ;;
                        *early32fine|*pending*fine) set -- "$@" -lab-soft-step -lab-early-step ;;
                    esac
                    set -- "$@" -lab-lift-kib 3200 -lab-opening-kib 1536 -lab-check-uploads -lab-credit-ratio "$ratio"
                    ;;
                *2432rank*fine)
                    step=${mode##*rank}
                    set -- "$@" -lab-lift-kib 3200 -lab-opening-kib 1536 -lab-check-uploads -lab-rank-kib "${step%fine}"
                    ;;
                *2432rise*fine|*2432each*fine)
                    case "$mode" in
                        *each*) step=${mode##*each}; set -- "$@" -lab-per-flow ;;
                        *) step=${mode##*rise} ;;
                    esac
                    set -- "$@" -lab-lift-kib 3200 -lab-opening-kib 1536 -lab-check-uploads -lab-rise-kib "${step%fine}"
                    ;;
                *2432quietfine|*2432promptfine|*2432flushfine|*2432promptflushfine|*2432unmergedfine|*2432first*fine|*2432sendcubicfine|*2432lead120fine|*2432directfine|*2432over*fine|*2432gap*fine|*2432batch*fine|*2432flight*fine) set -- "$@" -lab-lift-kib 3200 -lab-opening-kib 1536 -lab-check-uploads ;;
                *2432plainfine) set -- "$@" -lab-lift-kib 3200 -lab-opening-kib 2432 ;;
                *2432waitfine) set -- "$@" -lab-lift-kib 3200 -lab-opening-kib 1536 ;;
                *2432keepfine) set -- "$@" -lab-lift-kib 3200 -lab-wan-rx-kib 3840 ;;
                *2432widefine) set -- "$@" -lab-lift-kib 3200 -lab-wan-rx-kib 4608 ;;
                *2432watchfine) set -- "$@" -lab-lift-kib 2432 ;;
                *2432mildfine) set -- "$@" -lab-lift-kib 2688 ;;
                *2432liftfine) set -- "$@" -lab-lift-kib 3200 ;;
                *2432autofine) set -- "$@" -lab-lift-kib 3200 -lab-lan-rx-kib 0 ;;
                *2432edgefine) set -- "$@" -lab-lift-kib 3200 -lab-lan-rx-kib 1024 ;;
                *2432roomfine) set -- "$@" -lab-lift-kib 3200 -lab-lan-rx-kib 3840 ;;
            esac
            if [ "$stage" != 0 ]; then set -- "$@" -lab-stage-ms "$stage"; fi
        fi
        case "$direction" in
            up) peak=0 ;;
            both) peak=8 ;;
            down) peak=$(echo "$ids" | wc -w) ;;
        esac
    fi
    if [ -n "$ramp" ]; then
        set -- "$@" -lab-ramp-kib "${ramp%x*}" -lab-ramp-ms "${ramp#*x}"
    fi
    epoch=0
    unset RELAY_SPREAD
    affinity=0
    case "$mode" in *pendingrfs*fine) affinity=1; rfs_config before ;; esac
    case "$mode" in
        *2432pending*fine)
            epoch=$(/test/probe epoch)
            set -- "$@" -lab-epoch-us "${epoch%.*}${epoch#*.}"
            if [ "$mib" = timed10 ]; then set -- "$@" -lab-long; fi
            case "$mode" in
                *pendingrfs*fine)
                    set -- "$@" -lab-spread-ms 0
                    export RELAY_SPREAD=1
                    ;;
                *pendingpace*fine)
                    ms=${mode##*pendingpace}
                    set -- "$@" -lab-spread-ms "${ms%fine}"
                    export RELAY_SPREAD=1
                    ;;
                *pendingholdfine) set -- "$@" -lab-solo-policy hold ;;
                *pendingautofine) set -- "$@" -lab-solo-policy auto ;;
            esac
            ;;
    esac
    case "$mode" in
        *pendingrfscopy*fine)
            prefix=${mode##*rfscopy}
            workers=8
            case "$prefix" in 2x*) workers=2; prefix=${prefix#2x} ;; esac
            GOMAXPROCS="$workers" /test/tcp-relay "$@" -lab-worker-trace -lab-prefix-kib "${prefix%fine}" > /tmp/relay.log 2>&1 &
            ;;
        *pendingrfsbdp*fine)
            margin=${mode##*rfsbdp}
            GOMAXPROCS=2 /test/tcp-relay "$@" -lab-worker-trace -lab-group-margin "${margin%fine}" > /tmp/relay.log 2>&1 &
            ;;
        *pendingrfsstep*fine)
            step=${mode##*rfsstep}
            GOMAXPROCS=2 /test/tcp-relay "$@" -lab-worker-trace -lab-step-mib "${step%fine}" > /tmp/relay.log 2>&1 &
            ;;
        *pendingrfsfront[01]fine)
            front=${mode##*rfsfront}
            GOMAXPROCS=8 /test/tcp-relay "$@" -lab-worker-trace -lab-front "${front%fine}" > /tmp/relay.log 2>&1 &
            ;;
        basepc)
            /test/tcp-relay "$@" -lab-initial-reordering "$order" > /tmp/relay.log 2>&1 &
            ;;
        *pendingrfsofo[012]fine|*pendingrfsgain*fine|*pendingrfstick*fine)
            case "$mode" in
                *rfstick[12]s2240r*fine)
                    settle=2240
                    if [ -f /test/handoff8 ]; then
                        settle=$(sed -n "${round}p" /test/handoff8)
                        case "$settle/$gap" in 2176/1000|2240/1000|2240/1250) ;; *) exit 1 ;; esac
                        case "$case_mode" in
                            *"s${settle}r256w6p32"*) ;;
                            *s2176r256w10p32*) test -f /test/wide10 && test "$settle/$first4/$first6" = 2176/10/10 || exit 1 ;;
                            *) exit 1 ;;
                        esac
                    fi
                    ratio=${mode##*2240r}
                    ratio=${ratio%%w*}
                    pivot=36
                    case "$mode" in
                        *w6p*fine)
                            pivot=${mode##*w6p}
                            pivot=${pivot%fine}
                            case "$pivot" in
                                32c*)
                                    threshold=${pivot#32c}
                                    case "$threshold" in
                                        9250ts[01]) threshold=9250 ;;
                                        9250d64a[012]l*ts1|9250d64a2v[012345]l*ts1|9250d64a2v2u*l15ts1)
                                            profile=${threshold#9250d64a}
                                            case "$profile" in
                                                2v*)
                                                    rebound=${profile#2v}
                                                    rebound=${rebound%%l*}
                                                    case "$rebound" in
                                                        2u*)
                                                            inlet=${rebound#2u}
                                                            rebound=2
                                                            case "$inlet" in
                                                                2048eq[0123])
                                                                    guard8=${inlet#2048eq}
                                                                    inlet=2048e
                                                                    set -- "$@" -lab-guard8 "$guard8"
                                                                    ;;
                                                            esac
                                                            case "$inlet" in
                                                                *e) set -- "$@" -lab-inlet-kib "${inlet%e}" -lab-inlet-early
                                                                    inlet="${inlet%e} 64" ;;
                                                                *) set -- "$@" -lab-inlet-kib "$inlet" ;;
                                                            esac
                                                            ;;
                                                    esac
                                                    set -- "$@" -lab-rebound "$rebound"
                                                    profile=2l${profile##*l}
                                                    ;;
                                            esac
                                            policy=${profile%%l*}
                                            case "$profile" in
                                                ?l15ts1) flight_us=7500 ;;
                                                ?l18ts1) flight_us=10500 ;;
                                                ?l20ts1) flight_us=12500 ;;
                                                *) exit 1 ;;
                                            esac
                                            download_ratio=64
                                            if [ -f /test/down_step ]; then
                                                download_ratio=$(sed -n "${round}p" /test/down_step)
                                                case "$case_mode" in *d"$download_ratio"a2*) ;; *) exit 1 ;; esac
                                            fi
                                            set -- "$@" -lab-download-ratio "$download_ratio" -lab-flight8 "$policy"
                                            threshold=9250
                                            ;;
                                        9250d*ts1)
                                            download_ratio=${threshold#9250d}
                                            set -- "$@" -lab-download-ratio "${download_ratio%ts1}"
                                            threshold=9250
                                            ;;
                                        9250m*)
                                            capacity=${threshold#9250m}
                                            capacity=${capacity%p}
                                            case "$capacity" in
                                                1j1i[012])
                                                    idle_step=${capacity#1j1i}
                                                    set -- "$@" -lab-idle-step "$idle_step"
                                                    capacity=1j1
                                                    ;;
                                                1j1t[01])
                                                    trim=${capacity#1j1t}
                                                    set -- "$@" -lab-trim "$trim"
                                                    capacity=1j1
                                                    ;;
                                            esac
                                            case "$capacity" in
                                                1j[01])
                                                    rejoin=${capacity#1j}
                                                    set -- "$@" -lab-rejoin "$rejoin"
                                                    capacity=1
                                                    ;;
                                            esac
                                            threshold=9250
                                            set -- "$@" -lab-capacity "$capacity"
                                            ;;
                                        9250r*)
                                            span_ms=${threshold#9250r}
                                            case "$span_ms" in
                                                0i640|0i896)
                                                    set -- "$@" -lab-entry-kib "${span_ms#0i}"
                                                    span_ms=0
                                                    ;;
                                            esac
                                            threshold=9250
                                            set -- "$@" -lab-rescue-ms "$span_ms"
                                            ;;
                                        9250b[012])
                                            case "$threshold" in
                                                9250b0) bias=0 ;;
                                                9250b1) bias=128 ;;
                                                9250b2) bias=-128 ;;
                                            esac
                                            threshold=9250
                                            set -- "$@" -lab-bias-kib "$bias"
                                            ;;
                                        9250g*)
                                            stagger_ms=${threshold#9250g}
                                            threshold=9250
                                            set -- "$@" -lab-stagger-ms "$stagger_ms"
                                            ;;
                                    esac
                                    pivot=32
                                    case "$case_mode" in
                                        *c9100d*) test -f /test/wire; threshold=9100 ;;
                                    esac
                                    set -- "$@" -lab-cruise-mbps "$threshold"
                                    ;;
                            esac
                            set -- "$@" -lab-pivot-mib "$pivot"
                            ;;
                    esac
                    tick=${mode##*rfstick}
                    set -- "$@" -lab-opening-ms "${tick%%s*}" -lab-settle-kib "$settle" -lab-tail-ratio "${ratio%fine}"
                    ;;
                *rfstick2s2240tx*fine)
                    settle=2240
                    tx=${mode##*tx}
                    set -- "$@" -lab-opening-ms 2 -lab-settle-kib "$settle" -lab-tx-mib "${tx%fine}"
                    ;;
                *rfstick2s*fine) settle=${mode##*2s}; set -- "$@" -lab-opening-ms 2 -lab-settle-kib "${settle%fine}" ;;
                *rfstick2iw*fine|*rfstick2rw10fine) set -- "$@" -lab-opening-ms 2 ;;
                *rfstick*fine) tick=${mode##*tick}; set -- "$@" -lab-opening-ms "${tick%fine}" ;;
                *rfsgain277fine) set -- "$@" -lab-wan-gain-cc bbr ;;
                *rfsgain200fine) set -- "$@" -lab-wan-gain-cc bbr_g200 ;;
                *rfsgain150fine) set -- "$@" -lab-wan-gain-cc bbr_g150 ;;
            esac
            if [ -f /test/active8 ]; then
                set -- "$@" -lab-active8 "$active"
                if grep -qx 5 /test/active8; then set -- "$@" -lab-family8; fi
            fi
            if [ -f /test/minflow ]; then
                min_flow=$(sed -n "${round}p" /test/minflow)
                set -- "$@" -lab-min-flow-kib "$min_flow"
            fi
            if [ -f /test/coast8 ]; then
                coast=$(sed -n "${round}p" /test/coast8)
                if [ "$coast" = 8 ]; then
                    test -f /test/handoff8 && test "$settle/$gap" = 2176/1000 || exit 1
                elif [ -f /test/handoff8 ] && [ -f /test/wide10 ]; then
                    exit 1
                fi
                if [ -f /test/pick8 ]; then
                    test "$coast/$first4/$first6" = 8/10/10 && test ! -f /test/smooth8 || exit 1
                    pick=$(sed -n "${round}p" /test/pick8)
                    case "$pick" in 0|1|2) ;; *) exit 1 ;; esac
                    set -- "$@" -lab-pick8 "$pick"
                    if [ -f /test/bend8 ]; then
                        test "$pick" = 2 && test ! -f /test/phase8 && test ! -f /test/clock8 || exit 1
                        bend=$(sed -n "${round}p" /test/bend8)
                        if [ -f /test/front8 ]; then
                            front_us=$(sed -n "${round}p" /test/front8)
                            case "$bend/$front_us" in 0/1000|2/500) ;; *) exit 1 ;; esac
                        else
                            case "$bend" in 0|1) ;; *) exit 1 ;; esac
                        fi
                        set -- "$@" -lab-bend8 "$bend"
                    fi
                    if [ -f /test/front8 ]; then
                        test "$pick" = 2 && test ! -f /test/phase8 || exit 1
                        front_us=$(sed -n "${round}p" /test/front8)
                        case "$front_us" in 500|750|1000) ;; *) exit 1 ;; esac
                        set -- "$@" -lab-front8-us "$front_us"
                        if [ -f /test/windowlead ]; then
                            test "$front_us" = 1000
                            lead=$(sed -n "${round}p" /test/windowlead)
                            case "$lead" in 0|1|2) ;; *) exit 1 ;; esac
                            set -- "$@" -lab-window-lead "$lead"
                        fi
                        front_timer=-1
                        if [ -f /test/clock8 ]; then
                            front_timer=$(sed -n "${round}p" /test/clock8)
                            if [ -f /test/fixed8 ]; then
                                case "$front_us/$front_timer" in 1000/0|1000/1) ;; *) exit 1 ;; esac
                                echo "DIAL_TIMER $round $front_timer fixed"
                            else
                                case "$front_us/$front_timer" in 500/1|1000/0) ;; *) exit 1 ;; esac
                                echo "DIAL_TIMER $round $front_timer"
                            fi
                            set -- "$@" -lab-front8-timer "$front_timer"
                        fi
                    fi
                    if [ -f /test/phase8 ]; then
                        test "$pick" = 2
                        phase=$(sed -n "${round}p" /test/phase8)
                        case "$phase" in 0|1000|2000) ;; *) exit 1 ;; esac
                        set -- "$@" -lab-phase8-us "$phase"
                    fi
                fi
                set -- "$@" -lab-coast8 "$coast"
                if [ -f /test/fdwarm ]; then
                    case "$(uname -r)" in 6.12.112-relayrttdiplab|6.12.112-relayshiftlab) ;; *) exit 1 ;; esac
                    test "$extra_guard" = 1
                    warm=$(sed -n "${round}p" /test/fdwarm)
                    case "$warm" in 0|1) ;; *) exit 1 ;; esac
                    set -- "$@" -lab-fdwarm "$warm"
                    if [ -f /test/smooth8 ]; then
                        test "$warm" = 1
                        smooth=$(sed -n "${round}p" /test/smooth8)
                        case "$smooth" in
                            0|32|48) ;;
                            64) test "$coast/$settle/$gap" = 8/2176/1000 || exit 1 ;;
                            *) exit 1 ;;
                        esac
                        set -- "$@" -lab-smooth8 "$smooth"
                    fi
                    if [ -f /test/even8 ]; then
                        test "$warm" = 1
                        even=$(sed -n "${round}p" /test/even8)
                        case "$even" in 0|1) ;; *) exit 1 ;; esac
                        set -- "$@" -lab-even8 "$even"
                    fi
                fi
                if [ -f /test/openup ]; then
                    test "$extra" = rttdip && test "$extra_guard" = 1 || exit 1
                    floor=$(sed -n "${round}p" /test/openup)
                    case "$floor" in 896|640) ;; *) exit 1 ;; esac
                    set -- "$@" -lab-duplex-floor-kib "$floor"
                    echo "OPENUP $round $floor"
                fi
            fi
            if [ -f /test/damp8 ] || [ -f /test/dampstart ]; then
                if [ -f /test/dampstart ]; then
                    damp_label=DAMPSTART
                    damp=$(sed -n "${round}p" /test/dampstart)
                else
                    damp_label=DAMP8
                    damp=$(sed -n "${round}p" /test/damp8)
                fi
                set -- "$@" -lab-damp8 "$damp"
            fi
            if [ -f /test/stretch ]; then
                ceiling=$(sed -n "${round}p" /test/stretch)
                set -- "$@" -lab-stretch-kib "$ceiling"
            fi
            if [ -f /test/margin ]; then
                set -- "$@" -lab-wan-margin-cc "bbr_m$margin"
            fi
            set -- "$@" -lab-worker-trace -lab-initial-reordering "$order"
            if [ -f /test/cpuset8 ]; then
                mask=$(sed -n "${round}p" /test/cpuset8)
                echo "CPUSET8 $round $mask"
                GOMAXPROCS=2 /test/probe cpuset8 "$mask" "$@" > /tmp/relay.log 2>&1 &
            else
                GOMAXPROCS=2 /test/tcp-relay "$@" > /tmp/relay.log 2>&1 &
            fi
            ;;
        *pendingrfsbuf*fine)
            buf=${mode##*rfsbuf}
            GOMAXPROCS=2 /test/tcp-relay "$@" -lab-worker-trace -lab-down-buffer-kib "${buf%fine}" > /tmp/relay.log 2>&1 &
            ;;
        *pendingrfscpu[123]fine)
            workers=${mode##*rfscpu}
            GOMAXPROCS=${workers%fine} /test/tcp-relay "$@" -lab-worker-trace > /tmp/relay.log 2>&1 &
            ;;
        *pendingrfsgo[248]fine)
            workers=${mode##*rfsgo}
            GOMAXPROCS=${workers%fine} /test/tcp-relay "$@" -lab-worker-trace > /tmp/relay.log 2>&1 &
            ;;
        *) /test/tcp-relay "$@" > /tmp/relay.log 2>&1 & ;;
    esac
    relay=$!
    pids=
    case "$mode" in
        *pendingrfscpu[123]fine|*pendingrfsofo[012]fine|*pendingrfsgain*fine|*pendingrfstick*fine|*pendingrfsbuf*fine)
            /test/probe cpu "$round" "$relay" "$epoch" "$mib" >/tmp/relay-cpu &
            pids="$!"
            ;;
    esac
    if [ "$affinity" = 1 ]; then
        ip netns exec server /test/probe hystart trace "$round" "$epoch" >/tmp/hystart &
        pids="$pids $!"
    fi
    if [ "$bulk_test" = 1 ]; then egress before; fi
    if [ "$batch_test" = 1 ]; then batch_stats before; fi
    if [ "$epoch" = 0 ]; then
        case "$mib" in timed|timed10) epoch=$(/test/probe epoch) ;; esac
    fi
    if [ "$steady_test" = 1 ] && [ "$mib" = timed10 ]; then
        ip netns exec edge /test/probe meter uplink "$round" "$epoch" >/tmp/uplink &
        pids="$pids $!"
        ip netns exec core /test/probe meter downlink "$round" "$epoch" >/tmp/downlink &
        pids="$pids $!"
    fi
    if [ -n "$flight_us" ]; then
        flight_delay >/tmp/flight-delay &
        pids="$pids $!"
    fi
    if [ -f /test/quiet8 ] && [ "$round" -gt 1 ]; then
        quiet=$(sed -n "${round}p" /test/quiet8)
        echo "ACTIVE_LOAD $round $quiet"
        export RELAY_QUIET8="$quiet"
        if [ -f /test/share8 ]; then
            paced=$(sed -n "${round}p" /test/share8)
            echo "SHARE_LOAD $round $paced"
            export RELAY_PACED8="$paced"
        fi
    fi
    for i in $ids; do
        ip netns exec server /test/probe server "$i" "$round" "$mib" "$direction" "$epoch" "$server_cc" >"/tmp/s$i" &
        pids="$pids $!"
    done
    unset RELAY_QUIET8 RELAY_PACED8
    sleep 1
    test -f "/tmp/ready-$round" || { cat /tmp/relay.log; exit 1; }
    if [ -f /test/fdwarm ] && [ "$round" -gt 1 ]; then
        slots_before=$(awk '$1=="FDSize:" {print $2}' "/proc/$relay/status")
        test "$slots_before" = "$((64 + warm * 64))"
    fi
    before=$(retrans)
    if [ "$rps_test" = 1 ]; then softnet before; fi
    for i in $ids; do
        ip netns exec client /test/probe client "$i" "$round" "$mib" "$direction" "$epoch" cubic >"/tmp/c$i" &
        pids="$pids $!"
    done
    for pid in $pids; do wait "$pid" || { cat /tmp/relay.log; exit 1; }; done
    if [ -n "$flight_us" ]; then
        nsc edge qdisc change dev gw root netem delay 7500us limit 32000
        restored=$(read_delay_us edge gw)
        test "$restored" = 7500
        echo "FLIGHT_LINK $round $(cat /tmp/flight-delay) $restored"
    fi
    after=$(retrans)
    if [ -f /test/crestgro ] && [ "$round" -gt 1 ]; then check_wan_gro after; fi
    if [ -f /test/crestrps ] && [ "$round" -gt 1 ]; then
        for file in /sys/class/net/wan/queues/rx-*/rps_cpus; do
            actual=$(sed 's/,//g;s/^0*//;s/^$/0/' "$file")
            test "$actual" = "$wan_mask"
        done
        echo "WAN_RPS_END $round $actual"
    fi
    case "$mode" in basepc|*pendingrfsofo[012]fine|*pendingrfsgain*fine|*pendingrfstick*fine) order_sample after ;; esac
    case "$mode" in *pendingrfscpu[123]fine|*pendingrfsofo[012]fine|*pendingrfsgain*fine|*pendingrfstick*fine|*pendingrfsbuf*fine) cat /tmp/relay-cpu ;; esac
    if [ -n "$sack_default" ]; then
        compressed_after=$(compressed_acks)
        test "$compressed_after" -ge "$compressed_before"
        if [ "$sack_nr" = 0 ]; then test "$compressed_after" = "$compressed_before"; fi
        echo "SACK_BATCH $round $sack_default $sack_nr $compressed_before $compressed_after"
    fi
    if [ "$steady_test" = 1 ] && [ "$mib" = timed10 ]; then cat /tmp/uplink /tmp/downlink; fi
    if [ "$rps_test" = 1 ]; then softnet after; fi
    if [ "$affinity" = 1 ]; then
        cat /tmp/hystart
        ip netns exec server /test/probe hystart end "$round" "$epoch"
        rfs_config after
        echo 0 >/proc/sys/net/core/rps_sock_flow_entries
        rfs_queues wan 0 clear >/dev/null
        rfs_queues lan 0 clear >/dev/null
    fi
    if [ "$bulk_test" = 1 ]; then egress after; fi
    if [ "$batch_test" = 1 ]; then batch_stats after; fi
    if [ "$path_test" = 1 ]; then
        path_stats lan "$lan_queue" after
        path_stats mape "$map_queue" after
    fi
    # The download sender lives outside the relay's network namespace.
    ip netns exec server awk -v r="$round" '
        $1=="Tcp:" && $2=="RtoAlgorithm" {for(i=2;i<=NF;i++)if($i=="RetransSegs")k=i;next}
        $1=="Tcp:" && k {print "SERVER_RETRANS_TOTAL",r,$k;exit}' /proc/net/snmp
    memstat
    test -n "$before" && test -n "$after"
    for i in $ids; do cat "/tmp/s$i" "/tmp/c$i"; done
    echo "RETRANS $round $((after-before))"
    nsc edge -s qdisc show dev uplink
    nsc core -s qdisc show dev downlink
    if [ -f /test/wire ]; then
        echo "WIRE_TOTAL $round $(cat "$wire_stats")"
    fi
    check_tunnel "$round"
    if [ -f /test/fdwarm ] && [ "$round" -gt 1 ]; then
        slots_after=$(awk '$1=="FDSize:" {print $2}' "/proc/$relay/status")
        echo "FD_TABLE $round $warm $slots_before $slots_after"
        test "$slots_after" = 128
    fi
    kill -TERM "$relay"
    wait "$relay"
    if [ -f /test/margin ] && [ "$round" -gt 1 ]; then
        if [ -f /test/sackus ]; then
            sack_snapshot after "$((sack_us * 1000))"
            echo 1000000 >"$sack_path"
            sack_snapshot reset 1000000
        elif [ -f /test/sacknr ]; then
            sack_snapshot after 1000000 "$sack_limit"
            echo 44 >"$nr_path"
            sack_snapshot reset 1000000 44
        fi
        echo "WAN_MARGIN $round after $margin $(cat "$margin_stats")"
        if [ -f /test/queue8 ]; then
            test "$(cat "$queue_switch")" = "$queue_requested"
            echo "QUEUE8 $round after $queue_guard $(cat "$queue_switch") $(cat "$queue_stats")"
            echo N >"$queue_switch"
            test "$(cat "$queue_switch")" = N
            echo "QUEUE8 $round reset $queue_guard $(cat "$queue_switch") $(cat "$queue_stats")"
        fi
        if [ -n "${extra_switch:-}" ]; then
            if [ -n "${variant:-}" ]; then
                test "$(cat "$variant_switch")" = "$variant_requested"
                echo "$variant_tag $round after $choice $(cat "$variant_switch") $(cat "$variant_stats")"
                echo N >"$variant_switch"
                test "$(cat "$variant_switch")" = N
                echo "$variant_tag $round reset $choice $(cat "$variant_switch") $(cat "$variant_stats")"
            fi
            test "$(cat "$extra_switch")" = "$extra_requested"
            if [ -f /test/paceshift ]; then
                test "$(cat "$pace_switch")" = "$pace"
                echo "PACE_SHIFT $round after $pace $(cat "$pace_switch") $(cat "$pace_stats")$(pace_extra)"
                if [ -f /test/pacestart ]; then
                    test "$(cat "$start_switch")" = "$start_mib"
                    echo 0 >"$start_switch"
                    test "$(cat "$start_switch")" = 0
                fi
                echo 10 >"$pace_switch"
                test "$(cat "$pace_switch")" = 10
                echo "PACE_SHIFT $round reset $pace $(cat "$pace_switch") $(cat "$pace_stats")$(pace_extra)"
            fi
            echo "$extra_tag $round after $extra_guard $(cat "$extra_switch") $(cat "$extra_stats")"
            echo N >"$extra_switch"
            test "$(cat "$extra_switch")" = N
            echo "$extra_tag $round reset $extra_guard $(cat "$extra_switch") $(cat "$extra_stats")"
        fi
        if [ -f /test/delay8 ]; then
            test "$(cat "$delay_switch")" = "$delay_requested"
            echo "DELAY8 $round after $delay_guard $(cat "$delay_switch") $(cat "$delay_stats")"
            echo N >"$delay_switch"
            test "$(cat "$delay_switch")" = N
            echo "DELAY8 $round reset $delay_guard $(cat "$delay_switch") $(cat "$delay_stats")"
        fi
        if [ -f /test/probeup ]; then
            test "$(cat "$probe_switch")" = "$half"
            echo "PROBE_UP $round after $gain $(cat "$probe_switch") $(cat "$probe_stats")"
            echo N >"$probe_switch"
            test "$(cat "$probe_switch")" = N
            echo "PROBE_UP $round reset $gain $(cat "$probe_switch") $(cat "$probe_stats")"
        fi
    fi
    if [ -f /test/ackgap ] && [ "$round" -gt 1 ]; then
        # Allow ACKs for connection teardown to leave fq before sampling.
        sleep 1
        applied=$(cat "$ack_params/lab_ack_gap")
        test "$applied" = "$ack_setting"
        echo "ACK_GAP $round after $requested $applied $(cat "$ack_params/lab_ack_stats")"
        echo 0 >"$ack_params/lab_ack_gap"
        test "$(cat "$ack_params/lab_ack_gap")" = 0
        echo "ACK_RESET $round 0"
    fi
    if [ -n "${RELAY_STAMP:-}" ]; then
        test "$(cat "$stamp_path")" = "$RELAY_STAMP"
        echo 1 >"$stamp_path"
        test "$(cat "$stamp_path")" = 1
        echo "STAMP_RESTORED $round 1"
        unset RELAY_STAMP
    fi
    cat /tmp/relay.log
    if [ "$leg_test" = 1 ]; then
        test "$(grep -c '^LEGS ' /tmp/relay.log)" -eq "$(echo "$ids" | wc -w)"
    fi
    if [ -f /test/crestsplit ] && [ "$round" -gt 1 ]; then
        test "$flight_test" = 1
        awk -v base="$((5100 + 16 * round))" -v v4="$iw4" -v v6="$iw6" '
            $1=="CWND" {
                id=$2-base
                if (NF!=3 || id<0 || id>=16 || seen[id]++ || $3!=(id%2 ? v6 : v4)) exit 1
                n++
            }
            END {if (n!=16) exit 1}' /tmp/relay.log
    elif [ "$flight_test" = 1 ]; then
        test "$(grep -Ec "^CWND [0-9]+ $cwnd\$" /tmp/relay.log)" -eq "$(echo "$ids" | wc -w)"
    else
        test "$(grep -c '^CWND ' /tmp/relay.log)" -eq 0
    fi
    uploads=0
    if [ "$bulk_test" = 1 ]; then uploads=$(echo "$ids" | wc -w); fi
    test "$(grep -c '^UPLOAD ' /tmp/relay.log)" -eq "$uploads"
    if [ "$clamp_test" = 1 ] && [ -n "$group" ]; then
        grep -qx "CLAMP $clamp" /tmp/relay.log
    fi
    if [ "$stage" != 0 ] && [ "$direction" != up ]; then
        grep -Eq "^STAGE $stage 4 32 2432 [1-9][0-9]*$" /tmp/relay.log
    fi
    lan_sockets=0
    case "$mode" in *2432autofine|*2432edgefine|*2432roomfine) lan_sockets=$(echo "$ids" | wc -w) ;; esac
    test "$(grep -c '^LANSOCK ' /tmp/relay.log)" -eq "$lan_sockets"
    wan_space=0
    case "$mode" in *2432keepfine|*2432widefine) wan_space=1 ;; esac
    test "$(grep -c '^WANSPACE ' /tmp/relay.log)" -eq "$wan_space"
    case "$mode" in
        *2432directfine|*2432over*fine|*2432pending*fine)
            case "$direction" in
                up) test "$(grep -c '^OPENING ' /tmp/relay.log)" -eq 0 ;;
                *) grep -q '^OPENING ' /tmp/relay.log ;;
            esac
            ;;
        *2432plainfine|*2432waitfine|*2432auditfine|*2432quietfine|*2432promptfine|*2432flushfine|*2432promptflushfine|*2432unmergedfine|*2432first*fine|*2432sendcubicfine|*2432lead120fine|*2432reservefine|*2432gap*fine|*2432batch*fine|*2432flight*fine|*2432boostfine|*2432boost7fine|*2432credit*fine|*2432soft32fine|*2432early*fine|*2432rank*fine|*2432rise*fine|*2432each*fine) grep -q '^OPENING ' /tmp/relay.log ;;
        *) test "$(grep -c '^OPENING ' /tmp/relay.log)" -eq 0 ;;
    esac
    load_checks=0
    case "$mode" in *2432directfine|*2432over*fine|*2432pending*fine) if [ "$direction" != up ]; then load_checks=1; fi ;; esac
    case "$mode" in *2432auditfine|*2432quietfine|*2432promptfine|*2432flushfine|*2432promptflushfine|*2432unmergedfine|*2432first*fine|*2432sendcubicfine|*2432lead120fine|*2432reservefine|*2432gap*fine|*2432batch*fine|*2432flight*fine|*2432boostfine|*2432boost7fine|*2432credit*fine|*2432soft32fine|*2432early*fine|*2432rank*fine|*2432rise*fine|*2432each*fine) load_checks=1 ;; esac
    test "$(grep -c '^OPENLOAD ' /tmp/relay.log)" -eq "$load_checks"
    test "$(grep -c '^DIAL ' /tmp/relay.log)" -eq "$dial_count"
    case "$mode" in
        singlestep*) test "$(grep -c "^SINGLE_RAMP ${step%peer} " /tmp/relay.log)" -eq 1 ;;
        *) test "$(grep -c '^SINGLE_RAMP ' /tmp/relay.log)" -eq 0 ;;
    esac
    case "$mode" in
        singleauto*) test "$(grep -c "^SINGLE_AUTO ${divisor%peer} " /tmp/relay.log)" -eq 1 ;;
        *) test "$(grep -c '^SINGLE_AUTO ' /tmp/relay.log)" -eq 0 ;;
    esac
    case "$mode" in
        singlepeak*) test "$(grep -c "^SINGLE_BDP 6/${peak%peer} " /tmp/relay.log)" -eq 1 ;;
        singlebdp*) test "$(grep -c "^SINGLE_BDP ${margin%peer} " /tmp/relay.log)" -eq 1 ;;
        *) test "$(grep -c '^SINGLE_BDP ' /tmp/relay.log)" -eq 0 ;;
    esac
    case "$mode:$direction" in
        *pendingrfsbuf*fine:both|*pendingrfsbuf*fine:down) bodies=8 ;;
        *) bodies=0 ;;
    esac
    test "$(grep -c '^DOWN_COPY ' /tmp/relay.log)" -eq "$bodies"
    case "$mode" in
        *rfstick[12]s*fine)
            test "$(grep -c '^SETTLE ' /tmp/relay.log)" -eq 1
            grep -qx "SETTLE ${settle%fine}" /tmp/relay.log
            tick=${mode##*rfstick}
            grep -qx "CADENCE ${tick%%s*}" /tmp/relay.log
            ;;
        *) test "$(grep -c '^SETTLE ' /tmp/relay.log)" -eq 0 ;;
    esac
    case "$mode" in
        *rfstick[12]s2240r*fine)
            test "$(grep -c '^TAKEOFF ' /tmp/relay.log)" -eq 1
            grep -qx "TAKEOFF $pivot ${ratio%fine}" /tmp/relay.log
            case "$mode" in
                *w6p32c*fine)
                    test "$(grep -c '^CRUISE ' /tmp/relay.log)" -eq 1
                    grep -qx "CRUISE $threshold" /tmp/relay.log
                    case "$mode" in
                        *c9250d*ts1fine)
                            grep -qx "DOWNLOAD_RATIO ${download_ratio%ts1}" /tmp/relay.log
                            if [ -n "$flight_us" ]; then
                                grep -qx "FLIGHT8 $policy" /tmp/relay.log
                                if [ -n "$guard8" ]; then grep -qx "GUARD8 $guard8" /tmp/relay.log; fi
                                if [ -n "$inlet" ]; then grep -qx "INLET $inlet" /tmp/relay.log; fi
                                if [ -n "$rebound" ]; then grep -qx "REBOUND $rebound" /tmp/relay.log; fi
                            fi
                            ;;
                        *c9250m1j*fine)
                            grep -qx "CAPACITY 1" /tmp/relay.log
                            grep -qx "REJOIN $rejoin" /tmp/relay.log
                            case "$mode" in *pfine) grep -q '^WAKE ' /tmp/relay.log ;; esac ;;
                        *c9250m*fine) grep -qx "CAPACITY $capacity" /tmp/relay.log ;;
                        *c9250r*fine) grep -qx "RESCUE $span_ms" /tmp/relay.log ;;
                        *c9250b*fine) grep -qx "BIAS $bias" /tmp/relay.log ;;
                        *c9250g*fine) grep -qx "STAGGER $stagger_ms" /tmp/relay.log ;;
                    esac
                    ;;
            esac
            ;;
    esac
    case "$mode" in
        *rfstick2s2240tx*fine)
            test "$(grep -c '^TXPLAN ' /tmp/relay.log)" -eq 1
            grep -qx "TXPLAN ${tx%fine}" /tmp/relay.log
            test "$(grep -c '^TXBUF ' /tmp/relay.log)" -eq "$(grep -c '^SLOT ' /tmp/relay.log)"
            ;;
        *) test "$(grep -Ec '^(TXPLAN|TXBUF) ' /tmp/relay.log)" -eq 0 ;;
    esac
    case "$mode:$direction" in
        *c9250b[012]fine:both)
            test "$(grep -c '^RANKING ' /tmp/relay.log)" -eq 1
            grep -q '^SHARES ' /tmp/relay.log
            ;;
        *) test "$(grep -Ec '^(RANKING|SHARES) ' /tmp/relay.log)" -eq 0 ;;
    esac
    case "$mode:$direction" in
        *c9250r*fine:both) test "$(grep -c '^RAMP_END ' /tmp/relay.log)" -eq 1 ;;
        *) test "$(grep -c '^RAMP_END ' /tmp/relay.log)" -eq 0 ;;
    esac
    case "$mode" in
        *c9250m1j1i*fine) grep -qx "IDLE_STEP $idle_step" /tmp/relay.log ;;
        *) test "$(grep -c '^IDLE_STEP ' /tmp/relay.log)" -eq 0 ;;
    esac
    case "$mode" in
        *c9250m1j1t*fine) grep -qx "TRIM $trim" /tmp/relay.log ;;
        *) test "$(grep -c '^TRIM ' /tmp/relay.log)" -eq 0 ;;
    esac
    case "$mode" in
        *c9250m1j*fine) ;;
        *) test "$(grep -Ec '^(REJOIN|WAKE) ' /tmp/relay.log)" -eq 0 ;;
    esac
    if [ -f /test/active8 ] && [ "$round" -gt 1 ]; then
        grep -qx "ACTIVE8 $active" /tmp/relay.log
    fi
    if [ -f /test/minflow ] && [ "$round" -gt 1 ]; then
        grep -qx "MINFLOW $min_flow" /tmp/relay.log
    fi
    if [ -f /test/coast8 ] && [ "$round" -gt 1 ]; then
        grep -qx "COAST8 $coast" /tmp/relay.log
        if [ -f /test/windowlead ]; then grep -qx "WINDOW_LEAD $lead" /tmp/relay.log; fi
        if [ -f /test/bend8 ]; then grep -qx "BEND8 $bend" /tmp/relay.log; fi
        if [ -f /test/pick8 ]; then
            if [ -f /test/front8 ]; then
                awk -v us="$front_us" -v timer="$front_timer" '$1=="FRONT8" {
                    if ($2!=us || $3!=n++ || (timer<0 ? NF!=5 : NF!=7 || $6!=timer || $7<$5)) exit 1
                }
                    END {if(n!=16) exit 1}' /tmp/relay.log
            fi
            if [ -f /test/phase8 ]; then
                if [ "$phase" = 1000 ]; then
                    grep -qx 'PHASE8 1000 2' /tmp/relay.log
                else
                    grep -qx "PHASE8 $phase" /tmp/relay.log
                fi
            fi
            awk -v pick="$pick" '$1=="PICK8" {if (NF!=8 || $3!=pick || $4!=n++) exit 1}
                END {if (n!=16) exit 1}' /tmp/relay.log
        fi
        if [ -f /test/smooth8 ]; then grep -qx "SMOOTH8 $smooth" /tmp/relay.log; fi
        if [ -f /test/even8 ]; then grep -qx "EVEN8 $even" /tmp/relay.log; fi
        if [ -f /test/fdwarm ]; then
            awk -v enabled="$warm" '
                $1=="FDWARM" {n++; if (NF!=4 || $2!=enabled || $3!=128*enabled-1 || $4<0) exit 1}
                END {if (n!=1) exit 1}' /tmp/relay.log
        fi
        if [ -f /test/openup ]; then
            awk -v floor="$floor" '
                $1=="OPENLOAD" {loads++; if ($4<1 || $5!=floor) exit 1}
                $1=="OPENING" {ticks++; if ($2!=floor || $7<floor) exit 1}
                END {if (loads!=1 || !ticks) exit 1}' /tmp/relay.log
        fi
        if [ -f /test/burst8 ]; then grep -qx "BURST8 bbr_m$margin" /tmp/relay.log; fi
        if [ -f /test/burst8 ] || grep -qx 7 /test/coast8; then
            test "$(grep -c '^CROSS_TICK ' /tmp/relay.log)" -eq "$((1 + $(grep -c '^LIFT ' /tmp/relay.log)))"
        fi
    fi
    if { [ -f /test/damp8 ] || [ -f /test/dampstart ]; } && [ "$round" -gt 1 ]; then
        grep -qx "$damp_label $damp" /tmp/relay.log
    fi
    if [ -f /test/stretch ] && [ "$round" -gt 1 ]; then
        grep -qx "STRETCH $ceiling" /tmp/relay.log
    fi
    if [ -f /test/active8 ] && [ "$round" -gt 1 ] && [ "$active" = 4 ]; then
        test "$(grep -c '^ACTIVE_OFFSET ' /tmp/relay.log)" -le 1
    elif [ -f /test/active8 ] && [ "$round" -gt 1 ] && [ "$active" = 13 ]; then
        test "$(grep -c '^ACTIVE_OFFSET ' /tmp/relay.log)" -le 7
    elif [ -f /test/share8 ] && [ "$round" -gt 1 ] && [ "$active" = 7 ]; then
        test "$(grep -c '^ACTIVE_OFFSET ' /tmp/relay.log)" -le 7
    elif [ -f /test/share8 ] && [ "$round" -gt 1 ] && [ "$active" -ge 8 ]; then
        test "$(grep -c '^ACTIVE_OFFSET ' /tmp/relay.log)" -le "$(grep -c '^LIFT ' /tmp/relay.log)"
    else
        test "$(grep -c '^ACTIVE_OFFSET ' /tmp/relay.log)" -eq 0
    fi
    if [ -f /test/active8 ] && [ "$round" -gt 1 ] && grep -qx 5 /test/active8; then
        test "$(grep -c '^FAMILY_DIAL ' /tmp/relay.log)" -eq 16
    else
        test "$(grep -c '^FAMILY_DIAL ' /tmp/relay.log)" -eq 0
    fi
    lines=$(grep -Evc '^(SINGLE_BDP|SINGLE_AUTO|SINGLE_RAMP|CWND|DIAL|LEGS|UPLOAD|CLAMP|STAGE|LIFT|LIFT_END|LANSOCK|WANSPACE|BOOST|CREDIT|HEADROOM|CADENCE|SETTLE|CRUISE|DOWNLOAD_RATIO|FLIGHT8|REBOUND|INLET|INLET_SET|INLET_Q|GUARD8|ARRIVAL|CROSS_TICK|BURST8|FLIGHT_BUF|STRETCH|COAST8|ACTIVE8|ACTIVE_RX|ACTIVE_END|ACTIVE_OFFSET|FAMILY_DIAL|MINFLOW|DAMP8|DAMPSTART|STAGGER|CAPACITY|REJOIN|WAKE|IDLE_STEP|TRIM|RCVMEM|RESCUE|RAMP_END|BIAS|RANKING|SHARES|RESIZE|TXPLAN|TXBUF|UNSENT|SPREAD|SLOT|FDWARM|WINDOW_LEAD|BEND8|FRONT8|PHASE8|PHASE_STEP|PICK8|SMOOTH8|EVEN8|EVEN_HOLD|WORKERS|REORDER_BEGIN|REORDER_END|DOWN_COPY|PREFIX|FRONT|TAKEOFF|SOLO|RESTORE|RANK|LEAD|OVERLAP|PERFLOW|OPENING|OPENLOAD) ' /tmp/relay.log)
    if [ -n "$group" ]; then
        test "$lines" -eq 2
        shrunk=0
        widened=0
        if [ "$peak" -ge 8 ]; then shrunk=$peak; widened=7; fi
        grep -qx "GROUP $group $peak $shrunk $widened 0" /tmp/relay.log
    elif [ -n "$ramp" ]; then
        test "$lines" -eq 2
        count=16
        if [ "$ids" = 0 ] || [ "$ids" = 1 ]; then count=0; fi
        grep -qx "RAMP ${ramp%x*} ${ramp#*x} $count $count 0" /tmp/relay.log
    else
        test "$lines" -eq 1
    fi
    if [ "$gap" -gt 0 ] || [ -f /test/gap8 ]; then grep -q " lab-start-us=$gap\$" /tmp/relay.log; fi
done </test/trials
if [ "$(uname -r)" = 6.12.112-relay3lab ] || [ "$(uname -r)" = 6.12.112-relaygainlab ] ||
    [ "$(uname -r)" = 6.12.112-relayacklab ] || [ -f /test/margin ]; then
    # Read TCP_CC_INFO in the relay's namespace, outside the timed transfers.
    ip addr replace 127.0.0.1/8 dev lo
    if [ "$(uname -r)" = 6.12.112-relaygainlab ]; then
        /test/probe gains
    fi
    /test/check-bbr3 listen 127.0.0.1 &
    peer=$!
    sleep 1
    /test/check-bbr3 connect 127.0.0.1
    wait "$peer"
fi
rules=$(nft list chain inet lab dstnat)
echo "$rules"
echo "$rules" | grep -q "ip daddr 192\.0\.2\.2 .*counter packets $expected4 bytes"
echo "$rules" | grep -q "ip6 daddr 2001:db8:3::2 .*counter packets $expected6 bytes"
check_tunnel end
echo RELAY-PASS
trap - EXIT
/bin/busybox poweroff -f
