#!/bin/sh
# Run only in a disposable privileged OpenWrt container with ip-full and python3.
set -eu
cd /w
sh -n tcp-relay.init
sh -n build.sh
echo 'shell syntax OK'
cp tcp-relay /usr/sbin/tcp-relay
cp tcp-relay.init /etc/init.d/tcp-relay
cp tcp-relay.config /etc/config/tcp-relay
chmod 755 /usr/sbin/tcp-relay /etc/init.d/tcp-relay
uci set tcp-relay.main.enabled=1
uci set tcp-relay.main.lan_ipv6_prefix=2001:db8:1::/64
uci add_list tcp-relay.main.client_mac=02:00:00:00:00:10
uci add_list tcp-relay.main.client_ipv4=192.0.2.2
uci commit tcp-relay

mkdir -p /var/run/ubus /var/lock
ip netns add client
ip netns add server
ip link add br-lan type veth peer name client0 netns client
ip link add server-link type veth peer name server0 netns server
ip link set br-lan up
ip link set server-link up
ip link set lo up
ip -n client link set client0 address 02:00:00:00:00:10 up
ip -n server link set server0 up
ip -n client link set lo up
ip -n server link set lo up

ip addr add 192.0.2.1/24 dev br-lan
ip addr add 198.51.100.1/24 dev server-link
ip -n client addr add 192.0.2.2/24 dev client0
ip -n server addr add 198.51.100.2/24 dev server0
ip -n client route add default via 192.0.2.1
ip -n server route add default via 198.51.100.1
ip -6 addr add 2001:db8:1::1/64 dev br-lan nodad
ip -6 addr add 2001:db8:2::1/64 dev server-link nodad
ip -n client -6 addr add 2001:db8:1::2/64 dev client0 nodad
ip -n server -6 addr add 2001:db8:2::2/64 dev server0 nodad
ip -n client -6 route add default via 2001:db8:1::1
ip -n server -6 route add default via 2001:db8:2::1

# Require a generated accept rule to pass the initial SYN. IPv6 discovery
# uses the template's built-in ICMPv6 handling, enabled explicitly here.
cat > /etc/config/firewall <<'EOF'
config defaults
	option input 'REJECT'
	option output 'ACCEPT'
	option forward 'REJECT'
config rule
	option name 'Test IPv6 neighbor discovery'
	option src '*'
	option proto 'icmp'
	option family 'ipv6'
	option target 'ACCEPT'
EOF
/sbin/ubusd &
for attempt in $(seq 10); do
	[ ! -S /var/run/ubus/ubus.sock ] || break
	sleep 1
done
[ -S /var/run/ubus/ubus.sock ]
fw4 start
nft list chain inet fw4 dstnat >/dev/null
mkdir -p /var/run/tcp-relay
touch /var/run/tcp-relay/enabled
/etc/init.d/tcp-relay run_relay &
supervisor=$!
trap 'kill -TERM "$supervisor" 2>/dev/null || true; wait "$supervisor" || true' EXIT
for attempt in $(seq 10); do
	if nft list chain inet fw4 dstnat | grep -q 'comment "tcp-relay"'; then break; fi
	kill -0 "$supervisor"
	sleep 1
done

fw4 print > /tmp/tcp-relay-rules.nft
nft -c -f /tmp/tcp-relay-rules.nft
echo 'generated fw4 inet rules pass nft -c -f'
for chain in dstnat input; do
	cat "/usr/share/nftables.d/chain-pre/$chain/30-tcp-relay.nft"
done

cat > /tmp/transfer.py <<'PY'
import hashlib
import socket
import sys

mode, host, expected_peer = sys.argv[1:]
size = 200 * 1024 * 1024
chunk = 1024 * 1024
family = socket.AF_INET6 if ":" in host else socket.AF_INET
with open("/tmp/payload", "rb") as payload:
    expected = hashlib.file_digest(payload, "sha256").hexdigest()


def receive(conn):
    digest = hashlib.sha256()
    count = 0
    while data := conn.recv(chunk):
        digest.update(data)
        count += len(data)
    assert (count, digest.hexdigest()) == (size, expected), (count, digest.hexdigest())
    print(f"{mode} received {count} bytes sha256={expected} and EOF", flush=True)


def send(conn):
    with open("/tmp/payload", "rb") as payload:
        assert conn.sendfile(payload) == size
    conn.shutdown(socket.SHUT_WR)


if mode == "server":
    with socket.socket(family, socket.SOCK_STREAM) as listener:
        listener.bind((host, 8080))
        listener.settimeout(20)
        listener.listen(1)
        open("/tmp/server-ready", "w").close()
        conn, peer = listener.accept()
        with conn:
            conn.settimeout(30)
            assert peer[0] == expected_peer, peer
            print(f"server {host} saw peer {peer[0]}", flush=True)
            receive(conn)
            send(conn)
else:
    source = (expected_peer, 0) if expected_peer else None
    with socket.create_connection((host, 8080), timeout=30, source_address=source) as conn:
        send(conn)
        receive(conn)
PY
dd if=/dev/urandom of=/tmp/payload bs=1M count=200 2>/dev/null
transfer() {
	echo "transfer from ${3:-default source} to $1, expected server peer $2"
	rm -f /tmp/server-ready
	ip netns exec server python3 /tmp/transfer.py server "$1" "$2" &
	server_pid=$!
	while [ ! -e /tmp/server-ready ]; do kill -0 "$server_pid"; sleep 1; done
	ip netns exec client python3 /tmp/transfer.py client "$1" "${3:-}"
	wait "$server_pid"
}
# Use just the IPv4 selector for IPv4 and the MAC selector for IPv6.
ip -n client link set client0 address 02:00:00:00:00:20
transfer 198.51.100.2 198.51.100.1
ip -n client link set client0 address 02:00:00:00:00:10
# Refresh the router's IPv6 neighbor entry after changing the test MAC.
ip -6 neigh flush dev br-lan
transfer 2001:db8:2::2 2001:db8:2::1
nft list chain inet fw4 dstnat | grep 'comment "tcp-relay"'

kill -TERM "$supervisor"
wait "$supervisor"
trap - EXIT
for chain in dstnat input; do
	path="/usr/share/nftables.d/chain-pre/$chain/30-tcp-relay.nft"
	[ ! -e "$path" ] && [ ! -L "$path" ]
	rules="$(nft list chain inet fw4 "$chain")"
	if printf '%s\n' "$rules" | grep -q 'comment "tcp-relay"'; then exit 1; fi
done
echo 'SIGTERM removed both include files and active rules'

render_all() {
	sh -ec '
		. /lib/functions.sh
		extra_command() { :; }
		. /etc/init.d/tcp-relay
		relay_config && relay_render "$1"
	' render "$1"
}

check_rendered() {
	local dir="$1"
	mkdir -p "$dir"
	render_all "$dir"
	cat > "$dir/test.nft" <<EOF
table inet tcp_relay_test {
	chain dstnat {
		type nat hook prerouting priority dstnat; policy accept;
		include "$dir/dstnat.nft"
	}
	chain input {
		type filter hook input priority filter; policy accept;
		include "$dir/input.nft"
	}
}
EOF
	nft -c -f "$dir/test.nft"
	echo "nft -c -f passed: $dir"
	echo 'dstnat:'
	cat "$dir/dstnat.nft"
	echo 'input:'
	cat "$dir/input.nft"
}

uci set tcp-relay.main.all_clients=1
# The old allowlists deliberately select neither of the all-mode clients.
uci delete tcp-relay.main.client_mac
uci delete tcp-relay.main.client_ipv4
uci add_list tcp-relay.main.client_mac=02:00:00:00:00:ff
uci add_list tcp-relay.main.client_ipv4=192.0.2.254
uci commit tcp-relay
check_rendered /tmp/all-default
if grep -qE 'ether saddr|ip saddr|192\.0\.2\.254' /tmp/all-default/dstnat.nft /tmp/all-default/input.nft; then exit 1; fi

uci add_list tcp-relay.main.lan_iface=lan-test_1.30
uci add_list tcp-relay.main.lan_iface=lab-extra.2
uci add_list tcp-relay.main.exclude_ipv4=192.0.2.4
uci add_list tcp-relay.main.exclude_ipv4=192.0.2.6/31
uci add_list tcp-relay.main.exclude_mac=02:00:00:00:00:44
uci commit tcp-relay
check_rendered /tmp/all-exclusions

reject_config() {
	local field="$1" value="$2"
	uci add_list "tcp-relay.main.$field=$value"
	if render_all /tmp/all-exclusions; then
		echo "invalid $field value accepted: $value" >&2
		exit 1
	fi
	uci revert tcp-relay
}
reject_config exclude_ipv4 256.0.0.1
reject_config exclude_ipv4 192.0.2.0/33
reject_config exclude_ipv4 192.0.02.1
reject_config exclude_mac 02:00:00:00:00:gg
reject_config lan_iface 'eth1/30'
reject_config lan_iface 'eth1 eth2'
reject_config lan_iface 'eth1
eth2'
echo 'invalid source exclusions and interface names rejected'

# Use an interface outside the default set and allow ordinary forwarding
# so an excluded source can reach the server without using the relay.
ip link set br-lan down
ip link set br-lan name lan-test_1.30
ip link set lan-test_1.30 up
ip -6 addr replace 2001:db8:1::1/64 dev lan-test_1.30 nodad
sysctl -w net.ipv4.ip_forward=1 net.ipv6.conf.all.forwarding=1
uci set firewall.@defaults[0].forward=ACCEPT
uci commit firewall
fw4 reload
for source in 192.0.2.3 192.0.2.4 192.0.2.6; do
	ip -n client addr add "$source/24" dev client0
done

/sbin/procd -S -s /var/run/ubus/ubus.sock &
for attempt in $(seq 10); do
	if ubus list service 2>/dev/null | grep -qx service; then break; fi
	sleep 1
done
wait_for_relay() {
	for attempt in $(seq 10); do
		if nft list chain inet fw4 dstnat | grep -q 'comment "tcp-relay"'; then return 0; fi
		sleep 1
	done
	return 1
}

/etc/init.d/tcp-relay start
trap '/etc/init.d/tcp-relay stop' EXIT
wait_for_relay
nft list chain inet fw4 dstnat | grep -F '"lan-test_1.30"' | grep -F '"lab-extra.2"'
transfer 198.51.100.2 198.51.100.1 192.0.2.2
transfer 198.51.100.2 192.0.2.4 192.0.2.4
transfer 198.51.100.2 192.0.2.6 192.0.2.6
transfer 2001:db8:2::2 2001:db8:2::1 2001:db8:1::2
ip -n client link set client0 address 02:00:00:00:00:22
transfer 198.51.100.2 198.51.100.1 192.0.2.3
ip -n client link set client0 address 02:00:00:00:00:44
ip neigh flush dev lan-test_1.30
ip -6 neigh flush dev lan-test_1.30
transfer 198.51.100.2 192.0.2.3 192.0.2.3
transfer 2001:db8:2::2 2001:db8:1::2 2001:db8:1::2
ip -n client link set client0 address 02:00:00:00:00:22
ip neigh flush dev lan-test_1.30
ip netns exec client python3 - <<'PY'
import socket

try:
    with socket.create_connection(("192.0.2.1", 18081), timeout=3):
        raise AssertionError("direct connection to relay unexpectedly passed INPUT")
except ConnectionRefusedError:
    print("direct connection to the relay port rejected by INPUT")
PY

# With no allowlist at all the service still starts.
/etc/init.d/tcp-relay stop
uci delete tcp-relay.main.client_mac
uci delete tcp-relay.main.client_ipv4
uci commit tcp-relay
/etc/init.d/tcp-relay start
wait_for_relay
transfer 198.51.100.2 198.51.100.1 192.0.2.3
/etc/init.d/tcp-relay stop
trap - EXIT
for chain in dstnat input; do
	rules="$(nft list chain inet fw4 "$chain")"
	if printf '%s\n' "$rules" | grep -q 'comment "tcp-relay"'; then exit 1; fi
done
echo 'procd stopped all-client interception with no rules remaining'
