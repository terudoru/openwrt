#!/bin/bash
# Reproduce the isolated WAN dial tests with lab patches, never a live router.
set -euo pipefail
export LC_ALL=C
lab=$(cd "$(dirname "$0")" && pwd)
parent=$(realpath "${1:?provide the relay-replay build directory}")
rootfs="$parent/downloads/openwrt-25.12.6-x86-64-generic-targz-rootfs.tar.gz"
suite=${2:-start}
duplex_gap=${RELAY_DUPLEX_GAP_US:-}
handoff=${RELAY_HANDOFF:-0}
kernel_rel=v3/bzImage-relay3-lab
if [[ $suite == wangain ]]; then kernel_rel=gain/bzImage-relaygain-lab; fi
if [[ $suite == ackgap ]]; then kernel_rel=ack/bzImage-relayack-lab; fi
if [[ $suite == margin ]]; then kernel_rel=pace/bzImage-relaypace-lab; fi
if [[ $suite == wire || $suite == wirefit || $suite == stretch || $suite == damp8 || $suite == dampstart || $suite == coast8 || $suite == surge8 || $suite == minflow || $suite == active8 ]]; then kernel_rel=ether/bzImage-relaywire-lab; fi
if [[ $suite == probeup ]]; then kernel_rel=probe/bzImage-relayprobeup-lab; fi
if [[ ${RELAY_DELAY8:-0} == 1 || ${RELAY_STAMP8:-0} == 1 || ${RELAY_WIDE10:-0} == 1 || ${RELAY_BATCH8:-0} == 1 || ${RELAY_SACKUS:-0} == 1 ]]; then kernel_rel=delay/bzImage-relaydelay-lab; fi
if [[ ${RELAY_QUEUE8:-0} == 1 ]]; then kernel_rel=queue/bzImage-relayqueue-lab; fi
case ${RELAY_LAUNCH:-0} in
    0) ;;
    1) kernel_rel=startup/bzImage-relaylaunch-lab ;;
    ease) kernel_rel=ease/bzImage-relayease-lab ;;
    *) echo "expected 0, 1 or ease for RELAY_LAUNCH" >&2; exit 2 ;;
esac
if [[ ${RELAY_ROUNDS:-0} == 1 ]]; then kernel_rel=interval/bzImage-relayrounds-lab; fi
if [[ ${RELAY_SACKNR:-0} == 1 || ${RELAY_RTTDIP:-0} == 1 || ${RELAY_OPENUP:-0} == 1 || ${RELAY_FDWARM:-0} == 1 || ${RELAY_EVEN8:-0} == 1 || ${RELAY_SMOOTH8:-0} != 0 || -n $duplex_gap || $handoff != 0 ]]; then kernel_rel=dwell/bzImage-relayrttdip-lab; fi
if [[ ${RELAY_EARLYUP:-0} == 1 ]]; then kernel_rel=dwell/bzImage-relayearlyup-lab; fi
if [[ ${RELAY_BUFFER20:-0} == 1 ]]; then kernel_rel=dwell/bzImage-relaybuffer20-lab; fi
if [[ ${RELAY_RAMPBACK:-0} == 1 ]]; then kernel_rel=dwell/bzImage-relayrampback-lab; fi
if [[ ${RELAY_SOFTDOWN:-0} == 1 ]]; then kernel_rel=dwell/bzImage-relaysoftdown-lab; fi
case "$handoff" in probe-wan-shift9|probe-wan-shift1[23]|probe-wan-start2|probe-wan-start16) kernel_rel=dwell/bzImage-relayshift-lab ;; esac
kernel="$parent/$kernel_rel"
case "$suite" in
    start|duplex|receive|ramp|ack|group|steering|lancc|wanqueue|bulk|clamp|stage|pathfq|steady|lift|lanrx|wanrx|opening|reserve|spacing|batch|flight|rise|perflow|wancc|lead|overlap|rank|boost|boost7|acktiming|synwindow|credit|headroom|unsent|solo|skew|spread|affinity|workers|prefix|front|takeoff|single|singlewin|singleack|autowin|latewin|glide|crest|flock|concurrency|downcopy|reorder|wangain|cadence|initcwnd|settle|txbuf|taper|synstart|pivot|cruise|stagger|balance|rescue|entry|capacity|rejoin|trim|idle|idlehold|tick|stamp|ramp8|flight8|rebound|inlet|guard8|snap8|ackgap|downstart|margin|wire|wirefit|probeup|stretch|damp8|dampstart|coast8|surge8|minflow|active8) out="$parent/$suite" ;;
    *) echo "expected start, duplex, receive, ramp, ack, group, steering, lancc, wanqueue, bulk, clamp, stage, pathfq, steady, lift, lanrx, wanrx, opening, reserve, spacing, batch, flight, rise, perflow, wancc, lead, overlap, rank, boost, boost7, acktiming, synwindow, credit, headroom, unsent, solo, skew, spread, affinity, workers, prefix, front, takeoff, single, singlewin, singleack, autowin, latewin, glide, crest, flock, concurrency, downcopy, reorder, wangain, cadence, initcwnd, settle, txbuf, taper, synstart, pivot, cruise, stagger, balance, rescue, entry, capacity, rejoin, trim, idle, idlehold, tick, stamp, ramp8, flight8, rebound, inlet, guard8, snap8, ackgap, downstart, margin, wire, wirefit, probeup, stretch, damp8, dampstart, coast8, surge8, minflow or active8" >&2; exit 2 ;;
esac
if [[ ${RELAY_ACTIVE_STEP:-0} == 1 ]]; then
    [[ $suite == active8 ]] || { echo "incremental receive windows require active8" >&2; exit 2; }
    out="$parent/active8-step"
fi
if [[ ${RELAY_ACTIVE_RESTORE:-0} == 1 ]]; then
    [[ $suite == active8 && ${RELAY_ACTIVE_STEP:-0} == 0 ]] || { echo "resume policy requires plain active8" >&2; exit 2; }
    out="$parent/active8-restore"
fi
if [[ ${RELAY_ACTIVE_OFFSET:-0} == 1 ]]; then
    [[ $suite == active8 && ${RELAY_ACTIVE_STEP:-0} == 0 && ${RELAY_ACTIVE_RESTORE:-0} == 0 ]] ||
        { echo "receive window offsets require plain active8" >&2; exit 2; }
    out="$parent/offset8"
fi
if [[ ${RELAY_FAMILY_WIDE:-0} != 0 ]]; then
    [[ $RELAY_FAMILY_WIDE == 1 || $RELAY_FAMILY_WIDE == shared ]] ||
        { echo "expected 1 or shared for the initial window comparison" >&2; exit 2; }
    [[ ${RELAY_FAMILY_SPREAD:-0} == 0 ]] || { echo "initial window comparison requires fixed spacing" >&2; exit 2; }
fi
if [[ ${RELAY_FAMILY_SPREAD:-0} == 1 || ${RELAY_FAMILY_WIDE:-0} != 0 ]]; then
    export RELAY_ACTIVE_FAMILY=1 RELAY_FAMILY_RX=1
fi
if [[ ${RELAY_ACTIVE_FAMILY:-0} == 1 ]]; then
    [[ $suite == active8 && ${RELAY_ACTIVE_STEP:-0} == 0 && ${RELAY_ACTIVE_RESTORE:-0} == 0 &&
        ${RELAY_ACTIVE_OFFSET:-0} == 0 ]] || { echo "family spacing requires plain active8" >&2; exit 2; }
    out="$parent/family8"
fi
if [[ ${RELAY_FAMILY_RX:-0} == 1 ]]; then
    [[ ${RELAY_ACTIVE_FAMILY:-0} == 1 ]] || { echo "receiver timing requires the family trial" >&2; exit 2; }
    out="$parent/family8-rx"
    if [[ ${RELAY_FAMILY_SPREAD:-0} == 1 ]]; then out="$parent/fan8"; fi
    if [[ ${RELAY_FAMILY_WIDE:-0} == 1 ]]; then out="$parent/wide8"; fi
    if [[ ${RELAY_FAMILY_WIDE:-0} == shared ]]; then out="$parent/wide8-shared"; fi
fi
if [[ ${RELAY_ACTIVE_EASE:-0} == 1 ]]; then
    export RELAY_ACTIVE_EXPIRE=1
fi
if [[ ${RELAY_ACTIVE_EXPIRE:-0} == 1 ]]; then
    export RELAY_ACTIVE_QUICK=1
fi
if [[ ${RELAY_ACTIVE_QUICK:-0} == 1 ]]; then
    export RELAY_ACTIVE_STABLE=1
fi
if [[ ${RELAY_ACTIVE_STABLE:-0} == 1 ]]; then
    export RELAY_ACTIVE_SHARE=1
fi
if [[ ${RELAY_ACTIVE_SHARE:-0} == 1 ]]; then
    [[ $suite == active8 && $out == "$parent/active8" ]] || { echo "sharing requires plain active8" >&2; exit 2; }
    out="$parent/share8"
    if [[ ${RELAY_ACTIVE_STABLE:-0} == 1 ]]; then out="$parent/stable8"; fi
    if [[ ${RELAY_ACTIVE_QUICK:-0} == 1 ]]; then out="$parent/quick8"; fi
    if [[ ${RELAY_ACTIVE_EXPIRE:-0} == 1 ]]; then out="$parent/expire8"; fi
    if [[ ${RELAY_ACTIVE_EASE:-0} == 1 ]]; then out="$parent/ease8"; fi
fi
if [[ ${RELAY_ACTIVE_FINISH:-0} == 1 ]]; then
    [[ $suite == active8 && $out == "$parent/active8" ]] || { echo "gradual handover requires plain active8" >&2; exit 2; }
    out="$parent/finish8"
fi
if [[ ${RELAY_ACTIVE_LEND:-0} == 1 ]]; then
    [[ $suite == active8 && $out == "$parent/active8" ]] || { echo "early redistribution requires plain active8" >&2; exit 2; }
    out="$parent/lend8"
fi
if [[ ${RELAY_COAST_EARLY:-0} == 1 ]]; then
    [[ $suite == coast8 ]] || { echo "earlier download hold requires coast8" >&2; exit 2; }
    out="$parent/coast9"
fi
if [[ ${RELAY_COAST_FINE:-0} == 1 ]]; then
    [[ $suite == coast8 && $out == "$parent/coast8" ]] || { echo "fine growth requires plain coast8" >&2; exit 2; }
    out="$parent/fine8"
fi
if [[ ${RELAY_COAST_RAMP:-0} == 1 ]]; then
    [[ $suite == coast8 && $out == "$parent/coast8" ]] || { echo "timed opening requires plain coast8" >&2; exit 2; }
    out="$parent/pace8"
fi
if [[ ${RELAY_COAST_DRAIN:-0} == 1 ]]; then
    [[ $suite == coast8 && $out == "$parent/coast8" ]] || { echo "slowdown reset requires plain coast8" >&2; exit 2; }
    out="$parent/drain8"
fi
if [[ ${RELAY_COAST_SLOPE:-0} == 1 ]]; then
    [[ $suite == coast8 && $out == "$parent/coast8" ]] || { echo "startup slope requires plain coast8" >&2; exit 2; }
    out="$parent/slope8"
fi
if [[ ${RELAY_CPUSET8:-0} == 1 ]]; then
    [[ $suite == coast8 && $out == "$parent/coast8" ]] || { echo "relay CPU masks require plain coast8" >&2; exit 2; }
    out="$parent/cpuset8"
fi
if [[ ${RELAY_CROSS8:-0} == 1 ]]; then
    [[ $suite == coast8 && $out == "$parent/coast8" ]] || { echo "first crossing requires plain coast8" >&2; exit 2; }
    out="$parent/cross8"
fi
if [[ ${RELAY_BURST8:-0} == 1 ]]; then
    [[ $suite == coast8 && $out == "$parent/coast8" ]] || { echo "burst comparison requires plain coast8" >&2; exit 2; }
    out="$parent/burst8"
fi
if [[ ${RELAY_DELAY8:-0} == 1 ]]; then
    [[ $suite == coast8 && $out == "$parent/coast8" ]] || { echo "delay comparison requires plain coast8" >&2; exit 2; }
    out="$parent/delay8"
fi
if [[ ${RELAY_QUEUE8:-0} == 1 ]]; then
    [[ $suite == coast8 && $out == "$parent/coast8" ]] || { echo "queue comparison requires plain coast8" >&2; exit 2; }
    out="$parent/queue8"
fi
if [[ ${RELAY_STAMP8:-0} == 1 ]]; then
    [[ $suite == coast8 && $out == "$parent/coast8" ]] || { echo "timestamp comparison requires plain coast8" >&2; exit 2; }
    out="$parent/stamp8"
fi
if [[ ${RELAY_WIDE10:-0} == 1 ]]; then
    [[ $suite == coast8 && $out == "$parent/coast8" ]] || { echo "window comparison requires plain coast8" >&2; exit 2; }
    out="$parent/wide10"
fi
if [[ ${RELAY_BATCH8:-0} == 1 ]]; then
    [[ $suite == coast8 && $out == "$parent/coast8" ]] || { echo "batch comparison requires plain coast8" >&2; exit 2; }
    out="$parent/batch8"
fi
if [[ ${RELAY_LAUNCH:-0} != 0 ]]; then
    [[ $suite == coast8 && $out == "$parent/coast8" ]] || { echo "startup comparison requires plain coast8" >&2; exit 2; }
    out="$parent/launch"
    if [[ $RELAY_LAUNCH == ease ]]; then out="$parent/easeup"; fi
fi
if [[ ${RELAY_ROUNDS:-0} != 0 ]]; then
    [[ $RELAY_ROUNDS == 1 && $suite == coast8 && $out == "$parent/coast8" ]] ||
        { echo "probe rounds require plain coast8" >&2; exit 2; }
    out="$parent/rounds"
fi
if [[ ${RELAY_SACKUS:-0} != 0 ]]; then
    [[ $RELAY_SACKUS == 1 && $suite == coast8 && $out == "$parent/coast8" ]] ||
        { echo "SACK timing requires plain coast8" >&2; exit 2; }
    out="$parent/sackus"
fi
if [[ ${RELAY_RTTDIP:-0} != 0 ]]; then
    [[ $RELAY_RTTDIP == 1 && $suite == coast8 && $out == "$parent/coast8" ]] ||
        { echo "ProbeRTT timer requires plain coast8" >&2; exit 2; }
    out="$parent/rttdip"
fi
if [[ ${RELAY_OPENUP:-0} != 0 ]]; then
    [[ $RELAY_OPENUP == 1 && $suite == coast8 && $out == "$parent/coast8" ]] ||
        { echo "duplex floor requires plain coast8" >&2; exit 2; }
    out="$parent/openup"
fi
if [[ -n $duplex_gap ]]; then
    [[ $duplex_gap =~ ^(0|1000)$ && $suite == coast8 && $out == "$parent/coast8" ]] ||
        { echo "duplex dial spacing requires plain coast8 and 0 or 1000 us" >&2; exit 2; }
    out="$parent/gap8-$duplex_gap"
fi
front_compare=0
case "$handoff" in probe-front|probe-crest|probe-crest-iw|probe-wan-gro|probe-wan-rps|probe-wan-list|probe-wan-iw4|probe-wan-iw6|probe-wan-total|probe-wan-least|probe-wan-shift9|probe-wan-shift1[23]|probe-wan-start2|probe-wan-start16|probe-clock|probe-timer) front_compare=1 ;; esac
phase_compare=0
case "$handoff" in probe-phase|probe-pairs|probe-pairs-ref) phase_compare=1 ;; esac
bend_compare=0
case "$handoff" in probe-bend|probe-bend-fast) bend_compare=1 ;; esac
pick_compare=0
if [[ $front_compare == 1 || $phase_compare == 1 || $bend_compare == 1 ]]; then pick_compare=1; fi
if [[ $handoff != 0 ]]; then
    [[ ($handoff == 1 || $handoff == baseline || $handoff == probe || $handoff == probe-baseline || $handoff == probe64 || $handoff == probe-wide || $handoff == probe-order || $handoff == probe-small || $pick_compare == 1) && $suite == coast8 && $out == "$parent/coast8" ]] ||
        { echo "duplex handoff requires plain coast8" >&2; exit 2; }
    out="$parent/handoff8"
    if [[ $handoff == probe* ]]; then out="$parent/probe8"; fi
    if [[ $handoff == probe64 ]]; then out="$parent/step64"; fi
    if [[ $handoff == probe-wide ]]; then out="$parent/probe-wide"; fi
    if [[ $handoff == probe-order ]]; then out="$parent/pick8"; fi
    if [[ $handoff == probe-small ]]; then out="$parent/pick8-small"; fi
    if [[ $front_compare == 1 || $bend_compare == 1 ]]; then
        [[ ${RELAY_CLIENT_START:-0} == 1 ]] || { echo "$handoff requires client startup samples" >&2; exit 2; }
        out="$parent/front8"
        if [[ $handoff == probe-crest ]]; then out="$parent/crest8"; fi
        case "$handoff" in
            probe-wan-iw[46]|probe-wan-total|probe-wan-least|probe-wan-shift9|probe-wan-shift1[23]|probe-wan-start2|probe-wan-start16) out="$parent/${handoff#probe-}" ;;
        esac
        if [[ $handoff == probe-wan-list ]]; then out="$parent/wan-list"; fi
        if [[ $handoff == probe-wan-rps ]]; then out="$parent/wan-rps"; fi
        if [[ $handoff == probe-wan-gro ]]; then out="$parent/wan-gro"; fi
        if [[ $handoff == probe-crest-iw ]]; then out="$parent/crest8-iw"; fi
        if [[ $handoff == probe-bend ]]; then out="$parent/bend8"; fi
        if [[ $handoff == probe-bend-fast ]]; then out="$parent/bend8-fast"; fi
        if [[ $handoff == probe-timer ]]; then out="$parent/front8-timer"; fi
        if [[ $handoff == probe-clock ]]; then out="$parent/front8-clock"; fi
    fi
    if [[ $handoff == probe-phase ]]; then out="$parent/phase8"; fi
    if [[ $handoff == probe-pairs ]]; then out="$parent/phase8-pairs"; fi
    if [[ $handoff == probe-pairs-ref ]]; then out="$parent/phase8-pairs-ref"; fi
    if [[ $handoff == *baseline ]]; then out="$out-baseline"; fi
fi
if [[ ${RELAY_SMOOTH8:-0} != 0 ]]; then
    [[ $RELAY_SMOOTH8 =~ ^(32|48)$ && $suite == coast8 && $out == "$parent/coast8" ]] ||
        { echo "opening credit comparison requires plain coast8 and step 32 or 48" >&2; exit 2; }
    out="$parent/smooth8-$RELAY_SMOOTH8"
fi
if [[ ${RELAY_EVEN8:-0} != 0 ]]; then
    [[ $RELAY_EVEN8 == 1 && $suite == coast8 && $out == "$parent/coast8" ]] ||
        { echo "balanced window comparison requires plain coast8" >&2; exit 2; }
    out="$parent/even8"
fi
if [[ ${RELAY_FDWARM:-0} != 0 ]]; then
    [[ $RELAY_FDWARM == 1 && $suite == coast8 && $out == "$parent/coast8" ]] ||
        { echo "descriptor table comparison requires plain coast8" >&2; exit 2; }
    out="$parent/fdwarm"
fi
if [[ ${RELAY_EARLYUP:-0} != 0 ]]; then
    [[ $RELAY_EARLYUP == 1 && $suite == coast8 && $out == "$parent/coast8" ]] ||
        { echo "early UP guard requires plain coast8" >&2; exit 2; }
    out="$parent/earlyup"
fi
if [[ ${RELAY_SACKNR:-0} != 0 ]]; then
    [[ $RELAY_SACKNR == 1 && $suite == coast8 && $out == "$parent/coast8" ]] ||
        { echo "SACK count requires plain coast8" >&2; exit 2; }
    out="$parent/sacknr"
fi
if [[ ${RELAY_BUFFER20:-0} != 0 ]]; then
    [[ $RELAY_BUFFER20 == 1 && $suite == coast8 && $out == "$parent/coast8" ]] ||
        { echo "WAN inflight headroom requires plain coast8" >&2; exit 2; }
    out="$parent/buffer20"
fi
if [[ ${RELAY_RAMPBACK:-0} != 0 ]]; then
    [[ $RELAY_RAMPBACK == 1 && $suite == coast8 && $out == "$parent/coast8" ]] ||
        { echo "WAN headroom release requires plain coast8" >&2; exit 2; }
    out="$parent/rampback"
fi
if [[ ${RELAY_SOFTDOWN:-0} != 0 ]]; then
    [[ $RELAY_SOFTDOWN == 1 && $suite == coast8 && $out == "$parent/coast8" ]] ||
        { echo "WAN DOWN pacing requires plain coast8" >&2; exit 2; }
    out="$parent/softdown"
fi
if [[ ${RELAY_DOWN_TS:-0} == 1 ]]; then
    [[ $suite == wire && $out == "$parent/wire" ]] || { echo "download timestamps require wire" >&2; exit 2; }
    out="$parent/down-ts"
fi
if [[ ${RELAY_DOWN_GAP:-0} != 0 ]]; then
    [[ ($RELAY_DOWN_GAP == 625 || $RELAY_DOWN_GAP == 1875) && $suite == wire && $out == "$parent/wire" ]] ||
        { echo "download spacing requires plain wire" >&2; exit 2; }
    out="$parent/down-gap-$RELAY_DOWN_GAP"
fi
if [[ ${RELAY_DOWN_STEP:-0} != 0 ]]; then
    [[ $RELAY_DOWN_STEP == 1 && $suite == wire && $out == "$parent/wire" ]] ||
        { echo "download growth requires plain wire" >&2; exit 2; }
    out="$parent/down-step"
fi
if [[ ${RELAY_CLIENT_START:-0} == 1 ]]; then
    [[ $suite == surge8 || $out == "$parent/wide10" || $out == "$parent/fdwarm" || $out == "$parent/gap8-$duplex_gap" || $handoff != 0 ]] ||
        { echo "client startup samples require surge8, wide10, fdwarm, gap8 or handoff8" >&2; exit 2; }
    out="$out-client"
fi
lift_suite=0
case "$suite" in lift|lanrx|wanrx|opening|reserve|spacing|batch|flight|rise|perflow|wancc|lead|overlap|rank|boost|boost7|acktiming|synwindow|credit|headroom|unsent|solo|skew|spread|affinity|workers|prefix|front|takeoff|flock|concurrency|downcopy|reorder|wangain|cadence|initcwnd|settle|txbuf|taper|synstart|pivot|cruise|stagger|balance|rescue|entry|capacity|rejoin|trim|idle|idlehold|tick|stamp|ramp8|flight8|rebound|inlet|guard8|snap8|ackgap|downstart|margin|wire|wirefit|probeup|stretch|damp8|dampstart|coast8|surge8|minflow|active8) lift_suite=1 ;; esac
queue_suite=0
if [[ $suite == wanqueue || $suite == bulk || $suite == clamp || $suite == stage || $suite == pathfq || $suite == steady || $lift_suite == 1 ]]; then queue_suite=1; fi
test -f "$kernel" && test -f "$rootfs" || { echo "missing lab kernel or rootfs" >&2; exit 1; }
if [[ $suite == receive && ! -f $parent/bzImage-relay-lab ]]; then
    echo "missing BBRv1 lab kernel" >&2
    exit 1
fi
mkdir "$out"
src=$(mktemp -d)
trap 'rm -rf -- "$src"' EXIT
cp "$lab"/../{go.mod,main.go,main_test.go} "$src/"
(
    cd "$src"
    # Reuse patch stacks only during the build. Keep the requested suite for scheduling.
    build=$suite
    requested=$suite
    if [[ $build == ackgap || $build == downstart || $build == margin || $build == wire || $build == wirefit || $build == probeup || $build == stretch || $build == damp8 || $build == dampstart || $build == coast8 || $build == surge8 || $build == minflow || $build == active8 ]]; then build=guard8; fi
    if [[ $build == tick || $build == stamp || $build == ramp8 || $build == flight8 || $build == rebound || $build == inlet || $build == guard8 || $build == snap8 ]]; then suite=cruise; fi
    if [[ $build == idlehold ]]; then build=idle; fi
    if [[ $build == balance || $build == rescue || $build == entry || $build == capacity || $build == rejoin || $build == trim || $build == idle ]]; then suite=stagger; fi
    echo 'a3fcbb4d9dfb131b60651cb0217f01109b5336a24206b59a7ae89dc1fbebb862  main.go' | sha256sum -c -
    patch --fuzz=0 -p1 <"$lab/wan.patch"
    patch --fuzz=0 -p1 <"$lab/start.patch"
    case "$suite" in
        singlewin|autowin|latewin|glide|crest)
            patch --fuzz=0 -p1 <"$lab/single.patch"
            if [[ $suite != singlewin ]]; then patch --fuzz=0 -p1 <"$lab/autowin.patch"; fi
            if [[ $suite == glide || $suite == crest ]]; then patch --fuzz=0 -p1 <"$lab/glide.patch"; fi
            if [[ $suite == crest ]]; then patch --fuzz=0 -p1 <"$lab/crest.patch"; fi
            ;;
    esac
    case "$suite" in
        ramp|ack|group|steering|lancc|wanqueue|bulk|clamp|stage|pathfq|steady|lift|lanrx|wanrx|opening|reserve|spacing|batch|flight|rise|perflow|wancc|lead|overlap|rank|boost|boost7|acktiming|synwindow|credit|headroom|unsent|solo|skew|spread|affinity|workers|prefix|front|takeoff|flock|concurrency|downcopy|reorder|wangain|cadence|initcwnd|settle|txbuf|taper|synstart|pivot|cruise|stagger) patch --fuzz=0 -p1 <"$lab/ramp.patch" ;;
    esac
    case "$suite" in
        group|steering|lancc|wanqueue|bulk|clamp|stage|pathfq|steady|lift|lanrx|wanrx|opening|reserve|spacing|batch|flight|rise|perflow|wancc|lead|overlap|rank|boost|boost7|acktiming|synwindow|credit|headroom|unsent|solo|skew|spread|affinity|workers|prefix|front|takeoff|flock|concurrency|downcopy|reorder|wangain|cadence|initcwnd|settle|txbuf|taper|synstart|pivot|cruise|stagger) patch --fuzz=0 -p1 <"$lab/group.patch" ;;
    esac
    if [[ $suite == lancc || $queue_suite == 1 ]]; then patch --fuzz=0 -p1 <"$lab/lancc.patch"; fi
    if [[ $suite == bulk ]]; then patch --fuzz=0 -p1 <"$lab/bulk.patch"; fi
    if [[ $suite == clamp || $suite == stage || $suite == pathfq || $suite == steady || $lift_suite == 1 ]]; then patch --fuzz=0 -p1 <"$lab/clamp.patch"; fi
    if [[ $lift_suite == 1 ]]; then patch --fuzz=0 -p1 <"$lab/lift.patch"; fi
    case "$suite" in
        opening|reserve|spacing|batch|flight|rise|perflow|wancc|lead|overlap|rank|boost|boost7|acktiming|synwindow|credit|headroom|unsent|solo|skew|spread|affinity|workers|prefix|front|takeoff|flock|concurrency|downcopy|reorder|wangain|cadence|initcwnd|settle|txbuf|taper|synstart|pivot|cruise|stagger) patch --fuzz=0 -p1 <"$lab/opening.patch" ;;
    esac
    if [[ $suite == perflow ]]; then patch --fuzz=0 -p1 <"$lab/rise.patch"; fi
    if [[ $suite == overlap ]]; then patch --fuzz=0 -p1 <"$lab/lead.patch"; fi
    case "$suite" in
        headroom|unsent|solo|skew|spread|affinity|workers|prefix|front|takeoff|flock|concurrency|downcopy|reorder|wangain|cadence|initcwnd|settle|txbuf|taper|synstart|pivot|cruise|stagger)
            patch --fuzz=0 -p1 <"$lab/credit.patch"
            patch --fuzz=0 -p1 <"$lab/headroom.patch"
            if [[ $suite != headroom ]]; then patch --fuzz=0 -p1 <"$lab/unsent.patch"; fi
            if [[ $suite == solo ]]; then patch --fuzz=0 -p1 <"$lab/solo.patch"; fi
            if [[ $suite == spread || $suite == affinity || $suite == workers || $suite == prefix || $suite == front || $suite == takeoff || $suite == flock || $suite == concurrency || $suite == downcopy || $suite == reorder || $suite == wangain || $suite == cadence || $suite == initcwnd || $suite == settle || $suite == txbuf || $suite == taper || $suite == synstart || $suite == pivot || $suite == cruise || $suite == stagger ]]; then patch --fuzz=0 -p1 <"$lab/spread.patch"; fi
            if [[ $suite == workers || $suite == prefix || $suite == front || $suite == takeoff || $suite == flock || $suite == concurrency || $suite == downcopy || $suite == reorder || $suite == wangain || $suite == cadence || $suite == initcwnd || $suite == settle || $suite == txbuf || $suite == taper || $suite == synstart || $suite == pivot || $suite == cruise || $suite == stagger ]]; then patch --fuzz=0 -p1 <"$lab/workers.patch"; fi
            if [[ $suite == takeoff ]]; then patch --fuzz=0 -p1 <"$lab/takeoff.patch"; fi
            if [[ $suite == reorder || $suite == wangain || $suite == cadence || $suite == initcwnd || $suite == settle || $suite == txbuf || $suite == taper || $suite == synstart || $suite == pivot || $suite == cruise || $suite == stagger ]]; then patch --fuzz=0 -p1 <"$lab/reorder.patch"; fi
            if [[ $suite == cadence || $suite == initcwnd || $suite == settle || $suite == txbuf || $suite == taper || $suite == synstart || $suite == pivot || $suite == cruise || $suite == stagger ]]; then patch --fuzz=0 -p1 <"$lab/cadence.patch"; fi
            if [[ $suite == settle || $suite == txbuf || $suite == taper || $suite == synstart || $suite == pivot || $suite == cruise || $suite == stagger ]]; then patch --fuzz=0 -p1 <"$lab/settle.patch"; fi
            if [[ $suite == txbuf ]]; then patch --fuzz=0 -p1 <"$lab/txbuf.patch"; fi
            if [[ $suite == taper || $suite == synstart || $suite == pivot || $suite == cruise || $suite == stagger ]]; then patch --fuzz=0 -p1 <"$lab/taper.patch"; fi
            # Use the same pre-transfer TCP_INFO probe as the original flight comparison.
            if [[ $suite == initcwnd || $suite == synstart || $suite == pivot || $suite == cruise || $suite == stagger ]]; then patch --fuzz=0 -p1 <"$lab/flight.patch"; fi
            if [[ $suite == cruise || $suite == stagger ]]; then patch --fuzz=0 -p1 <"$lab/cruise.patch"; fi
            if [[ $suite == stagger ]]; then patch --fuzz=0 -p1 <"$lab/stagger.patch"; fi
            if [[ $suite == wangain ]]; then patch --fuzz=0 -p1 <"$lab/wangain.patch"; fi
            if [[ $suite == downcopy ]]; then patch --fuzz=0 -p1 <"$lab/downcopy.patch"; fi
            if [[ $suite == flock ]]; then patch --fuzz=0 -p1 <"$lab/flock.patch"; fi
            if [[ $suite == front ]]; then patch --fuzz=0 -p1 <"$lab/front.patch"; fi
            if [[ $suite == prefix ]]; then patch --fuzz=0 -p1 <"$lab/prefix.patch"; fi
            ;;
        boost|boost7) patch --fuzz=0 -p1 <"$lab/boost.patch" ;;
        lanrx|wanrx|reserve|spacing|flight|rise|perflow|wancc|lead|overlap|rank|credit) patch --fuzz=0 -p1 <"$lab/$suite.patch" ;;
    esac
    if [[ $suite == stage ]]; then patch --fuzz=0 -p1 <"$lab/stage.patch"; fi
    if [[ $build == capacity || $build == rejoin || $build == trim || $build == idle ]]; then patch --fuzz=0 -p1 <"$lab/capacity.patch"; fi
    if [[ $build == rejoin || $build == trim || $build == idle ]]; then patch --fuzz=0 -p1 <"$lab/rejoin.patch"; fi
    if [[ $build == idle ]]; then patch --fuzz=0 -p1 <"$lab/idle.patch"; fi
    if [[ $build == trim ]]; then patch --fuzz=0 -p1 <"$lab/trim.patch"; fi
    if [[ $build == tick ]]; then patch --fuzz=0 -p1 <"$lab/tick.patch"; fi
    if [[ $build == ramp8 || $build == flight8 || $build == rebound || $build == inlet || $build == guard8 || $build == snap8 ]]; then patch --fuzz=0 -p1 <"$lab/ramp8.patch"; fi
    if [[ $build == flight8 || $build == rebound || $build == inlet || $build == guard8 || $build == snap8 ]]; then patch --fuzz=0 -p1 <"$lab/flight8.patch"; fi
    if [[ $build == rebound || $build == inlet || $build == guard8 || $build == snap8 ]]; then patch --fuzz=0 -p1 <"$lab/rebound.patch"; fi
    if [[ $build == snap8 ]]; then patch --fuzz=0 -p1 <"$lab/snap8.patch"; fi
    if [[ $build == inlet || $build == guard8 ]]; then patch --fuzz=0 -p1 <"$lab/inlet.patch"; fi
    if [[ $build == guard8 ]]; then patch --fuzz=0 -p1 <"$lab/guard8.patch"; fi
    if [[ $build == guard8 && ( $kernel_rel == pace/* || $kernel_rel == ether/* || $kernel_rel == probe/* || $kernel_rel == delay/* || $kernel_rel == queue/* || $kernel_rel == startup/* || $kernel_rel == ease/* || $kernel_rel == interval/* || $kernel_rel == dwell/* ) ]]; then patch --fuzz=0 -p1 <"$lab/margin.patch"; fi
    if [[ ${RELAY_DOWN_STEP:-0} == 1 ]]; then patch --fuzz=0 -p1 <"$lab/down-step.patch"; fi
    if [[ $requested == coast8 || $requested == surge8 || $requested == minflow || $requested == active8 ]]; then patch --fuzz=0 -p1 <"$lab/coast8.patch"; fi
    if [[ ${RELAY_COAST_EARLY:-0} == 1 ]]; then patch --fuzz=0 -p1 <"$lab/coast9.patch"; fi
    if [[ ${RELAY_COAST_FINE:-0} == 1 ]]; then patch --fuzz=0 -p1 <"$lab/fine8.patch"; fi
    if [[ ${RELAY_COAST_RAMP:-0} == 1 ]]; then patch --fuzz=0 -p1 <"$lab/pace8.patch"; fi
    if [[ ${RELAY_COAST_DRAIN:-0} == 1 ]]; then patch --fuzz=0 -p1 <"$lab/drain8.patch"; fi
    if [[ ${RELAY_COAST_SLOPE:-0} == 1 ]]; then patch --fuzz=0 -p1 <"$lab/slope8.patch"; fi
    if [[ ${RELAY_CROSS8:-0} == 1 ]]; then patch --fuzz=0 -p1 <"$lab/cross8.patch"; fi
    if [[ ${RELAY_BURST8:-0} == 1 || ${RELAY_DELAY8:-0} == 1 || ${RELAY_QUEUE8:-0} == 1 || ${RELAY_STAMP8:-0} == 1 || ${RELAY_WIDE10:-0} == 1 || ${RELAY_BATCH8:-0} == 1 || ${RELAY_LAUNCH:-0} != 0 || ${RELAY_ROUNDS:-0} == 1 || ${RELAY_SACKUS:-0} == 1 || ${RELAY_RTTDIP:-0} == 1 || ${RELAY_OPENUP:-0} == 1 || ${RELAY_EARLYUP:-0} == 1 || ${RELAY_SACKNR:-0} == 1 || ${RELAY_BUFFER20:-0} == 1 || ${RELAY_RAMPBACK:-0} == 1 || ${RELAY_SOFTDOWN:-0} == 1 || ${RELAY_FDWARM:-0} == 1 || ${RELAY_EVEN8:-0} == 1 || ${RELAY_SMOOTH8:-0} != 0 || -n $duplex_gap || $handoff != 0 ]]; then patch --fuzz=0 -p1 <"$lab/burst8.patch"; fi
    if [[ ${RELAY_FDWARM:-0} == 1 || ${RELAY_EVEN8:-0} == 1 || ${RELAY_SMOOTH8:-0} != 0 || -n $duplex_gap || $handoff != 0 ]]; then patch --fuzz=0 -p1 <"$lab/fdwarm.patch"; fi
    if [[ $handoff != 0 ]]; then patch --fuzz=0 -p1 <"$lab/handoff8.patch"; fi
    if [[ $handoff == probe* ]]; then patch --fuzz=0 -p1 <"$lab/probe8.patch"; fi
    if [[ ${RELAY_EVEN8:-0} == 1 ]]; then patch --fuzz=0 -p1 <"$lab/even8.patch"; fi
    if [[ ${RELAY_SMOOTH8:-0} != 0 || $handoff == probe64 || $handoff == probe-wide || $handoff == probe-order || $handoff == probe-small || $pick_compare == 1 ]]; then patch --fuzz=0 -p1 <"$lab/smooth8.patch"; fi
    if [[ $handoff == probe-order || $handoff == probe-small || $pick_compare == 1 ]]; then patch --fuzz=0 -p1 <"$lab/pick8.patch"; fi
    if [[ $front_compare == 1 || $bend_compare == 1 ]]; then patch --fuzz=0 -p1 <"$lab/front8.patch"; fi
    if [[ $handoff == probe-wan-total || $handoff == probe-wan-least ]]; then patch --fuzz=0 -p1 <"$lab/window-lead.patch"; fi
    if [[ $bend_compare == 1 ]]; then patch --fuzz=0 -p1 <"$lab/bend8.patch"; fi
    if [[ $phase_compare == 1 ]]; then patch --fuzz=0 -p1 <"$lab/phase8.patch"; fi
    if [[ ${RELAY_OPENUP:-0} == 1 ]]; then patch --fuzz=0 -p1 <"$lab/openup.patch"; fi
    if [[ $requested == active8 ]]; then patch --fuzz=0 -p1 <"$lab/active8.patch"; fi
    if [[ ${RELAY_ACTIVE_LEND:-0} == 1 ]]; then patch --fuzz=0 -p1 <"$lab/lend8.patch"; fi
    if [[ ${RELAY_ACTIVE_FINISH:-0} == 1 ]]; then patch --fuzz=0 -p1 <"$lab/finish8.patch"; fi
    if [[ ${RELAY_ACTIVE_SHARE:-0} == 1 ]]; then patch --fuzz=0 -p1 <"$lab/share8.patch"; fi
    if [[ ${RELAY_ACTIVE_STABLE:-0} == 1 ]]; then patch --fuzz=0 -p1 <"$lab/stable8.patch"; fi
    if [[ ${RELAY_ACTIVE_QUICK:-0} == 1 ]]; then patch --fuzz=0 -p1 <"$lab/quick8.patch"; fi
    if [[ ${RELAY_ACTIVE_EXPIRE:-0} == 1 ]]; then patch --fuzz=0 -p1 <"$lab/expire8.patch"; fi
    if [[ ${RELAY_ACTIVE_EASE:-0} == 1 ]]; then patch --fuzz=0 -p1 <"$lab/ease8.patch"; fi
    if [[ $requested == minflow ]]; then patch --fuzz=0 -p1 <"$lab/minflow.patch"; fi
    if [[ $requested == stretch ]]; then patch --fuzz=0 -p1 <"$lab/stretch.patch"; fi
    if [[ $requested == damp8 || $requested == dampstart ]]; then patch --fuzz=0 -p1 <"$lab/damp8.patch"; fi
    if [[ $requested == dampstart ]]; then patch --fuzz=0 -p1 <"$lab/dampstart.patch"; fi
    if [[ $requested == wirefit ]]; then patch --fuzz=0 -p1 <"$lab/wirefit.patch"; fi
    if [[ $build == balance ]]; then patch --fuzz=0 -p1 <"$lab/balance.patch"; fi
    if [[ $build == rescue || $build == entry ]]; then patch --fuzz=0 -p1 <"$lab/rescue.patch"; fi
    if [[ $build == entry ]]; then patch --fuzz=0 -p1 <"$lab/entry.patch"; fi
    export CGO_ENABLED=0 GOPROXY=off
    go vet ./...
    if [[ $lift_suite == 1 ]]; then
        # TestLiftRecovery needs the guest's 16 MiB rmem_max.
        go test -c -trimpath -o "$out/lift-test" .
    else
        go test ./...
    fi
    go build -trimpath -ldflags '-s -w' -o "$out/start-lab" .
)
cd "$out"
unset RELAY_HOST_CPU RELAY_DIP_TRACE
logs=()
guest_tests=()
if [[ $lift_suite == 1 ]]; then guest_tests=("$out/lift-test"); fi
run() {
    RELAY_MORE_MEMORY=1 RELAY_ISP_MBIT=$2 bash "$lab/verify.sh" "$kernel" "$rootfs" \
        "$out/start-lab" "$3.trials" "${guest_tests[@]}" >"$1.log"
    if [[ $1 != *trace ]]; then logs+=("$1.log"); fi
}
duplex_trials() {
    local -a settings=(base start1250 fqwan1250 start2000) ways=(both down up)
    local i j k way
    echo 'base down 1' >long.trials
    echo 'base down 1' >short.trials
    # Each setting occurs once in every position and follows every other setting once.
    for i in 0 1 2 3; do
        for j in 0 1 2; do
            way=${ways[(i+j)%3]}
            for k in 0 1 3 2; do
                echo "${settings[(i+k)%4]} $way timed" >>short.trials
                if [[ $way == both ]]; then
                    echo "${settings[(i+k)%4]} both timed10" >>long.trials
                fi
            done
        done
    done
    head -n 1 long.trials >reverse.trials
    tail -n +2 long.trials | tac >>reverse.trials
}
receive_trials() {
    local -a settings=(base start1250 rx3start1250 rx4start1250) ways=(down up)
    local i j k way
    echo 'base down 1' >duplex.trials
    echo 'base down 1' >solo.trials
    for i in 0 1 2 3; do
        for k in 0 1 3 2; do
            echo "${settings[(i+k)%4]} both timed10" >>duplex.trials
        done
        for j in 0 1; do
            way=${ways[(i+j)%2]}
            for k in 0 1 3 2; do
                echo "${settings[(i+k)%4]} $way timed" >>solo.trials
            done
        done
    done
    for way in solo4 solo6; do
        for i in 0 1 2 3 3 2 1 0; do
            echo "${settings[i]} $way timed" >>solo.trials
        done
    done
    sed 's/ both timed10$/ down timed10/' duplex.trials >download.trials
}
ramp_trials() {
    local -a settings=(start1250 rx4start1250 ramp4096x600)
    local -a orders=(012 210 120 021 201 102) long=(both down) short=(down up)
    local i j k way pair order first=011001
    echo 'base down 1' >sustain.trials
    echo 'base down 1' >short.trials
    for i in 0 1 2 3 4 5; do
        for j in 0 1; do
            way=${long[(i+j)%2]}
            pair=${first:i:1}
            if [[ $way == down ]]; then pair=$((1-pair)); fi
            for k in "$pair" "$((1-pair))"; do
                echo "${settings[2*k]} $way timed10" >>sustain.trials
            done
            way=${short[(i+j)%2]}
            order=${orders[i]}
            for k in 0 1 2; do
                echo "${settings[${order:k:1}]} $way timed" >>short.trials
            done
        done
    done
    for way in solo4 solo6; do
        for k in 0 2 2 0 2 0 0 2; do
            echo "${settings[k]} $way timed" >>short.trials
        done
    done
}
ack_trials() {
    local -a settings=(start1250 ackquick acknodefer ackboth)
    local -a matched=(down8 both) single=(down up)
    local i j k d mode
    for mode in feedback paired single; do echo 'base down 1' >"$mode.trials"; done
    for i in 0 1 2 3; do
        for j in 0 1; do
            d=$(((i+j)%2))
            for k in 0 1 3 2; do
                mode=${settings[(i+k)%4]}
                echo "$mode ${matched[d]} timed" >>feedback.trials
                echo "$mode ${matched[1-d]} timed10" >>paired.trials
                echo "$mode ${single[d]} timed" >>single.trials
            done
        done
    done
    # Fresh guest, with the two finalists in the opposite order within each block.
    awk 'NR==1 {print}
         $2=="both" && ($1=="start1250" || $1=="ackboth") {
             if (first) {print; print first; first=""} else first=$0
         }
         END {if (first) exit 1}' paired.trials >recheck.trials
}
window_confirmation() {
    # Separate VM after selecting one candidate per workload. Balance AB and BA.
    local i short_way=down8
    local -a duplex=(group3840bothfqlow group3840bothfq2432)
    local -a short=(group3840bothfqlow group3840bothfq2560)
    if [[ $suite == stage ]]; then
        duplex=(group3840bothfq2432 group3840bothfq2432s16)
        short=(group3840bothfq2432 group3840bothfq2432s32)
        short_way=both
    fi
    echo 'base down 1' >confirm.trials
    for i in 0 1 1 0 1 0 0 1; do
        printf '%s both timed10\n' "${duplex[i]}" "${duplex[1-i]}" >>confirm.trials
        printf '%s %s timed\n' "${short[1-i]}" "$short_way" "${short[i]}" "$short_way" >>confirm.trials
    done
}
path_confirmation() {
    local i
    local -a settings=(group3840bothfq2432 group3840bothfq2432map)
    if [[ $suite == steady ]]; then
        settings=(group3840bothfq2432map group3840bothfq2432mapfine)
    fi
    echo 'base down 1' >confirm.trials
    for i in 0 1 1 0 1 0 0 1; do
        printf '%s both timed10\n' "${settings[i]}" "${settings[1-i]}" >>confirm.trials
        printf '%s down8 timed\n' "${settings[1-i]}" "${settings[i]}" >>confirm.trials
        printf '%s up timed\n' "${settings[i]}" "${settings[1-i]}" >>confirm.trials
    done
}
steady_confirmation() {
    # Check the WAN-only candidate against the previous tunnel configuration.
    local i
    local -a settings=(group3840bothfq2432map group3840bothfq2432fine)
    echo 'base down 1' >wancheck.trials
    for i in 0 1 1 0 1 0 0 1; do
        printf '%s both timed10\n' "${settings[i]}" "${settings[1-i]}" >>wancheck.trials
        printf '%s down8 timed10\n' "${settings[1-i]}" "${settings[i]}" >>wancheck.trials
    done
}
lift_trials() {
    # Match all TCP_INFO reads, including the fixed-window control.
    local i j
    local -a settings=(group3840bothfq2432watchfine group3840bothfq2432liftfine)
    if [[ $suite == lanrx ]]; then
        settings=(group3840bothfq2432autofine group3840bothfq2432roomfine)
    elif [[ $suite == wanrx ]]; then
        settings=(group3840bothfq2432keepfine group3840bothfq2432widefine)
    elif [[ $suite == reserve ]]; then
        settings=(group3840bothfq2432quietfine group3840bothfq2432reservefine)
    elif [[ $suite == opening ]]; then
        settings=(group3840bothfq2432plainfine group3840bothfq2432waitfine)
    fi
    local -a order=(0 1 1 0 1 0 0 1)
    {
        echo 'base down 1'
        for j in "${!order[@]}"; do
            i=${order[j]}
            printf '%s both timed10\n' "${settings[i]}" "${settings[1-i]}"
            if (( j % 2 == 0 )); then
                printf '%s down8 timed10\n' "${settings[1-i]}" "${settings[i]}"
                printf '%s both timed\n' "${settings[i]}" "${settings[1-i]}"
            else
                printf '%s down8 timed\n' "${settings[1-i]}" "${settings[i]}"
                if [[ $suite == opening || $suite == reserve ]]; then
                    printf '%s both timed\n' "${settings[i]}" "${settings[1-i]}"
                elif [[ $suite != wanrx ]]; then
                    printf '%s up timed\n' "${settings[i]}" "${settings[1-i]}"
                fi
                if [[ $suite == lanrx ]]; then
                    printf '%s up timed10\n' "${settings[1-i]}" "${settings[i]}"
                fi
            fi
        done
    } >forward.trials
    head -n 1 forward.trials >reverse.trials
    tail -n +2 forward.trials | tac >>reverse.trials
    if [[ $suite == lanrx ]]; then
        # Recheck the short duplex result with eight pairs in each order.
        {
            head -n 1 forward.trials
            for i in forward reverse reverse forward; do
                awk '$2=="both" && $3=="timed"' "$i.trials"
            done
        } >confirm.trials
    fi
}
four_way_trials() {
    # A balanced four-condition order for both directions. Reverse in a fresh VM.
    local -a modes=(quiet gap875 gap1600 gap1875)
    local -a patterns=('both timed10' 'both timed' 'down8 timed10')
    if [[ $suite == batch ]]; then modes=(quiet batch32 batch16 batch8); fi
    if [[ $suite == flight || $suite == rise || $suite == perflow || $suite == overlap || $suite == rank || $suite == acktiming || $suite == synwindow || $suite == credit || $suite == headroom || $suite == unsent ]]; then
        case "$suite" in
            flight) modes=(quiet flight4 flight20 flight40) ;;
            rise) modes=(quiet rise64 rise128 rise256) ;;
            perflow) modes=(quiet rise256 each64 each256) ;;
            overlap) modes=(direct lead120 over30 over60) ;;
            unsent) modes=(pending256 pending16 pending64 pending1024) ;;
            headroom) modes=(credit32 soft32 early128 early32) ;;
            credit) modes=(firstdual credit16 credit32 credit64) ;;
            synwindow) modes=(quiet first4 first6 firstdual) ;;
            acktiming) modes=(quiet prompt flush promptflush) ;;
            rank) modes=(quiet rank1024 rank1280 rank1792) ;;
        esac
        # These changes target transfers with concurrent uploads.
        patterns=('both timed10' 'both timed')
    fi
    local i j pattern
    {
        echo 'base down 1'
        for i in 0 1 2 3; do
            for pattern in "${patterns[@]}"; do
                for j in 0 1 3 2; do
                    printf 'group3840bothfq2432%sfine %s\n' "${modes[(i+j)%4]}" "$pattern"
                done
            done
        done
        if [[ $suite == unsent ]]; then
            for j in 0 2 1 3; do
                printf 'group3840bothfq2432%sfine up timed10\n' "${modes[j]}"
            done
        fi
        if [[ $suite == overlap ]]; then
            for pattern in 'up timed' 'down8 timed10'; do
                for j in 0 2 3; do
                    printf 'group3840bothfq2432%sfine %s\n' "${modes[j]}" "$pattern"
                done
            done
        fi
    } >forward.trials
    head -n 1 forward.trials >reverse.trials
    tail -n +2 forward.trials | tac >>reverse.trials
}
paired_trials() {
    # Repeat the candidate against the default with both AB and BA in every workload.
    local -a modes=(quiet flight40)
    if [[ ( $suite == takeoff && ( $1 == confirm || $1 == repeat ) ) || ( ( $suite == flock || $suite == downcopy ) && $1 == confirm ) ]]; then
        # Repeat the selected profile at both durations. For takeoff's
        # secondary 40 MiB comparison, retest short transfers only.
        local -a profiles=(pendingrfsgo2 pendingrfsstep24)
        if [[ $suite == flock ]]; then profiles=(pendingrfsbdp0 pendingrfsbdp12); fi
        if [[ $suite == downcopy ]]; then profiles=(pendingrfsbuf0 pendingrfsbuf256); fi
        local -a durations=(timed10 timed)
        if [[ $1 == repeat ]]; then
            profiles[1]=pendingrfsstep40
            durations=(timed)
        fi
        local n duration
        {
            echo 'base down 1'
            for n in 0 1 1 0 1 0 0 1 0 1 1 0; do
                for duration in "${durations[@]}"; do
                    printf 'group3840bothfq2432%sfine both %s\n' \
                        "${profiles[n]}" "$duration" "${profiles[1-n]}" "$duration"
                    n=$((1-n))
                done
            done
        } >"$1.trials"
        return
    fi
    if [[ ( ( $suite == front || $suite == reorder || $suite == wangain || $suite == cadence || $suite == settle || $suite == taper || $suite == pivot || $suite == cruise || $suite == stagger ) && $1 == reference ) || $suite == synstart || $suite == initcwnd || $suite == downcopy ]]; then
        # Compare the existing download profile (two Go workers) with the
        # untuned lab relay. Neither arm uses the fastest-stream extension.
        local -a profiles=(base group3840bothfq2432pendingrfsgo2fine)
        # For the copy test, hold that profile fixed in both arms.
        if [[ $suite == downcopy ]]; then profiles=(group3840bothfq2432pendingrfsbuf{0,256}fine); fi
        # With PC steering fixed, compare only router profiles. Include
        # uploads on their own to catch a regression in either direction.
        local n direction duration steps=16
        if [[ $suite == reorder ]]; then
            profiles=(basepc group3840bothfq2432pendingrfsofo2fine)
            steps=20
        elif [[ $suite == wangain ]]; then
            profiles=(group3840bothfq2432pendingrfsgain{277,200}fine)
            steps=20
        elif [[ $suite == cadence ]]; then
            profiles=(group3840bothfq2432pendingrfstick{10,2}fine)
            steps=20
        elif [[ $suite == settle ]]; then
            profiles=(group3840bothfq2432pendingrfstick2s{2432,2240}fine)
            steps=20
        elif [[ $suite == taper ]]; then
            profiles=(group3840bothfq2432pendingrfstick2s2240r{32,256}fine)
            steps=20
        elif [[ $suite == stagger ]]; then
            profiles=(group3840bothfq2432pendingrfstick2s2240r256w6p32c9250g{0,1}fine)
            steps=20
        elif [[ $suite == cruise ]]; then
            profiles=(group3840bothfq2432pendingrfstick2s2240r256w6p32c{9250,9100}fine)
            steps=20
        elif [[ $suite == pivot ]]; then
            profiles=(group3840bothfq2432pendingrfstick2s2240r256w6p{36,32}fine)
            steps=20
        elif [[ $suite == synstart ]]; then
            local wnd=10
            if [[ $1 == confirm ]]; then wnd=8; fi
            profiles=(group3840bothfq2432pendingrfstick2s2240r256w{6,"$wnd"}fine)
            steps=28
        elif [[ $suite == initcwnd ]]; then
            # Hold initial cwnd at 10 while comparing initrwnd 6 and 10.
            profiles=(group3840bothfq2432pendingrfstick2{iw10,rw10}fine)
            if [[ $1 == reference ]]; then steps=20; fi
        fi
        {
            echo 'base down 1'
            for ((n=0; n<steps; n++)); do
                direction=both
                duration=timed10
                case "$((n%4))" in
                    1) duration=timed ;;
                    2) direction=down8 ;;
                esac
                if [[ $n -ge 16 ]]; then direction=up; duration=timed10; fi
                # Extra short downloads in both orders, without competing uploads.
                if [[ $suite == synstart && $n -ge 20 ]]; then direction=down8; duration=timed; fi
                if [[ $suite == initcwnd && $1 == confirm ]]; then
                    # Balance both AB/BA orders within each download duration.
                    direction=down8
                    if ((n%2)); then duration=timed; fi
                fi
                printf '%s %s %s\n' "${profiles[(n+n/4)%2]}" "$direction" "$duration" \
                    "${profiles[1-(n+n/4)%2]}" "$direction" "$duration"
            done
        } >"$1.trials"
        return
    fi
    if [[ $suite == front ]]; then
        # Balance AB/BA within each workload, then mirror all pairs on the second boot.
        local n direction duration
        {
            echo 'base down 1'
            for ((n=0; n<30; n++)); do
                direction=both
                duration=timed10
                case "$n" in
                    4|25) direction=down8 ;;
                    8|13|16|21) duration=timed ;;
                esac
                printf 'group3840bothfq2432pendingrfsfront%sfine %s %s\n' \
                    "$((n%2))" "$direction" "$duration" "$((1-n%2))" "$direction" "$duration"
            done
        } >"$1.trials"
        return
    fi
    if [[ $suite == affinity && $1 == repeat ]]; then
        # Retest the odd-WAN/even-LAN split against shared CPUs in both orders.
        local -a cpu=(off swap)
        local n workload
        {
            echo 'base down 1'
            for n in 0 1 1 0 1 0 0 1 0 1; do
                for workload in timed10 timed timed10; do
                    printf 'group3840bothfq2432pendingrfs%sfine both %s\n' "${cpu[n]}" "$workload" "${cpu[1-n]}" "$workload"
                    n=$((1-n))
                done
            done
        } >"$1.trials"
        return
    fi
    if [[ $suite == spread || $suite == affinity ]]; then
        # Rotate four settings through every position before reversing the schedule.
        local -a policies=(256 pace0 pace8 pace16)
        if [[ $suite == affinity ]]; then policies=(rfsoff rfswan rfslan rfsboth); fi
        local n k workload
        {
            echo 'base down 1'
            for n in 0 1 2 3; do
                for workload in 'both timed10' 'both timed' 'both timed10'; do
                    for k in 0 1 3 2; do
                        printf 'group3840bothfq2432pending%sfine %s\n' "${policies[(n+k)%4]}" "$workload"
                    done
                    n=$(((n+1)%4))
                done
            done
            for workload in 'up' 'down8'; do
                for k in "${policies[@]}"; do
                    printf 'group3840bothfq2432pending%sfine %s timed10\n' "$k" "$workload"
                done
            done
        } >"$1.trials"
        return
    fi
    if [[ $suite == skew ]]; then
        # Rotate all three start windows. Reverse the whole schedule on the second boot.
        local -a windows=(256 3x9 9x3)
        local n k workload
        {
            echo 'base down 1'
            for n in 0 1 2; do
                for workload in 'both timed10' 'both timed' 'both timed10'; do
                    for k in 0 1 2; do
                        printf 'group3840bothfq2432pending%sfine %s\n' "${windows[(k+n)%3]}" "$workload"
                    done
                    n=$(((n+1)%3))
                done
            done
            printf 'group3840bothfq2432pending%sfine down8 timed10\n' "${windows[@]}"
        } >"$1.trials"
        return
    fi
    if [[ $suite == solo ]]; then
        local -a policies=(pendinghold pendingauto)
        local first item direction
        {
            echo 'base down 1'
            for first in 0 1 1 0 1 0; do
                for direction in 'up timed10' 'both timed10' 'both timed'; do
                    for item in "$first" "$((1-first))"; do
                        printf 'group3840bothfq2432%sfine %s\n' "${policies[item]}" "$direction"
                    done
                    first=$((1-first))
                done
            done
            printf 'group3840bothfq2432%sfine down8 timed10\n' pendinghold pendingauto pendingauto pendinghold
        } >"$1.trials"
        return
    fi
    if [[ $suite == unsent ]]; then
        # Repeat both orders for uploads alone and with concurrent downloads.
        local -a marks=(pending256 pending64)
        local n k workload
        {
            echo 'base down 1'
            for n in 0 1 1 0 0 1; do
                for workload in 'up timed10' 'both timed10' 'both timed' 'up timed10' 'both timed10'; do
                    for k in "$n" "$((1-n))"; do
                        printf 'group3840bothfq2432%sfine %s\n' "${marks[k]}" "$workload"
                    done
                    n=$((1-n))
                done
            done
        } >"$1.trials"
        return
    fi
    if [[ $suite == headroom ]]; then
        # Thirty fresh full-duplex pairs, alternating the first mode.
        local pair
        {
            echo 'base down 1'
            for ((pair=0; pair<15; pair++)); do
                printf 'group3840bothfq2432%sfine both timed10\n' credit32 early32 early32 credit32
            done
        } >"$1.trials"
        return
    fi
    if [[ $suite == rank ]]; then modes=(quiet rank1280); fi
    if [[ $suite == boost || $suite == boost7 ]]; then modes=(quiet "$suite"); fi
    local -a order=(0 1 1 0 1 0 1 0 0 1 1 0)
    if [[ $suite == wancc || $suite == lead || $suite == acktiming ]]; then
        modes=(quiet sendcubic)
        if [[ $suite == lead ]]; then modes=(quiet lead120); fi
        if [[ $suite == acktiming ]]; then modes=(quiet unmerged); fi
        order=(0 1 1 1 0 0)
    fi
    local i j pattern
    {
        echo 'base down 1'
        for j in "${!order[@]}"; do
            i=${order[j]}
            pattern='both timed'
            if (( j % 3 == 0 )); then pattern='down8 timed10'; fi
            printf 'group3840bothfq2432%sfine both timed10\n' "${modes[i]}" "${modes[1-i]}"
            printf 'group3840bothfq2432%sfine %s\n' "${modes[1-i]}" "$pattern" "${modes[i]}" "$pattern"
        done
    } >"$1.trials"
}
three_way_confirmation() {
    if [[ $suite == spread ]]; then
        # Retest the short-transfer candidate in all six orders, three times.
        local -a shortlist=(pending256 pendingpace0 pendingpace8)
        local a b c
        {
            echo 'base down 1'
            for a in 0 1 2; do
                for b in 0 1 2 3 4 5; do
                    for c in 0 1 2; do
                        printf 'group3840bothfq2432%sfine both timed\n' "${shortlist[(a+b+(b<3 ? c : 2-c))%3]}"
                    done
                done
            done
        } >confirm.trials
        return
    fi
    # Repeat all six permutations for duplex, rotate each mode through the
    # three download-only positions. 63 scored trials plus one warm-up.
    local -a modes=(quiet gap1875 gapmix)
    # Leave RFS off and swap the disjoint WAN/LAN CPU sets.
    if [[ $suite == affinity ]]; then modes=(pendingrfsoff pendingrfssplit pendingrfsswap); fi
    if [[ $suite == takeoff ]]; then modes=(pendingrfsgo2 pendingrfsstep24 pendingrfsstep40); fi
    if [[ $suite == flock ]]; then modes=(pendingrfsbdp0 pendingrfsbdp3 pendingrfsbdp12); fi
    if [[ $suite == workers ]]; then modes=(pendingrfsgo8 pendingrfsgo2 pendingrfsgo4); fi
    if [[ $suite == initcwnd ]]; then modes=(pendingrfstick2iw10 pendingrfstick2iw40 pendingrfstick2iw80); fi
    if [[ $suite == rescue ]]; then modes=(pendingrfstick2s2240r256w6p32c9250r{0,32,64}); fi
    if [[ $suite == balance ]]; then modes=(pendingrfstick2s2240r256w6p32c9250b{0,1,2}); fi
    if [[ $suite == stagger ]]; then modes=(pendingrfstick2s2240r256w6p32c9250g{0,1,3}); fi
    if [[ $suite == cruise ]]; then modes=(pendingrfstick2s2240r256w6p32c{9250,9100,9000}); fi
    if [[ $suite == pivot ]]; then modes=(pendingrfstick2s2240r256w6p{36,32,28}); fi
    if [[ $suite == synstart ]]; then modes=(pendingrfstick2s2240r256w6 pendingrfstick2s2240r256w8 pendingrfstick2s2240r256w10); fi
    if [[ $suite == taper ]]; then modes=(pendingrfstick2s2240r32 pendingrfstick2s2240r128 pendingrfstick2s2240r256); fi
    if [[ $suite == txbuf ]]; then modes=(pendingrfstick2s2240tx0 pendingrfstick2s2240tx24 pendingrfstick2s2240tx32); fi
    if [[ $suite == settle ]]; then modes=(pendingrfstick2s2432 pendingrfstick2s2336 pendingrfstick2s2240); fi
    if [[ $suite == cadence ]]; then modes=(pendingrfstick10 pendingrfstick5 pendingrfstick2); fi
    if [[ $suite == wangain ]]; then modes=(pendingrfsgain277 pendingrfsgain200 pendingrfsgain150); fi
    if [[ $suite == reorder ]]; then modes=(pendingrfsofo0 pendingrfsofo1 pendingrfsofo2); fi
    if [[ $suite == concurrency ]]; then modes=(pendingrfscpu2 pendingrfscpu1 pendingrfscpu3); fi
    if [[ $suite == prefix ]]; then
        modes=(pendingrfscopy0 pendingrfscopy16 pendingrfscopy64)
        # Compare the selected concurrency alone and with a buffered first MiB.
        if [[ ${1:-} == confirm ]]; then modes=(pendingrfscopy0 pendingrfscopy2x0 pendingrfscopy2x64); fi
    fi
    if [[ $suite == rise ]]; then modes=(quiet rise64 rise256); fi
    if [[ $suite == perflow ]]; then modes=(quiet rise256 each256); fi
    if [[ $suite == overlap ]]; then modes=(direct lead120 over30); fi
    if [[ $suite == rank ]]; then modes=(quiet rank1280 rank1792); fi
    if [[ $suite == acktiming ]]; then modes=(quiet prompt flush); fi
    if [[ $suite == unsent ]]; then modes=(pending256 pending64 pending1024); fi
    if [[ $suite == headroom ]]; then modes=(credit32 soft32 early32); fi
    if [[ $suite == credit ]]; then
        modes=(quiet firstdual credit64)
        if [[ ${1:-} == repeat ]]; then modes=(firstdual credit16 credit32); fi
    fi
    if [[ $suite == synwindow ]]; then
        modes=(quiet first4 firstdual)
        if [[ ${1:-} == repeat ]]; then modes=(quiet firstdual2 firstdual); fi
    fi
    local order j n=0 solo last=timed10
    # Give the short duplex transfer the second repetition in each permutation.
    if [[ $suite == synstart ]]; then last=timed; fi
    {
        echo 'base down 1'
        for order in '0 1 2' '0 2 1' '1 2 0' '1 0 2' '2 0 1' '2 1 0'; do
            for j in $order; do printf 'group3840bothfq2432%sfine both timed10\n' "${modes[j]}"; done
            for j in $order; do printf 'group3840bothfq2432%sfine both timed\n' "${modes[j]}"; done
            if (( n % 2 == 0 )); then
                solo=down8
                if [[ ( $suite == workers || $suite == prefix || $suite == concurrency || $suite == reorder || $suite == wangain || $suite == cadence || $suite == initcwnd || $suite == settle || $suite == taper || $suite == synstart || $suite == pivot || $suite == cruise || $suite == stagger || $suite == balance || $suite == rescue ) && $n == 2 ]]; then solo=up; fi
                if [[ $suite == txbuf && $n != 2 ]]; then solo=up; fi
                for j in $order; do printf 'group3840bothfq2432%sfine %s timed10\n' "${modes[j]}" "$solo"; done
            fi
            # Repeat the long transfers separately with sender tracing.
            if [[ $suite == balance || $suite == rescue ]]; then n=$((n+1)); continue; fi
            for j in $order; do printf 'group3840bothfq2432%sfine both %s\n' "${modes[j]}" "$last"; done
            n=$((n+1))
        done
    } >"${1:-confirm}.trials"
}
opening_confirmation() {
    # Check the upload detection on a fresh guest and repeat download-only pairs.
    local -a settings=(group3840bothfq2432auditfine group3840bothfq2432quietfine)
    local -a order=(0 1 1 0 1 0 0 1)
    local i j
    {
        echo 'base down 1'
        for j in "${!order[@]}"; do
            i=${order[j]}
            printf '%s down8 timed10\n' "${settings[i]}" "${settings[1-i]}"
            printf '%s down8 timed\n' "${settings[1-i]}" "${settings[i]}"
            if (( j % 2 == 0 )); then
                printf '%s both timed10\n' "${settings[i]}" "${settings[1-i]}"
            else
                printf '%s both timed\n' "${settings[i]}" "${settings[1-i]}"
            fi
        done
    } >confirm.trials
}
lift_confirmation() {
    # Test the smaller increase in a separate guest with fresh fixed controls.
    local i j way
    local -a settings=(group3840bothfq2432watchfine group3840bothfq2432mildfine)
    local -a order=(1 0 0 1 0 1 1 0)
    {
        echo 'base down 1'
        for j in "${!order[@]}"; do
            i=${order[j]}
            printf '%s both timed10\n' "${settings[i]}" "${settings[1-i]}"
            printf '%s down8 timed10\n' "${settings[1-i]}" "${settings[i]}"
            if (( j % 2 == 0 )); then way=both; else way=down8; fi
            printf '%s %s timed\n' "${settings[i]}" "$way" "${settings[1-i]}" "$way"
        done
    } >confirm.trials
}
group_trials() {
    local -a settings=(start1250 ackboth group3200 group3840) ways=(both down up)
    local i j k mode way
    if [[ $suite == steering ]]; then
        settings=(group3840 group3840wan group3840lan group3840both)
        ways=(both down8 up)
    elif [[ $suite == lancc ]]; then
        settings=(group3840 group3840cubic group3840both group3840bothcubic)
        ways=(both down8 up)
    elif [[ $suite == wanqueue ]]; then
        # Factorial comparison with the same RPS and per-socket diagnostics in all arms.
        settings=(group3840both group3840bothlow group3840bothfq group3840bothfqlow)
        ways=(both down8 up)
    elif [[ $suite == steady ]]; then
        settings=(group3840bothfq2432 group3840bothfq2432map group3840bothfq2432fine group3840bothfq2432mapfine)
        ways=(both down8 up)
    elif [[ $suite == pathfq ]]; then
        settings=(group3840bothfq2432 group3840bothfq2432lan group3840bothfq2432map group3840bothfq2432dual)
        ways=(both down8 up)
    elif [[ $suite == stage ]]; then
        settings=(group3840bothfq2432 group3840bothfq2432s16 group3840bothfq2432s32 group3840bothfq2432s64)
        ways=(both down8 up)
    elif [[ $suite == clamp ]]; then
        settings=(group3840bothfqlow group3840bothfq2304 group3840bothfq2432 group3840bothfq2560)
        ways=(both down8 up)
    elif [[ $suite == bulk ]]; then
        settings=(group3840bothfqlow group3840bothbulk group3840bothfqbulk group3840bothfqprio)
        ways=(both down8 up)
    fi
    echo 'base down 1' >overlap.trials
    echo 'base down 1' >burst.trials
    if [[ $suite == group ]]; then echo 'base down 1' >control.trials; fi
    for i in 0 1 2 3; do
        for k in 0 1 3 2; do
            mode=${settings[(i+k)%4]}
            echo "$mode both timed10" >>overlap.trials
            if [[ $suite == group ]]; then echo "$mode down8 timed10" >>control.trials; fi
        done
        for j in 0 1 2; do
            way=${ways[(i+j)%3]}
            for k in 0 1 3 2; do
                echo "${settings[(i+k)%4]} $way timed" >>burst.trials
            done
        done
    done
    head -n 1 overlap.trials >mirror.trials
    tail -n +2 overlap.trials | tac >>mirror.trials
    if [[ $suite == lancc || $queue_suite == 1 ]]; then
        sed 's/ both timed10$/ down8 timed10/' overlap.trials >download.trials
        if [[ $queue_suite == 1 ]]; then
            # Repeat both download durations in reverse order, each in a fresh guest.
            head -n 1 burst.trials >recheck.trials
            grep ' down8 timed$' burst.trials | tac >>recheck.trials
            sed 's/ both timed10$/ down8 timed10/' mirror.trials >reverse.trials
        fi
        return
    fi
    if [[ $suite == steering ]]; then
        # Check the long download without competing uploads in a fresh guest.
        echo 'base down 1' >download.trials
        for k in 0 3 3 0 3 0 0 3; do echo "${settings[k]} down8 timed10" >>download.trials; done
        return
    fi
    for way in solo4 solo6; do
        for k in 0 2 3 3 2 0; do echo "${settings[k]} $way timed" >>control.trials; done
    done
}
single_trials() {
    local -a modes=(single single16 single96 singlepeer single16peer single96peer)
    local -a shifts=(0 1 2 1) positions=(0 1 5 2 4 3)
    if [[ $suite == singlewin || $suite == autowin || $suite == latewin || $suite == glide || $suite == crest ]]; then
        modes=(single singlestep0 singlestep512 singlestep1536
               singlepeer singlestep0peer singlestep512peer singlestep1536peer)
        if [[ $suite == autowin ]]; then
            modes=(single singlestep512 singleauto4 singleauto8
                   singlepeer singlestep512peer singleauto4peer singleauto8peer)
        elif [[ $suite == latewin ]]; then
            modes=(single singleauto4 singleauto16 singleauto32
                   singlepeer singleauto4peer singleauto16peer singleauto32peer)
        elif [[ $suite == glide ]]; then
            modes=(single singleauto16 singlebdp3 singlebdp6
                   singlepeer singleauto16peer singlebdp3peer singlebdp6peer)
        elif [[ $suite == crest ]]; then
            modes=(singleauto16 singlebdp6 singlepeak90 singlepeak95
                   singleauto16peer singlebdp6peer singlepeak90peer singlepeak95peer)
        fi
        positions=(0 1 7 2 6 3 5 4)
        shifts=(0 1 2)
    elif [[ $suite == singleack ]]; then
        modes=(single singleack singlepeer singleackpeer)
        positions=(0 1 3 2)
        shifts=(0 1 2)
    fi
    local i j way
    echo 'base down 1' >forward.trials
    # The reverse boot fills the complementary positions in each family.
    for i in "${shifts[@]}"; do
        for way in solo4 solo6; do
            for j in "${positions[@]}"; do
                echo "${modes[(i+j)%${#modes[@]}]} $way timed10" >>forward.trials
            done
        done
    done
    head -n 1 forward.trials >reverse.trials
    tail -n +2 forward.trials | tac >>reverse.trials
}
if [[ $suite == single || $suite == singlewin || $suite == singleack || $suite == autowin || $suite == latewin || $suite == glide || $suite == crest ]]; then
    single_trials
    run forward 10000 forward
    run reverse 10000 reverse
    if [[ $suite == singlewin ]]; then
        # Recheck the small-sender result in adjacent pairs in a clean guest.
        echo 'base down 1' >confirm.trials
        for first in single singlestep512 singlestep512 single single singlestep512; do
            second=single
            if [[ $first == single ]]; then second=singlestep512; fi
            for way in solo4 solo6; do
                printf '%s %s timed10\n' "$first" "$way" "$second" "$way" >>confirm.trials
            done
        done
        run confirm 10000 confirm
    elif [[ $suite == latewin || $suite == glide || $suite == crest ]]; then
        # Repeat both second-stage policies on a high-capacity CUBIC peer.
        # Each policy is first, middle and last twice per address family.
        echo 'base down 1' >confirm.trials
        modes=(singlepeer singleauto16peer singleauto32peer)
        if [[ $suite == glide ]]; then modes=(singleauto16peer singlebdp3peer singlebdp6peer); fi
        if [[ $suite == crest ]]; then modes=(singleauto16peer singlepeak90peer singlepeak95peer); fi
        for order in 012 120 201 210 021 102; do
            for way in solo4 solo6; do
                for pos in 0 1 2; do
                    echo "${modes[${order:pos:1}]} $way timed10" >>confirm.trials
                done
            done
        done
        run confirm 10000 confirm
    fi
elif [[ $suite == active8 ]]; then
    # Only the probes know which senders slow down or pause. Balance the order
    # within each workload, then swap every pair on a separate boot.
    {
        echo 'base down 1'
        for pair in 001 610 410 401 610 001 601 410 401 610 010 601 410 401 601 010; do
            if [[ ${RELAY_ACTIVE_STEP:-0} == 1 ]]; then pair=${pair/1/2}; fi
            if [[ ${RELAY_ACTIVE_RESTORE:-0} == 1 ]]; then pair=${pair/1/3}; fi
            load=pause
            if [[ ${RELAY_ACTIVE_SHARE:-0} == 1 ]]; then
                # Four pairs at full load, twelve with four slower senders.
                load=paced
                pair=${pair/6/4}
                if [[ ${RELAY_ACTIVE_EASE:-0} == 1 ]]; then
                    policies=(10 11)
                elif [[ ${RELAY_ACTIVE_EXPIRE:-0} == 1 ]]; then
                    policies=(0 10)
                elif [[ ${RELAY_ACTIVE_QUICK:-0} == 1 ]]; then
                    policies=(8 9)
                elif [[ ${RELAY_ACTIVE_STABLE:-0} == 1 ]]; then
                    policies=(0 8)
                else
                    policies=(0 7)
                fi
            elif [[ ${RELAY_ACTIVE_FINISH:-0} == 1 || ${RELAY_ACTIVE_LEND:-0} == 1 ]]; then
                pair="0${pair:1}"
            elif [[ ${RELAY_ACTIVE_OFFSET:-0} == 1 ]]; then
                pair="0${pair:1}"
                pair=${pair/1/4}
            elif [[ ${RELAY_ACTIVE_FAMILY:-0} == 1 ]]; then
                pair="0${pair:1}"
                if [[ ${RELAY_FAMILY_SPREAD:-0} == 1 ]]; then
                    # Keep two lanes and spread each lane's eight starts over one 15 ms RTT.
                    pair="0$((5 + ${pair:1:1}))$((5 + ${pair:2:1}))"
                else
                    pair=${pair/1/5}
                fi
            fi
            for pos in 1 2; do
                arm=${pair:pos:1}
                if [[ ${RELAY_ACTIVE_FINISH:-0} == 1 && $arm == 1 ]]; then arm=12; fi
                if [[ ${RELAY_ACTIVE_LEND:-0} == 1 && $arm == 1 ]]; then arm=13; fi
                if [[ $load == paced ]]; then arm=${policies[arm]}; fi
                wnd=6
                if [[ ${RELAY_FAMILY_WIDE:-0} != 0 ]]; then
                    # Compare against either the same two lanes or the shared queue.
                    if [[ $arm == 5 ]]; then wnd=10; fi
                    if [[ $RELAY_FAMILY_WIDE == 1 ]]; then arm=5; fi
                fi
                printf 'group3840bothfq2432pendingrfstick2s2240r256w%sp32c9250d64a2v2u2048eq0l15ts1fine both timed10 active8%s %s%s\n' \
                    "$wnd" "$arm" "$load" "${pair:0:1}"
            done
        done
    } >forward.trials
    awk 'NR==1 {print; next} NR%2==0 {first=$0; next} {print; print first}' forward.trials >swap.trials
    run forward 10000 forward
    run swap 10000 swap
    if [[ ${RELAY_ACTIVE_LEND:-0} == 1 ]]; then
        cp forward.trials repeat.trials
        cp swap.trials confirm.trials
        run repeat 10000 repeat
        run confirm 10000 confirm
    fi
elif [[ $suite == stretch || $suite == damp8 || $suite == dampstart || $suite == coast8 || $suite == surge8 || $suite == minflow ]]; then
    # Test one receiver policy at a time on the wire model.
    settings=(3200 4096)
    policy=$suite
    case "$suite" in
        damp8|dampstart) settings=(0 2048) ;;
        coast8)
            settings=(0 1)
            if [[ ${RELAY_COAST_EARLY:-0} == 1 ]]; then settings=(1 2); fi
            if [[ ${RELAY_COAST_FINE:-0} == 1 ]]; then settings=(1 3); fi
            if [[ ${RELAY_COAST_RAMP:-0} == 1 ]]; then settings=(1 4); fi
            if [[ ${RELAY_COAST_DRAIN:-0} == 1 ]]; then settings=(1 5); fi
            if [[ ${RELAY_COAST_SLOPE:-0} == 1 ]]; then settings=(1 6); fi
            if [[ ${RELAY_CPUSET8:-0} == 1 ]]; then policy=cpuset8-; settings=(255 192); fi
            if [[ ${RELAY_CROSS8:-0} == 1 ]]; then settings=(1 7); fi
            if [[ ${RELAY_BURST8:-0} == 1 ]]; then policy=burst8-; settings=(1 2); fi
            if [[ ${RELAY_DELAY8:-0} == 1 ]]; then policy=delay8-; settings=(0 1); fi
            if [[ ${RELAY_QUEUE8:-0} == 1 ]]; then policy=queue8-; settings=(0 1); fi
            if [[ ${RELAY_STAMP8:-0} == 1 ]]; then policy=stamp8-; settings=(1 0); fi
            if [[ ${RELAY_WIDE10:-0} == 1 ]]; then policy=wide10-; settings=(6 10); fi
            if [[ ${RELAY_BATCH8:-0} == 1 ]]; then policy=batch8-; settings=(65535 24); fi
            if [[ ${RELAY_LAUNCH:-0} != 0 ]]; then policy=launch-; settings=(0 1); fi
            if [[ ${RELAY_ROUNDS:-0} == 1 ]]; then policy=rounds-; settings=(0 1); fi
            if [[ ${RELAY_SACKUS:-0} == 1 ]]; then policy=sackus-; settings=(1000 100); fi
            if [[ ${RELAY_RTTDIP:-0} == 1 ]]; then policy=rttdip-; settings=(0 1); fi
            if [[ ${RELAY_OPENUP:-0} == 1 ]]; then policy=openup-; settings=(896 640); fi
            if [[ ${RELAY_FDWARM:-0} == 1 ]]; then policy=fdwarm-; settings=(0 1); fi
            if [[ ${RELAY_EVEN8:-0} == 1 ]]; then policy=even8-; settings=(0 1); fi
            if [[ $handoff != 0 ]]; then policy=handoff8-; settings=(2240 2176); fi
            if [[ $handoff == probe ]]; then settings=(2176 2176probe); fi
            if [[ $handoff == probe-baseline ]]; then settings=(2240 2176probe); fi
            if [[ $handoff == probe64 ]]; then settings=(2176probe 2176probe64); fi
            if [[ $handoff == probe-wide ]]; then settings=(2176probe 2176probe-w10); fi
            if [[ $handoff == probe-order ]]; then settings=(2176probe-fifo 2176probe-pick); fi
            if [[ $handoff == probe-small ]]; then settings=(2176probe-fifo 2176probe-small); fi
            if [[ $handoff == probe-timer ]]; then settings=(2176probe-timer0 2176probe-timer1); fi
            if [[ $handoff == probe-clock ]]; then settings=(2176probe-clock1000 2176probe-clock500); fi
            if [[ $handoff == probe-bend ]]; then settings=(2176probe-bend0 2176probe-bend1); fi
            if [[ $handoff == probe-bend-fast ]]; then settings=(2176probe-fast0 2176probe-fast1); fi
            if [[ $handoff == probe-wan-start2 ]]; then settings=(2176probe-crestshort0 2176probe-crestshort1); fi
            if [[ $handoff == probe-wan-start16 ]]; then settings=(2176probe-crestlong0 2176probe-crestlong1); fi
            if [[ $handoff == probe-wan-shift9 ]]; then settings=(2176probe-crestwide0 2176probe-crestwide1); fi
            if [[ $handoff == probe-wan-shift12 ]]; then settings=(2176probe-crestquarter0 2176probe-crestquarter1); fi
            if [[ $handoff == probe-wan-shift13 ]]; then settings=(2176probe-cresteighth0 2176probe-cresteighth1); fi
            if [[ $handoff == probe-wan-total ]]; then settings=(2176probe-cresttotal0 2176probe-cresttotal1); fi
            if [[ $handoff == probe-wan-least ]]; then settings=(2176probe-crestleast0 2176probe-crestleast1); fi
            if [[ $handoff == probe-wan-iw[46] ]]; then
                settings=("2176probe-crestv${handoff: -1}iw0" "2176probe-crestv${handoff: -1}iw1")
            fi
            if [[ $handoff == probe-wan-list ]]; then settings=(2176probe-crestlist1 2176probe-crestlist0); fi
            if [[ $handoff == probe-wan-rps ]]; then settings=(2176probe-crestrps1 2176probe-crestrps0); fi
            if [[ $handoff == probe-wan-gro ]]; then settings=(2176probe-crestgro0 2176probe-crestgro1); fi
            if [[ $handoff == probe-crest-iw ]]; then settings=(2176probe-crestiw10 2176probe-crestiw14); fi
            if [[ $handoff == probe-crest ]]; then settings=(2176probe-crest1000 2176probe-crest750); fi
            if [[ $handoff == probe-front ]]; then settings=(2176probe-front1000 2176probe-front500); fi
            if [[ $handoff == probe-phase ]]; then settings=(2176probe-phase0 2176probe-phase2); fi
            if [[ $handoff == probe-pairs ]]; then settings=(2176probe-phase0 2176probe-phase1); fi
            if [[ $handoff == probe-pairs-ref ]]; then settings=(2176probe-phase2 2176probe-phase1); fi
            if [[ -n $duplex_gap ]]; then policy=gap8-; settings=(1250 "$duplex_gap"); fi
            if [[ ${RELAY_SMOOTH8:-0} != 0 ]]; then policy=smooth8-; settings=(0 "$RELAY_SMOOTH8"); fi
            if [[ ${RELAY_EARLYUP:-0} == 1 ]]; then policy=earlyup-; settings=(0 1); fi
            if [[ ${RELAY_SACKNR:-0} == 1 ]]; then policy=sacknr-; settings=(44 8); fi
            if [[ ${RELAY_BUFFER20:-0} == 1 ]]; then policy=buffer20-; settings=(0 1); fi
            if [[ ${RELAY_RAMPBACK:-0} == 1 ]]; then policy=rampback-; settings=(0 1); fi
            if [[ ${RELAY_SOFTDOWN:-0} == 1 ]]; then policy=softdown-; settings=(0 1); fi
            ;;
        surge8) settings=(6 10) ;;
        minflow) settings=(0 64) ;;
    esac
    {
        echo 'base down 1'
        for order in 01 10 10 01 10 01 01 10 01 10 10 01 10 01 01 10; do
            for pos in 0 1; do
                value=${settings[${order:pos:1}]}
                if [[ $suite == surge8 ]]; then
                    # Both host routes use this initial receive window. Hold
                    # the later window at high speed in both arms.
                    printf 'group3840bothfq2432pendingrfstick2s2240r256w%sp32c9250d64a2v2u2048eq0l15ts1fine both timed10 surge8\n' "$value"
                elif [[ $policy == handoff8- ]]; then
                    # The second comparison restores the original reference dial gap.
                    tag=$value
                    window=6
                    if [[ $value == 2176probe-* ]]; then window=10; fi
                    if [[ $handoff == *baseline && $value == 2240 ]]; then tag=2240ref; fi
                    printf 'group3840bothfq2432pendingrfstick2s%sr256w%sp32c9250d64a2v2u2048eq0l15ts0fine both timed10 handoff8-%s\n' "${value%%probe*}" "$window" "$tag"
                elif [[ $policy == batch8- || $policy == launch- || $policy == rounds- || $policy == sackus- || $policy == rttdip- || $policy == openup- || $policy == earlyup- || $policy == sacknr- || $policy == buffer20- || $policy == rampback- || $policy == softdown- || $policy == fdwarm- || $policy == even8- || $policy == smooth8- || $policy == gap8- ]]; then
                    printf 'group3840bothfq2432pendingrfstick2s2240r256w6p32c9250d64a2v2u2048eq0l15ts0fine both timed10 %s%s\n' "$policy" "$value"
                elif [[ $policy == wide10- ]]; then
                    printf 'group3840bothfq2432pendingrfstick2s2240r256w%sp32c9250d64a2v2u2048eq0l15ts0fine both timed10 wide10-%s\n' "$value" "$value"
                elif [[ $policy == stamp8- ]]; then
                    printf 'group3840bothfq2432pendingrfstick2s2240r256w6p32c9250d64a2v2u2048eq0l15ts%sfine both timed10 stamp8-%s\n' "$value" "$value"
                else
                    printf 'group3840bothfq2432pendingrfstick2s2240r256w6p32c9250d64a2v2u2048eq0l15ts1fine both timed10 %s%s\n' "$policy" "$value"
                fi
            done
        done
    } >forward.trials
    # The full sequence is palindromic. Swap adjacent pairs explicitly
    # so each position sees both settings across independent boots.
    awk 'NR==1 {print; next} NR%2==0 {first=$0; next} {print; print first}' forward.trials >swap.trials
    names=(forward swap)
    if [[ $pick_compare == 1 ]]; then
        # Bound each boot to eight pairs. A failed timing check invalidates
        # that whole boot. Retain the same 32 pairs and reverse each pair.
        for name in forward swap; do
            test "$(wc -l <"$name.trials")" = 33
            head -n 17 "$name.trials" >"$name-a.trials"
            sed -n '1p;18,$p' "$name.trials" >"$name-b.trials"
        done
        names=(forward-a swap-a forward-b swap-b)
    elif [[ $suite != dampstart && $suite != surge8 && $suite != minflow && $policy != batch8- && $policy != rounds- && $policy != sackus- && $policy != sacknr- && $policy != openup- && (${RELAY_CLIENT_START:-0} != 1 || $handoff == 1 || $handoff == probe64 || $handoff == probe-order) ]]; then
        cp forward.trials repeat.trials
        cp swap.trials confirm.trials
        names=(forward repeat swap confirm)
        if [[ $suite == coast8 ]]; then names=(forward swap repeat confirm); fi
    fi
    for name in "${names[@]}"; do run "$name" 10000 "$name"; done
elif [[ $suite == probeup ]]; then
    # Same WAN sockets and line model as wire1. Change only the UP gain.
    probe_pair() {
        local direction=$1 gains=(320 288) gain
        if [[ $2 == 21 ]]; then gains=(288 320); fi
        for gain in "${gains[@]}"; do
            printf 'group3840bothfq2432pendingrfstick2s2240r256w6p32c9250d64a2v2u2048eq0l15ts1fine %s timed10 probeup%s\n' \
                "$direction" "$gain"
        done
    }
    {
        echo 'base down 1'
        for order in 12 21 21 12; do
            probe_pair both "$order"
            probe_pair up "$order"
            probe_pair both "${order:1}${order:0:1}"
            probe_pair both "$order"
        done
        probe_pair down8 12
    } >forward.trials
    head -n 1 forward.trials >reverse.trials
    tail -n +2 forward.trials | tac >>reverse.trials
    for name in forward reverse; do run "$name" 10000 "$name"; done
elif [[ $suite == wirefit ]]; then
    # Keep standard ProbeBW pacing, vary only the balanced-growth threshold.
    {
        echo 'base down 1'
        for order in 12 21 21 12 21 12 12 21 12 21 21 12; do
            for i in 0 1; do
                threshold=9250
                if [[ ${order:i:1} == 2 ]]; then threshold=9100; fi
                printf 'group3840bothfq2432pendingrfstick2s2240r256w6p32c%sd64a2v2u2048eq0l15ts1fine both timed10 wire1\n' "$threshold"
            done
        done
    } >fit.trials
    head -n 1 fit.trials >mirror.trials
    tail -n +2 fit.trials | tac >>mirror.trials
    for name in fit mirror; do run "$name" 10000 "$name"; done
elif [[ ${RELAY_DOWN_TS:-0} == 1 || ${RELAY_DOWN_GAP:-0} != 0 || ${RELAY_DOWN_STEP:-0} == 1 ]]; then
    # Match the wire download trial with its larger initial receive window.
    {
        echo 'base down 1'
        for order in 10 01 01 10 01 10 10 01 10 01 01 10 01 10 10 01; do
            for pos in 0 1; do
                stamp=${order:pos:1}
                setting=down-ts-$stamp
                ratio=64
                if [[ ${RELAY_DOWN_GAP:-0} != 0 ]]; then
                    if [[ $stamp == 1 ]]; then setting=down-gap-1250; else setting=down-gap-$RELAY_DOWN_GAP; fi
                    stamp=0
                fi
                if [[ ${RELAY_DOWN_STEP:-0} == 1 ]]; then
                    if [[ $stamp == 0 ]]; then ratio=32; fi
                    setting=down-step-$ratio
                    stamp=0
                fi
                printf 'group3840bothfq2432pendingrfstick2s2240r256w10p32c9250d%sa2v2u2048eq0l15ts%sfine down8 timed10 %s\n' "$ratio" "$stamp" "$setting"
            done
        done
    } >forward.trials
    awk 'NR==1 {print; next} NR%2==0 {first=$0; next} {print; print first}' forward.trials >swap.trials
    for name in forward swap; do run "$name" 10000 "$name"; done
elif [[ $suite == wire ]]; then
    # Same wire cost for both arms. Vary the initial receive window on
    # downloads and the WAN ProbeBW margin during simultaneous transfers.
    wire_pair() {
        local direction=$1 order=$2 i rw pct
        for i in 0 1; do
            rw=6
            pct=1
            if [[ ${order:i:1} == 2 ]]; then
                if [[ $direction == down8 ]]; then rw=10; else pct=2; fi
            fi
            printf 'group3840bothfq2432pendingrfstick2s2240r256w%sp32c9250d64a2v2u2048eq0l15ts1fine %s timed10 wire%s\n' \
                "$rw" "$direction" "$pct"
        done
    }
    {
        echo 'base down 1'
        for order in 12 21 21 12 21 12 12 21; do
            wire_pair down8 "$order"
            wire_pair both "${order:1}${order:0:1}"
        done
    } >forward.trials
    head -n 1 forward.trials >reverse.trials
    tail -n +2 forward.trials | tac >>reverse.trials
    for name in forward reverse; do run "$name" 10000 "$name"; done
elif [[ $suite == margin ]]; then
    # Keep the relay policy constant. Balance all six orders per direction.
    pace_group() {
        local direction=$1 order=$2 pos
        for ((pos=0; pos<${#order}; pos++)); do
            printf 'group3840bothfq2432pendingrfstick2s2240r256w6p32c9250d64a2v2u2048eq0l15ts1fine %s timed10 margin%s\n' \
                "$direction" "${order:pos:1}"
        done
    }
    {
        echo 'base down 1'
        for order in 102 021 210 201 012 120; do
            pace_group both "$order"
            pace_group up "${order:1}${order:0:1}"
            pace_group both "${order:2}${order:0:2}"
        done
        pace_group down8 102
    } >forward.trials
    head -n 1 forward.trials >reverse.trials
    tail -n +2 forward.trials | tac >>reverse.trials
    # Recheck the standard and larger margins without the zero-margin arm.
    {
        echo 'base down 1'
        for order in 12 21 21 12 21 12; do
            pace_group both "$order"
            pace_group up "$order"
            pace_group both "${order:1}${order:0:1}"
        done
    } >confirm.trials
    head -n 1 confirm.trials >repeat.trials
    tail -n +2 confirm.trials | tac >>repeat.trials
    for name in forward reverse confirm repeat; do run "$name" 10000 "$name"; done
elif [[ $suite == downstart ]]; then
    # Download-only confirmation on the regular BBRv3 VM kernel.
    {
        echo 'base down 1'
        for first in 6 10 6 10 10 6 6 10 10 6 10 6; do
            printf 'group3840bothfq2432pendingrfstick2s2240r256w%dp32c9250d64a2v2u2048eq0l15ts1fine down8 timed10\n' \
                "$first" "$((16 - first))"
        done
    } >baseline.trials
    head -n 1 baseline.trials >swap.trials
    tail -n +2 baseline.trials | tac >>swap.trials
    for name in baseline swap; do run "$name" 10000 "$name"; done
elif [[ $suite == ackgap ]]; then
    # Kernel-only experiment. Keep the same relay and group policy in all arms.
    ack_group() {
        local way=$1 us
        shift
        for us in "$@"; do
            printf 'group3840bothfq2432pendingrfstick2s2240r256w6p32c9250d64a2v2u2048eq0l15ts1fine %s timed10 ackgap%d\n' "$way" "$us"
        done
    }
    {
        echo 'base down 1'
        for first in 0 20 40 40 20 0; do
            second=$(((first + 20) % 60))
            third=$(((first + 40) % 60))
            ack_group both "$first" "$second" "$third"
            ack_group down8 "$second" "$first" "$third"
            ack_group both "$second" "$first" "$third"
        done
        ack_group up 40 0 20
    } >forward.trials
    head -n 1 forward.trials >reverse.trials
    tail -n +2 forward.trials | tac >>reverse.trials
    # Repeat the smaller gap for downloads alone using balanced pairs.
    {
        echo 'base down 1'
        for first in 0 20 20 0 20 0 0 20 0 20 20 0; do
            ack_group down8 "$first" "$((20 - first))"
        done
    } >confirm.trials
    head -n 1 confirm.trials >repeat.trials
    tail -n +2 confirm.trials | tac >>repeat.trials
    # On known download-only traffic, separate a larger initial window
    # from the effect of spacing the returning ACKs.
    {
        echo 'base down 1'
        for order in 012 120 201 210 102 021 201 012 120 102 021 210; do
            for i in 0 1 2; do
                case ${order:i:1} in
                    0) ack_group down8 0 ;;
                    1) ack_group down8 0 | sed 's/w6p32/w10p32/' ;;
                    2) ack_group down8 20 | sed 's/w6p32/w10p32/' ;;
                esac
            done
        done
    } >window.trials
    head -n 1 window.trials >mirror.trials
    tail -n +2 window.trials | tac >>mirror.trials
    for name in forward reverse confirm repeat window mirror; do run "$name" 10000 "$name"; done
elif [[ $suite == snap8 ]]; then
    # Compare early recovery with the download-only two-sample policy.
    snap_pair() {
        printf 'group3840bothfq2432pendingrfstick2s2240r256w6p32c9250d64a2v%dl%dts1fine %s timed10\n' \
            "$1" "$2" "$3" "$((2 + candidate - $1))" "$2" "$3"
    }
    for candidate in 4 5; do
        if [[ $candidate == 4 ]]; then
            name=forward; mirror=reverse
        else
            name=staged; mirror=inverted
        fi
        {
            echo 'base down 1'
            for first in 2 "$candidate"; do
                other=$((2 + candidate - first))
                for ((i=0; i<3; i++)); do
                    snap_pair "$first" 20 down8
                    snap_pair "$other" 20 down8
                done
                snap_pair "$first" 18 down8
                snap_pair "$other" 15 down8
            done
            snap_pair 2 20 both
            snap_pair "$candidate" 15 up
        } >"$name.trials"
        head -n 1 "$name.trials" >"$mirror.trials"
        tail -n +2 "$name.trials" | tac >>"$mirror.trials"
        run "$name" 10000 "$name"
        run "$mirror" 10000 "$mirror"
    done
elif [[ $suite == guard8 ]]; then
    # Use the same 64 KiB upload trigger in all arms. Each initial boot
    # includes all six duplex permutations twice and two single-way controls.
    guard_group() {
        local way=$1 policy
        shift
        for policy in "$@"; do
            printf 'group3840bothfq2432pendingrfstick2s2240r256w6p32c9250d64a2v2u2048eq%dl15ts1fine %s timed10\n' \
                "$policy" "$way"
        done
    }
    {
        echo 'base down 1'
        for first in 0 1 2 2 1 0; do
            second=$(((first + 1) % 3))
            third=$(((first + 2) % 3))
            guard_group both "$first" "$second" "$third"
            guard_group both "$second" "$first" "$third"
        done
        guard_group down8 2 1 0
        guard_group up 1 0 2
    } >forward.trials
    head -n 1 forward.trials >reverse.trials
    tail -n +2 forward.trials | tac >>reverse.trials
    # Compare immediate growth against the same control in separate boots.
    {
        echo 'base down 1'
        for ((i=0; i<8; i++)); do
            guard_group both 0 3 3 0
        done
        guard_group down8 3 0
        guard_group up 0 3
    } >expand.trials
    head -n 1 expand.trials >mirror.trials
    tail -n +2 expand.trials | tac >>mirror.trials
    for name in forward reverse expand mirror; do run "$name" 10000 "$name"; done
elif [[ $suite == inlet ]]; then
    # Compare all six buffer orders with the previous download policy.
    inlet_group() {
        local way=$1 kib
        shift
        for kib in "$@"; do
            printf 'group3840bothfq2432pendingrfstick2s2240r256w6p32c9250d64a2v2u%sl15ts1fine %s timed10\n' \
                "$kib" "$way"
        done
    }
    {
        echo 'base down 1'
        sizes=(0 2048 3840)
        for i in 0 1 2; do
            a=${sizes[i]}
            b=${sizes[(i+1)%3]}
            c=${sizes[(i+2)%3]}
            inlet_group up "$a" "$b" "$c"
            inlet_group both "$b" "$c" "$a"
            inlet_group up "$b" "$a" "$c"
            inlet_group both "$a" "$c" "$b"
        done
        inlet_group down8 0 2048 3840
    } >forward.trials
    head -n 1 forward.trials >reverse.trials
    tail -n +2 forward.trials | tac >>reverse.trials
    for name in forward reverse; do run "$name" 10000 "$name"; done
    # First control for splitting the upload at 64 KiB. Then compare
    # directly to the original 1 MiB path, with more duplex pairs.
    for name in early direct; do
        if [[ $name == early ]]; then
            control=0e; main=up; extra=both; other_run=mirror
        else
            control=0; main=both; extra=up; other_run=backward
        fi
        {
            echo 'base down 1'
            for first in "$control" 2048e; do
                if [[ $first == "$control" ]]; then other=2048e; else other=$control; fi
                inlet_group "$main" "$first" "$other"
                inlet_group "$extra" "$other" "$first"
                inlet_group "$main" "$other" "$first"
                inlet_group "$main" "$first" "$other"
                inlet_group "$extra" "$first" "$other"
                inlet_group "$main" "$other" "$first"
            done
            inlet_group down8 "$control" 2048e
        } >"$name.trials"
        head -n 1 "$name.trials" >"$other_run.trials"
        tail -n +2 "$name.trials" | tac >>"$other_run.trials"
        run "$name" 10000 "$name"
        run "$other_run" 10000 "$other_run"
    done
elif [[ $suite == rebound ]]; then
    # Compare only the recovery step. Both arms use flight8 policy 2.
    step_pair() {
        printf 'group3840bothfq2432pendingrfstick2s2240r256w6p32c9250d64a2v%dl%dts1fine %s timed10\n' \
            "$1" "$2" "$3" "$((candidate - $1))" "$2" "$3"
    }
    for name in forward confirm selective uneven; do
        case "$name" in
            forward) candidate=1; mirror=reverse ;;
            confirm) candidate=1; mirror=repeat ;;
            selective) candidate=2; mirror=inverted ;;
            uneven) candidate=3; mirror=flipped ;;
        esac
        {
            echo 'base down 1'
            for first in 0 "$candidate"; do
                other=$((candidate - first))
                if [[ $name == uneven ]]; then
                    # Give the 20 ms download twice as many pairs for the
                    # less common case of a single slow connection.
                    step_pair "$first" 20 down8
                    step_pair "$other" 20 down8
                    step_pair "$first" 18 down8
                    step_pair "$other" 20 both
                    step_pair "$first" 20 down8
                    step_pair "$other" 15 down8
                    step_pair "$other" 20 down8
                    continue
                fi
                step_pair "$first" 20 down8
                if [[ $name != confirm ]]; then step_pair "$other" 15 both; fi
                step_pair "$first" 18 both
                step_pair "$other" 20 both
                if [[ $name != confirm ]]; then step_pair "$first" 15 down8; fi
                step_pair "$other" 18 down8
                step_pair "$other" 20 down8
                step_pair "$first" 20 both
            done
            if [[ $name != confirm ]]; then step_pair 0 15 up; fi
        } >"$name.trials"
        head -n 1 "$name.trials" >"$mirror.trials"
        tail -n +2 "$name.trials" | tac >>"$mirror.trials"
        run "$name" 10000 "$name"
        run "$mirror" 10000 "$mirror"
    done
elif [[ $suite == flight8 ]]; then
    # At 2.1 s the simulated ISP keeps its delay or adds 5 ms. Neither
    # time nor delay is supplied to the relay. All use the 64 KiB ramp.
    flight_group() {
        local ms=$1 way=$2 policy
        shift 2
        for policy in "$@"; do
            printf 'group3840bothfq2432pendingrfstick2s2240r256w6p32c9250d64a%dl%dts1fine %s timed10\n' \
                "$policy" "$ms" "$way"
        done
    }
    {
        echo 'base down 1'
        # The second boot supplies the other three permutations.
        for first in 0 1 2; do
            second=$(((first + 1) % 3))
            third=$(((first + 2) % 3))
            flight_group 20 down8 "$first" "$second" "$third"
            flight_group 15 both "$second" "$third" "$first"
            flight_group 20 both "$third" "$first" "$second"
            flight_group 15 down8 "$first" "$second" "$third"
        done
        flight_group 15 up 1 0 2
    } >forward.trials
    head -n 1 forward.trials >reverse.trials
    tail -n +2 forward.trials | tac >>reverse.trials
    # Give both candidates the same schedule against a fresh control.
    flight_recheck() {
        local candidate=$1 first other
        {
            echo 'base down 1'
            for first in 0 "$candidate"; do
                other=$((candidate-first))
                flight_group 20 both "$first" "$other"
                flight_group 20 down8 "$other" "$first"
                flight_group 15 both "$other" "$first"
                flight_group 20 down8 "$first" "$other"
                flight_group 15 down8 "$first" "$other"
                flight_group 20 both "$other" "$first"
            done
        } >"$2.trials"
        head -n 1 "$2.trials" >"$3.trials"
        tail -n +2 "$2.trials" | tac >>"$3.trials"
    }
    flight_recheck 1 confirm repeat
    flight_recheck 2 buffer mirror
    for name in forward reverse confirm repeat buffer mirror; do run "$name" 10000 "$name"; done
elif [[ $suite == ramp8 ]]; then
    # Only pure download groups use the new growth policy. Include duplex
    # and upload controls to check the other paths with the same binary.
    ramp8_group() {
        local way=$1 duration=$2 ratio
        shift 2
        for ratio in "$@"; do
            printf 'group3840bothfq2432pendingrfstick2s2240r256w6p32c9250d%dts1fine %s %s\n' \
                "$ratio" "$way" "$duration"
        done
    }
    {
        echo 'base down 1'
        for order in '0 64 96' '64 96 0' '96 0 64' '0 96 64' '96 64 0' '64 0 96'; do
            read -r a b c <<<"$order"
            ramp8_group down8 timed10 "$a" "$b" "$c"
            ramp8_group down8 timed "$b" "$c" "$a"
        done
        ramp8_group both timed10 0 64 96
        ramp8_group both timed 96 0 64
        ramp8_group up timed10 64 96 0
    } >forward.trials
    head -n 1 forward.trials >reverse.trials
    tail -n +2 forward.trials | tac >>reverse.trials
    # Recheck the 64 KiB stride against the existing policy in adjacent
    # pairs on new boots. Alternate which policy goes first for each length.
    {
        echo 'base down 1'
        for first in 0 64 0 64 0 64 0 64; do
            ramp8_group down8 timed10 "$first" "$((64-first))"
            ramp8_group down8 timed "$((64-first))" "$first"
        done
    } >confirm.trials
    head -n 1 confirm.trials >repeat.trials
    tail -n +2 confirm.trials | tac >>repeat.trials
    for name in forward reverse confirm repeat; do run "$name" 10000 "$name"; done
elif [[ $suite == stamp ]]; then
    # In this isolated guest only, compare negotiated TCP timestamps.
    # Keep the existing 2 ms relay and both simulated peers unchanged.
    stamp_pair() {
        printf 'group3840bothfq2432pendingrfstick2s2240r256w6p32c9250ts%dfine %s %s\n' \
            "$1" "$2" "$3" "$((1 - $1))" "$2" "$3"
    }
    {
        echo 'base down 1'
        for first in 1 0 0 1 0 1; do stamp_pair "$first" both timed10; done
        for first in 0 1 1 0; do
            stamp_pair "$first" down8 timed10
            stamp_pair "$((1-first))" up timed10
            stamp_pair "$first" both timed
        done
        for first in 1 0; do stamp_pair "$first" down8 timed; done
    } >forward.trials
    head -n 1 forward.trials >reverse.trials
    tail -n +2 forward.trials | tac >>reverse.trials
    # Interleave the long duplex and download runs on two fresh boots.
    {
        echo 'base down 1'
        for first in 1 0; do
            stamp_pair "$first" down8 timed10
            stamp_pair "$((1-first))" both timed10
            stamp_pair "$first" up timed10
            stamp_pair "$((1-first))" down8 timed
            stamp_pair "$first" both timed10
            stamp_pair "$((1-first))" down8 timed10
            stamp_pair "$first" both timed
        done
    } >confirm.trials
    head -n 1 confirm.trials >repeat.trials
    tail -n +2 confirm.trials | tac >>repeat.trials
    for name in forward reverse confirm repeat; do run "$name" 10000 "$name"; done
elif [[ $suite == tick ]]; then
    # Adjacent pairs change only the initial sampling interval. Use the
    # same 32 MiB pivot, 2240 KiB target and 9250 Mbps growth threshold.
    tick_pair() {
        printf 'group3840bothfq2432pendingrfstick%ds2240r256w6p32c9250fine %s %s\n' \
            "$1" "$2" "$3" "$((3 - $1))" "$2" "$3"
    }
    {
        echo 'base down 1'
        for first in 2 1 1 2 1 2 2 1; do tick_pair "$first" both timed10; done
        for first in 1 2 2 1 2 1; do tick_pair "$first" both timed; done
        for first in 2 1; do
            tick_pair "$first" down8 timed10
            tick_pair "$first" down8 timed
        done
        tick_pair 2 up timed10
    } >forward.trials
    head -n 1 forward.trials >reverse.trials
    tail -n +2 forward.trials | tac >>reverse.trials
    run forward 10000 forward
    run reverse 10000 reverse
    # Repeat duplex transfers in fresh guests, mixing durations this time.
    {
        echo 'base down 1'
        for first in 1 2 2 1; do
            tick_pair "$first" both timed10
            tick_pair "$first" both timed
            tick_pair "$((3-first))" both timed10
        done
    } >confirm.trials
    head -n 1 confirm.trials >repeat.trials
    tail -n +2 confirm.trials | tac >>repeat.trials
    run confirm 10000 confirm
    run repeat 10000 repeat
    # Check download-only startup without any preceding duplex transfer.
    {
        echo 'base down 1'
        for first in 2 1 1 2 1 2; do tick_pair "$first" down8 timed10; done
        for first in 1 2 2 1; do tick_pair "$first" down8 timed; done
    } >download.trials
    head -n 1 download.trials >mirror.trials
    tail -n +2 download.trials | tac >>mirror.trials
    run download 10000 download
    run mirror 10000 mirror
elif [[ $suite == capacity || $suite == rejoin || $suite == trim || $suite == idle || $suite == idlehold ]]; then
    prefix=group3840bothfq2432pendingrfstick2s2240r256w6p32c9250m
    trace_suffix=p
    if [[ $suite == rejoin ]]; then prefix+=1j; fi
    if [[ $suite == idle || $suite == idlehold ]]; then prefix+=1j1i; fi
    if [[ $suite == trim ]]; then
        prefix+=1j1t
        trace_suffix=
    fi
    echo 'base down 1' >forward.trials
    echo 'base down 1' >trace.trials
    turns=(0 1 1 0 1 0 0 1 0 1)
    if [[ $suite == idle ]]; then turns=(0 1 1 0 1 0); fi
    if [[ $suite == idlehold ]]; then
        # All six orders of normal, fast and fast with a slowdown check.
        turns=()
        printf "${prefix}%dpfine both timed10\n" 0 1 2 1 2 0 2 0 1 0 2 1 2 1 0 1 0 2 >>trace.trials
        printf "${prefix}%dfine both timed10\n" 0 1 2 1 2 0 >>forward.trials
    fi
    for turn in "${turns[@]}"; do
        printf "${prefix}%d${trace_suffix}fine both timed10\n" "$turn" "$((1-turn))" >>trace.trials
        if [[ $suite != idle ]]; then
            printf "${prefix}%dfine both timed10\n" "$turn" "$((1-turn))" >>forward.trials
        fi
    done
    if [[ $suite == idle ]]; then
        printf "${prefix}%dfine both timed10\n" 0 1 1 0 >>forward.trials
    fi
    if [[ $suite == trim ]]; then
        for turn in 1 0 0 1 1 0; do
            printf "${prefix}%dfine both timed10\n" "$turn" "$((1-turn))" >>forward.trials
        done
    fi
    short_order=(0 1 1 0 1 0 0 1)
    single_order=(0 1)
    if [[ $suite == idlehold ]]; then
        short_order=(2 0 1 0 2 1)
        single_order=(0 1 2)
    fi
    printf "${prefix}%dfine both timed\n" "${short_order[@]}" >>forward.trials
    for direction in down8 up; do
        printf "${prefix}%dfine $direction timed10\n" "${single_order[@]}" >>forward.trials
    done
    head -n 1 forward.trials >reverse.trials
    tail -n +2 forward.trials | tac >>reverse.trials
    run forward 10000 forward
    run reverse 10000 reverse
    # Separate trace boots in opposite orders. Only trim runs the trace without pauses.
    head -n 1 trace.trials >retrace.trials
    tail -n +2 trace.trials | tac >>retrace.trials
    RELAY_DIP_TRACE=1 run trace 10000 trace
    RELAY_DIP_TRACE=1 run retrace 10000 retrace
    if [[ $suite == idlehold ]]; then
        # Confirm the effect of waiting with the same fast start in both arms.
        echo 'base down 1' >confirmtrace.trials
        for first in 1 2 2 1 1 2 2 1; do
            printf "${prefix}%dpfine both timed10\n" "$first" "$((3-first))" >>confirmtrace.trials
        done
        head -n 1 confirmtrace.trials >repeattrace.trials
        tail -n +2 confirmtrace.trials | tac >>repeattrace.trials
        RELAY_DIP_TRACE=1 run confirmtrace 10000 confirmtrace
        RELAY_DIP_TRACE=1 run repeattrace 10000 repeattrace
    fi
elif [[ $suite == entry ]]; then
    {
        echo 'base down 1'
        n_entry=0
        # Six long and eight short pairs, balancing which one runs first.
        for turn in 0 1 1 0 1 0 0 1; do
            if [[ $turn == 0 ]]; then pair=(896 640); else pair=(640 896); fi
            if (( ++n_entry <= 6 )); then
                printf 'group3840bothfq2432pendingrfstick2s2240r256w6p32c9250r0i%dfine both timed10\n' "${pair[@]}"
            fi
            printf 'group3840bothfq2432pendingrfstick2s2240r256w6p32c9250r0i%dfine both timed\n' "${pair[@]}"
        done
        for direction in down8 up; do
            printf "group3840bothfq2432pendingrfstick2s2240r256w6p32c9250r0i%dfine $direction timed10\n" 896 640
        done
    } >forward.trials
    head -n 1 forward.trials >reverse.trials
    tail -n +2 forward.trials | tac >>reverse.trials
    run forward 10000 forward
    run reverse 10000 reverse
elif [[ $lift_suite == 1 ]]; then
    case "$suite" in
        wancc|lead|boost|boost7|solo|skew|spread|affinity|workers|prefix|front|takeoff|flock|concurrency|downcopy|reorder|wangain|cadence|initcwnd|settle|txbuf|taper|synstart|pivot|cruise|stagger|balance|rescue)
            if [[ $suite == workers || $suite == prefix || $suite == takeoff || $suite == flock || $suite == concurrency || $suite == reorder || $suite == wangain || $suite == cadence || $suite == initcwnd || $suite == settle || $suite == txbuf || $suite == taper || $suite == synstart || $suite == pivot || $suite == cruise || $suite == stagger || $suite == balance || $suite == rescue ]]; then
                three_way_confirmation forward
            else
                paired_trials forward
            fi
            head -n 1 forward.trials >reverse.trials
            tail -n +2 forward.trials | tac >>reverse.trials
            ;;
        spacing|batch|flight|rise|perflow|overlap|rank|acktiming|synwindow|credit|headroom|unsent) four_way_trials ;;
        *) lift_trials ;;
    esac
    run forward 10000 forward
    run reverse 10000 reverse
    if [[ $suite == flock || $suite == downcopy ]]; then
        paired_trials confirm
        run confirm 10000 confirm
    elif [[ $suite == takeoff ]]; then
        paired_trials confirm
        run confirm 10000 confirm
        paired_trials repeat
        run repeat 10000 repeat
    elif [[ $suite == front || $suite == reorder || $suite == wangain || $suite == cadence || $suite == initcwnd || $suite == settle || $suite == taper || $suite == synstart || $suite == pivot || $suite == cruise || $suite == stagger ]]; then
        paired_trials reference
        run reference 10000 reference
        if [[ $suite == reorder || $suite == wangain || $suite == cadence || $suite == initcwnd || $suite == settle || $suite == taper || $suite == synstart || $suite == pivot || $suite == cruise || $suite == stagger ]]; then
            head -n 1 reference.trials >mirror.trials
            tail -n +2 reference.trials | tac >>mirror.trials
            run mirror 10000 mirror
        fi
        if [[ $suite == initcwnd || $suite == synstart ]]; then
            paired_trials confirm
            run confirm 10000 confirm
            head -n 1 confirm.trials >repeat.trials
            tail -n +2 confirm.trials | tac >>repeat.trials
            run repeat 10000 repeat
        fi
    elif [[ $suite == prefix ]]; then
        three_way_confirmation confirm
        run confirm 10000 confirm
    elif [[ $suite == spread || $suite == affinity ]]; then
        three_way_confirmation
        run confirm 10000 confirm
        if [[ $suite == affinity ]]; then
            paired_trials repeat
            run repeat 10000 repeat
        fi
    elif [[ $suite == lift ]]; then
        lift_confirmation
        run confirm 10000 confirm
    elif [[ $suite == lanrx || $suite == opening || $suite == spacing || $suite == flight || $suite == rise || $suite == perflow || $suite == overlap || $suite == rank || $suite == acktiming || $suite == synwindow || $suite == credit || $suite == headroom || $suite == unsent ]]; then
        if [[ $suite == opening ]]; then opening_confirmation; fi
        if [[ $suite == spacing || $suite == rise || $suite == perflow || $suite == overlap || $suite == rank || $suite == acktiming || $suite == synwindow || $suite == credit || $suite == headroom || $suite == unsent ]]; then three_way_confirmation; fi
        if [[ $suite == flight ]]; then paired_trials confirm; fi
        run confirm 10000 confirm
        if [[ $suite == rank || $suite == headroom || $suite == unsent ]]; then
            paired_trials repeat
            run repeat 10000 repeat
        elif [[ $suite == synwindow || $suite == credit ]]; then
            three_way_confirmation repeat
            run repeat 10000 repeat
        elif [[ $suite == acktiming ]]; then
            paired_trials loss
            head -n 1 loss.trials >mirror.trials
            tail -n +2 loss.trials | tac >>mirror.trials
            run loss 10000 loss
            run mirror 10000 mirror
        fi
    fi
elif [[ $suite == group || $suite == steering || $suite == lancc || $queue_suite == 1 ]]; then
    group_trials
    run overlap 10000 overlap
    run burst 10000 burst
    run mirror 10000 mirror
    if [[ $suite == group ]]; then
        run control 10000 control
    else
        run download 10000 download
        if [[ $queue_suite == 1 ]]; then
            run recheck 10000 recheck
            run reverse 10000 reverse
            if [[ $suite == clamp || $suite == stage ]]; then
                window_confirmation
                run confirm 10000 confirm
            elif [[ $suite == pathfq || $suite == steady ]]; then
                path_confirmation
                run confirm 10000 confirm
                if [[ $suite == steady ]]; then
                    steady_confirmation
                    run wancheck 10000 wancheck
                fi
            fi
        fi
    fi
elif [[ $suite == ack ]]; then
    ack_trials
    run feedback 10000 feedback
    run paired 10000 paired
    run single 10000 single
    run recheck 10000 recheck
elif [[ $suite == ramp ]]; then
    ramp_trials
    run sustain 10000 sustain
    run short 10000 short
elif [[ $suite == receive ]]; then
    receive_trials
    run both10 10000 duplex
    run singles 10000 solo
    kernel="$parent/bzImage-relay-lab" run both82 8200 duplex
    run download 10000 download
elif [[ $suite == duplex ]]; then
    duplex_trials
    run long 10000 long
    run short 10000 short
    run reverse 10000 reverse
else
    printf '%s timed\n' 'base down' 'start500 down' 'start2000 down' \
        'start2000 both' 'start500 both' 'base both' \
        'start500 both' 'base both' 'start2000 both' \
        'start2000 down' 'base down' 'start500 down' >"$src/first"
    cat "$src/first" >start.trials
    tac "$src/first" >>start.trials
    # Preserve the initial cold runs. The remaining VMs start with an unscored 1 MiB per flow.
    for f in warm check sustain; do echo 'base down 1' >"$f.trials"; done
    awk '{$1=($1=="base" ? "start2000" : $1=="start2000" ? "base" : $1); print}' start.trials >>warm.trials
    awk '{$2=($2=="down" ? "up" : NR<=12 ? "solo4" : "solo6"); print}' start.trials >>check.trials
    sed 's/ timed$/ timed10/' start.trials >>sustain.trials
    run start10 10000 start
    run start82 8200 start
    run warm 10000 warm
    run check 10000 check
    run sustain 10000 sustain
fi
# Sampling the simulated senders adds work. Keep this boot out of the speed comparison.
if [[ $suite == balance || $suite == rescue ]]; then
    awk 'NR == 1 || ($2 == "both" && $3 == "timed10")' forward.trials reverse.trials >trace.trials
    RELAY_DIP_TRACE=1 run trace 10000 trace
fi
if [[ $suite == balance ]]; then
    # Repeat only the promising short transfer on two independent boots.
    {
        echo 'base down 1'
        for first in 0 2 0 2 2 0 2 0; do
            printf 'group3840bothfq2432pendingrfstick2s2240r256w6p32c9250b%dfine both timed\n' "$first" "$((2-first))"
        done
    } >confirm.trials
    head -n 1 confirm.trials >repeat.trials
    tail -n +2 confirm.trials | tac >>repeat.trials
    run confirm 10000 confirm
    run repeat 10000 repeat
elif [[ $suite == cruise || $suite == stagger ]]; then
    awk 'NR == 1 || ($2 == "both" && $3 == "timed10")' reference.trials >trace.trials
    if [[ $suite == stagger ]]; then
        awk '$2 == "both" && $3 == "timed10"' mirror.trials >>trace.trials
    fi
    RELAY_DIP_TRACE=1 run trace 10000 trace
fi
python3 "$lab/summarize.py" "${logs[@]}" >comparison.csv
sha256sum start-lab *.trials *.log comparison.csv "../$kernel_rel" >SHA256SUMS
if [[ $suite == receive ]]; then
    sha256sum ../bzImage-relay-lab >>SHA256SUMS
fi
if [[ $suite == cruise || $suite == stagger || $suite == balance || $suite == rescue || $suite == capacity || $suite == rejoin || $suite == trim || $suite == idle || $suite == idlehold ]]; then
    python3 -B "$lab/loss_trace.py" trace.log >trace.tsv
    sha256sum trace.tsv >>SHA256SUMS
    if [[ $suite == rescue ]]; then
        python3 -B "$lab/loss_trace.py" --opening trace.log >opening.tsv
        sha256sum opening.tsv >>SHA256SUMS
    elif [[ $suite == capacity || $suite == rejoin || $suite == trim || $suite == idle || $suite == idlehold ]]; then
        python3 -B "$lab/loss_trace.py" retrace.log >retrace.tsv
        summary=paused.csv
        if [[ $suite == trim ]]; then summary=observed.csv; fi
        python3 -B "$lab/summarize.py" trace.log retrace.log >"$summary"
        sha256sum retrace.tsv "$summary" >>SHA256SUMS
        if [[ $suite == idlehold ]]; then
            for name in confirmtrace repeattrace; do
                python3 -B "$lab/loss_trace.py" "$name.log" >"$name.tsv"
            done
            python3 -B "$lab/summarize.py" confirmtrace.log repeattrace.log >confirmation.csv
            sha256sum confirmtrace.tsv repeattrace.tsv confirmation.csv >>SHA256SUMS
        fi
    fi
fi
if [[ $lift_suite == 1 ]]; then sha256sum lift-test >>SHA256SUMS; fi
sha256sum -c SHA256SUMS
