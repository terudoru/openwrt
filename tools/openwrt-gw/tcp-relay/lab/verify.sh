#!/bin/bash
# Run the Linux/amd64 relay with synthetic traffic only.
set -euo pipefail
export LC_ALL=C
here=$(cd "$(dirname "$0")" && pwd)
kernel=$(realpath "$1")
rootfs=$(realpath "$2")
relay=$(realpath "$3")
trials=$(realpath "$4")
adaptive_modes='watch|lift|mild|auto|edge|room|keep|wide|plain|wait|audit|quiet|sendcubic|lead120|direct|over(30|60)|reserve|batch(8|16|32)|flight(4|20|40)|rise(64|128|256)|each(64|256)|rank(1024|1280|1792)|boost7?|prompt|flush|promptflush|unmerged|first(4|6|dual2?)|credit(16|32|64)|soft32|early(32|128)|pending(16|64|256|1024|auto|hold|3x9|9x3|pace(0|8|16)|rfs(off|wan|lan|both|split|swap|go[248]|cpu[123]|ofo[012]|gain(277|200|150)|tick(1s2240r256w6p32c9250|2(iw(10|40|80)|rw10|s(2240(tx(0|24|32)|r(32|128|256(w(6(p(28|32(c(9000|9100|9250ts[01]|9250d(0|64|96|64a([012]l(15|20)|2v([012345]l(15|18|20)|2u(0e?|2048(e(q[0123])?)?|3840)l15)))ts1|9250(g[013]|m((0|1(j[01]|j1i[012])?)p?|1j1t[01])|b[012]|r(0|32|64|0i(640|896)))?))?|36))?|8|10))?))?|2336|2432))?|5|10)|buf(0|256)|bdp(0|3|12)|front[01]|step(24|40)|copy(0|16|64|2x(0|64))))|gap(875|1600|1875|mix)'
guest_test=
if [[ $# == 5 ]]; then guest_test=$(realpath "$5"); fi
echo "d09cb68dd78a7f7b1c4ed788ad42162e07ec094b20f66b382cd4f91c9443970f  $rootfs" | sha256sum -c -
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
cd "$work"
mkdir -p guest/{dev,proc,sys,run,test/lib,tmp}
tar --no-same-owner --exclude='lib/modules' -xzf "$rootfs" -C guest
test ! -d guest/lib/modules
guest_tools=("$(command -v ip)" "$(command -v tc)")
probe_flags=()
if grep -Eq ' handoff8-2176probe-crest(gro|rps|list|v[46]iw|total|least|wide|quarter|eighth|short|long)' "$trials"; then
    command -v ethtool >/dev/null || { echo "WAN GRO comparison requires ethtool" >&2; exit 2; }
    guest_tools+=("$(command -v ethtool)")
    probe_flags+=(-DRELAY_GRO8)
fi
cp -L "${guest_tools[@]}" guest/test/
ldd "${guest_tools[@]}" |
    awk '{for(i=1;i<=NF;i++)if($i~/^\// && $i!~/:$/)print $i}' | sort -u |
    while read -r lib; do cp -L "$lib" guest/test/lib/; done
if grep -q ' handoff8-2176probe-crest' "$trials"; then probe_flags+=(-DRELAY_CREST8); fi
if grep -q ' coast87$' "$trials"; then probe_flags+=(-DRELAY_CROSS8); fi
if grep -Eq ' (burst8|delay8|queue8|stamp8|wide10|batch8|launch|rounds|rttdip|openup|earlyup|buffer20|rampback|softdown|fdwarm|even8|smooth8|gap8|handoff8|sacknr|sackus)-' "$trials"; then probe_flags+=(-DRELAY_BURST8 -DRELAY_CROSS8); fi
if grep -Eq ' (sacknr|buffer20|rampback|softdown|fdwarm|even8|smooth8|gap8|handoff8)-' "$trials"; then probe_flags+=(-DRELAY_RECOVERY); fi
if grep -q ' cpuset8-' "$trials"; then probe_flags+=(-DRELAY_CPUSET8); fi
if grep -q 'active8' "$trials"; then probe_flags+=(-DRELAY_ACTIVE8); fi
if grep -Eq ' active8([789]|1[01]) ' "$trials"; then probe_flags+=(-DRELAY_SHARE8); fi
if [[ ${RELAY_CLIENT_START:-0} == 1 ]]; then
    # Isolate the extra receiver observations from earlier comparisons.
    grep -Eq ' (surge8|wide10-(6|10)|fdwarm-[01]|gap8-(1250|1000|0)|handoff8-(2176(probe(64|-w10|-fifo|-pick|-small|-phase[012]|-(front|clock)(500|1000)|-crest(750|1000|iw10|iw14|(gro|rps|list|v[46]iw|total|least|wide|quarter|eighth|short|long)[01])|-(timer|bend|fast)[01])?)?|2240(ref)?))$' "$trials"
    probe_flags+=(-DRELAY_CLIENT_START)
    echo 'CLIENT_START 100 125 150 250'
fi
if [[ ${RELAY_FAMILY_WIDE:-0} != 0 ]]; then
    [[ ${RELAY_FAMILY_RX:-0} == 1 ]] || { echo "initial window comparison requires receiver timing" >&2; exit 2; }
fi
if [[ ${RELAY_FAMILY_RX:-0} == 1 ]]; then
    grep -q ' active85 pause0$' "$trials"
    probe_flags+=(-DRELAY_FAMILY_RX)
    echo 'FAMILY_START 100 125 150 175 200 225 250'
elif grep -q ' active86 ' "$trials"; then
    echo "family spacing requires receiver timing" >&2
    exit 2
fi
if [[ ${RELAY_DIP_TRACE:-0} == 1 ]]; then
    awk 'NR==1 {if ($0!="base down 1") exit 1; next}
         $0 !~ /^group3840bothfq2432pendingrfstick2s2240r256w6p32c(9100|9250(g[013]|m((0|1(j[01]|j1i[012])?)p?|1j1t[01])|b[012]|r(0|32|64|0i(640|896)))?)fine both timed10$/ {exit 1}
         END {if (NR < 2) exit 1}' "$trials"
    probe_flags=(-DRELAY_DIP_TRACE)
    if grep -q 'c9250m1j1t' "$trials"; then
        awk 'NR>1 && $1 !~ /c9250m1j1t[01]fine$/ {exit 1}' "$trials"
    elif grep -q 'c9250m1j1i' "$trials"; then
        awk 'NR>1 && $1 !~ /c9250m1j1i[012]pfine$/ {exit 1}' "$trials"
        probe_flags+=(-DRELAY_CAPACITY_PAUSE)
    elif grep -q 'c9250m' "$trials"; then
        awk 'NR>1 && $1 !~ /c9250m(0|1(j[01]|j1i[012])?)pfine$/ {exit 1}' "$trials"
        probe_flags+=(-DRELAY_CAPACITY_PAUSE)
    fi
    if grep -q 'c9250r' "$trials"; then
        awk 'NR>1 && $1 !~ /c9250r(0|32|64)fine$/ {exit 1}' "$trials"
        probe_flags+=(-DRELAY_RAMP_TRACE)
    fi
elif grep -Eq 'c9250m(0|1(j[01]|j1i[012])?)pfine' "$trials"; then
    echo "paused downloads require their own trace boot" >&2
    exit 1
fi
gcc -O2 -Wall -Wextra -Werror -static -pthread "${probe_flags[@]}" "$here/probe.c" -o guest/test/probe
gcc -O2 -Wall -Wextra -Werror -static "$here/../../bbr3/probe.c" -o guest/test/check-bbr3
cp "$relay" guest/test/tcp-relay
cp "$here/../90-tcp-relay.conf" guest/test/
cp "$here/init.sh" guest/init
chmod +x guest/init guest/test/tcp-relay
# The extra column selects a WAN fq or ProbeBW setting on the dedicated VM kernel.
# The route option is independent of the relay. Preserve the original
# policy for the guest and feed only the shared relay mode to its checks.
if grep -q 'active8' "$trials"; then
    awk -v wide="${RELAY_FAMILY_WIDE:-0}" '
         NR==1 {if ($0!="base down 1") exit 1; print "-"; next}
         NF!=5 || $1 !~ /^group3840bothfq2432pendingrfstick2s2240r256w(6|10)p32c9250d64a2v2u2048eq0l15ts1fine$/ ||
         $2!="both" || $3!="timed10" || $4 !~ /^active8([0-9]|1[0123])$/ || $5 !~ /^(pause[046]|paced[04])$/ {exit 1}
         $4 ~ /^active8([456]|1[23])$/ && $5!="pause0" {exit 1}
         wide !~ /^(0|1|shared)$/ {exit 1}
         wide==1 && $4!="active85" {exit 1}
         wide=="shared" && ($5!="pause0" || $4!=($1 ~ /w6p32/ ? "active80" : "active85")) {exit 1}
         wide==0 && $1 ~ /w10p32/ {exit 1}
         NR%2==0 {first=$4; load=$5; mode=$1}
         NR%2==1 && wide!=0 && mode==$1 {exit 1}
         NR%2==1 && wide==0 {
             low=first<$4 ? first : $4; high=first<$4 ? $4 : first
             if (low==high || load!=$5 || (variant && variant!=high)) exit 1
             wanted="active80"
             if (high=="active86") wanted="active85"
             if (high=="active89") wanted="active88"
             if (high=="active811") wanted="active810"
             if (low!=wanted) exit 1
             if ((high ~ /^active8([789]|1[01])$/)!=($5 ~ /^paced/)) exit 1
             variant=high
         }
         {print substr($4,8)} END {if (NR<3 || NR%2!=1) exit 1}' "$trials" >guest/test/active8
    if grep -Eqx '([789]|1[01])' guest/test/active8; then
        awk '{print (NR==1 ? "-" : substr($5,6))}' "$trials" >guest/test/share8
        awk '{print (NR==1 ? "-" : 0)}' "$trials" >guest/test/quiet8
    else
        awk '{print (NR==1 ? "-" : substr($5,6))}' "$trials" >guest/test/quiet8
    fi
    awk '{print (NR==1 ? "-" : "1")}' "$trials" >guest/test/coast8
    cp guest/test/coast8 guest/test/margin
    awk '{print $1}' "$trials" >guest/test/wire
elif grep -Eq ' (delay8|queue8|stamp8|wide10|batch8|launch|rounds|rttdip|openup|earlyup|buffer20|rampback|softdown|fdwarm|even8|smooth8|gap8|handoff8|sacknr|sackus)-' "$trials"; then
    policy=delay8
    if grep -q ' queue8-' "$trials"; then policy=queue8; fi
    if grep -q ' stamp8-' "$trials"; then policy=stamp8; fi
    if grep -q ' wide10-' "$trials"; then policy=wide10; fi
    if grep -q ' batch8-' "$trials"; then policy=batch8; fi
    if grep -q ' launch-' "$trials"; then policy=launch; fi
    if grep -q ' rounds-' "$trials"; then policy=rounds; fi
    if grep -q ' rttdip-' "$trials"; then policy=rttdip; fi
    if grep -q ' openup-' "$trials"; then policy=openup; fi
    if grep -q ' earlyup-' "$trials"; then policy=earlyup; fi
    if grep -q ' buffer20-' "$trials"; then policy=buffer20; fi
    if grep -q ' rampback-' "$trials"; then policy=rampback; fi
    if grep -q ' handoff8-' "$trials"; then policy=handoff8; fi
    if grep -q ' gap8-' "$trials"; then policy=gap8; fi
    if grep -q ' smooth8-' "$trials"; then policy=smooth8; fi
    if grep -q ' even8-' "$trials"; then policy=even8; fi
    if grep -q ' fdwarm-' "$trials"; then policy=fdwarm; fi
    if grep -q ' softdown-' "$trials"; then policy=softdown; fi
    if grep -q ' sackus-' "$trials"; then policy=sackus; fi
    if grep -q ' sacknr-' "$trials"; then policy=sacknr; fi
    awk -v policy="$policy" 'NR==1 {if ($0!="base down 1") exit 1; print "-"; next}
         {value=substr($4,length(policy)+2)
          window=(policy=="wide10" ? value : $4 ~ /^handoff8-2176probe-/ ? 10 : 6)
          target=(policy=="handoff8" ? substr(value,1,4) : 2240)
          stamp=(policy=="stamp8" ? value : policy!="wide10" && policy!="batch8" && policy!="launch" && policy!="rounds" && policy!="rttdip" && policy!="openup" && policy!="earlyup" && policy!="buffer20" && policy!="rampback" && policy!="softdown" && policy!="fdwarm" && policy!="even8" && policy!="smooth8" && policy!="gap8" && policy!="handoff8" && policy!="sackus" && policy!="sacknr")
          allowed=(policy=="handoff8" ? "(2240(ref)?|2176(probe(64|-w10|-fifo|-pick|-small|-phase[012]|-(front|clock)(500|1000)|-crest(750|1000|iw10|iw14|(gro|rps|list|v[46]iw|total|least|wide|quarter|eighth|short|long)[01])|-(timer|bend|fast)[01])?)?)" : policy=="gap8" ? "(1250|1000|0)" : policy=="smooth8" ? "(0|32|48)" : policy=="wide10" ? "(6|10)" : policy=="batch8" ? "(65535|24)" : policy=="sackus" ? "(1000|100)" : policy=="openup" ? "(896|640)" : policy=="sacknr" ? "(44|8)" : "[01]")}
         NF!=4 || $1!=("group3840bothfq2432pendingrfstick2s" target "r256w" window "p32c9250d64a2v2u2048eq0l15ts" stamp "fine") ||
         $2!="both" || $3!="timed10" || $4 !~ ("^" policy "-" allowed "$") {exit 1}
         NR%2==0 {first=$4}
         NR%2==1 && first==$4 {exit 1}
         policy=="handoff8" && NR%2==1 {
             if (first ~ /^handoff8-2176probe-(front|crest|clock|timer|bend|fast)/ || $4 ~ /^handoff8-2176probe-(front|crest|clock|timer|bend|fast)/) {
                 pair=first
                 other=$4
                 sub(/[0-9]+$/, "", pair)
                 sub(/[0-9]+$/, "", other)
                 if (pair!=other) exit 1
             } else if (first ~ /^handoff8-2176probe-phase[012]$/ || $4 ~ /^handoff8-2176probe-phase[012]$/) {
                 if (first !~ /^handoff8-2176probe-phase[012]$/ || $4 !~ /^handoff8-2176probe-phase[012]$/) exit 1
                 pair=(first < $4 ? first "+" $4 : $4 "+" first)
             } else if (first ~ /^handoff8-2176probe-(fifo|pick|small)$/ || $4 ~ /^handoff8-2176probe-(fifo|pick|small)$/) {
                 if (first!="handoff8-2176probe-fifo" && $4!="handoff8-2176probe-fifo") exit 1
                 pair=(first=="handoff8-2176probe-fifo" ? $4 : first)
                 if (pair !~ /^handoff8-2176probe-(pick|small)$/) exit 1
             } else if (first ~ /^handoff8-2176probe(64|-w10)$/ || $4 ~ /^handoff8-2176probe(64|-w10)$/) {
                 if (first!="handoff8-2176probe" && $4!="handoff8-2176probe") exit 1
                 pair=(first=="handoff8-2176probe" ? $4 : first)
             } else if (first=="handoff8-2176probe" || $4=="handoff8-2176probe") {
                 control=(first=="handoff8-2176probe" ? $4 : first)
                 if (control!="handoff8-2176" && control!="handoff8-2240ref") exit 1
                 pair=control "+probe"
             } else {
                 pair=(first=="handoff8-2176" ? $4 : first)
                 if (first!="handoff8-2176" && $4!="handoff8-2176") exit 1
             }
             if (ref && ref!=pair) exit 1
             ref=pair
         }
         policy=="gap8" && value!=1250 {if (seen && value!=alt) exit 1; seen=1; alt=value}
         policy=="smooth8" && value!=0 {if (step && value!=step) exit 1; step=value}
         {print (policy=="handoff8" ? target : value)} END {if (NR<3 || NR%2!=1) exit 1}' "$trials" >"guest/test/$policy"
    if [[ $policy == wide10 || $policy == batch8 || $policy == launch || $policy == rounds || $policy == rttdip || $policy == openup || $policy == earlyup || $policy == buffer20 || $policy == rampback || $policy == softdown || $policy == fdwarm || $policy == even8 || $policy == smooth8 || $policy == gap8 || $policy == handoff8 || $policy == sackus || $policy == sacknr ]]; then
        awk '{print (NR==1 ? "-" : "0")}' "$trials" >guest/test/stamp8
    fi
    awk '{print (NR==1 ? "-" : "1")}' "$trials" >guest/test/coast8
    if [[ $policy == handoff8 ]]; then
        awk '{print (NR==1 ? "-" : $4=="handoff8-2240ref" ? "1250" : "1000")}' "$trials" >guest/test/gap8
    fi
    if [[ $policy == even8 || $policy == smooth8 || $policy == gap8 || $policy == handoff8 ]]; then cp guest/test/coast8 guest/test/fdwarm; fi
    if [[ $policy != delay8 ]]; then cp guest/test/coast8 guest/test/delay8; fi
    if [[ $policy == openup || $policy == earlyup || $policy == buffer20 || $policy == rampback || $policy == softdown || $policy == fdwarm || $policy == even8 || $policy == smooth8 || $policy == gap8 || $policy == handoff8 || $policy == sacknr ]]; then cp guest/test/coast8 guest/test/rttdip; fi
    cp guest/test/coast8 guest/test/margin
    cp guest/test/margin guest/test/burst8
    # Descriptor warmup, the UP guard and BBR margin stay at 1 in both arms.
    if [[ $policy == handoff8 ]] && grep -Eq ' handoff8-2176probe(64|-w10|-fifo|-pick|-small|-phase[012]|-(front|clock)(500|1000)|-crest(750|1000|iw10|iw14|(gro|rps|list|v[46]iw|total|least|wide|quarter|eighth|short|long)[01])|-(timer|bend|fast)[01])?$' "$trials"; then
        awk '{print (NR==1 ? "-" : $4 ~ /^handoff8-2176probe(64|-w10|-fifo|-pick|-small|-phase[012]|-(front|clock)(500|1000)|-crest(750|1000|iw10|iw14|(gro|rps|list|v[46]iw|total|least|wide|quarter|eighth|short|long)[01])|-(timer|bend|fast)[01])?$/ ? "8" : "1")}' "$trials" >guest/test/coast8
        if grep -q ' handoff8-2176probe64$' "$trials"; then
            awk '{print (NR==1 ? "-" : $4=="handoff8-2176probe64" ? "64" : "0")}' "$trials" >guest/test/smooth8
        elif grep -Eq ' handoff8-2176probe-(front|crest|clock|timer|bend|fast)' "$trials"; then
            test "${RELAY_CLIENT_START:-0}" = 1
            awk '{print (NR==1 ? "-" : "10")}' "$trials" >guest/test/wide10
            awk '{print (NR==1 ? "-" : "2")}' "$trials" >guest/test/pick8
            if grep -Eq ' handoff8-2176probe-crest(gro|rps|list|v[46]iw|total|least|wide|quarter|eighth|short|long)' "$trials"; then
                awk '{print (NR==1 ? "-" : "1000")}' "$trials" >guest/test/front8
                if grep -Eq ' handoff8-2176probe-crest(wide|quarter|eighth|short|long)' "$trials"; then
                    awk '{print (NR==1 ? "-" : "0")}' "$trials" >guest/test/crestgro
                    if grep -Eq ' handoff8-2176probe-crest(short|long)' "$trials"; then
                        awk '{print (NR==1 ? "-" : "10")}' "$trials" >guest/test/paceshift
                        awk '{print (NR==1 ? "-" : $4 ~ /0$/ ? "0" : $4 ~ /short1$/ ? "2" : "16")}' "$trials" >guest/test/pacestart
                    else
                        awk '{print (NR==1 ? "-" : $4 ~ /0$/ ? "10" : $4 ~ /wide1$/ ? "9" : $4 ~ /quarter1$/ ? "12" : "13")}' "$trials" >guest/test/paceshift
                    fi
                elif grep -Eq ' handoff8-2176probe-crest(total|least)' "$trials"; then
                    awk '{print (NR==1 ? "-" : "0")}' "$trials" >guest/test/crestgro
                    awk '{print (NR==1 ? "-" : $4 ~ /0$/ ? "0" : $4 ~ /total1$/ ? "1" : "2")}' "$trials" >guest/test/windowlead
                elif grep -Eq ' handoff8-2176probe-crestv[46]iw' "$trials"; then
                    awk '{print (NR==1 ? "-" : "0")}' "$trials" >guest/test/crestgro
                    awk '{print (NR==1 ? "-" : $4 ~ /iw0$/ ? "0" : $4 ~ /v4iw1$/ ? "4" : "6")}' "$trials" >guest/test/crestsplit
                elif grep -q ' handoff8-2176probe-crestlist' "$trials"; then
                    awk '{print (NR==1 ? "-" : "0")}' "$trials" >guest/test/crestgro
                    awk '{print (NR==1 ? "-" : substr($4,length($4))=="1" ? "on" : "off")}' "$trials" >guest/test/crestlist
                elif grep -q ' handoff8-2176probe-crestrps' "$trials"; then
                    awk '{print (NR==1 ? "-" : "0")}' "$trials" >guest/test/crestgro
                    awk '{print (NR==1 ? "-" : substr($4,length($4))=="1" ? "ff" : "0")}' "$trials" >guest/test/crestrps
                else
                    awk '{print (NR==1 ? "-" : substr($4,length($4)))}' "$trials" >guest/test/crestgro
                fi
            elif grep -q ' handoff8-2176probe-crestiw' "$trials"; then
                awk '{print (NR==1 ? "-" : "1000")}' "$trials" >guest/test/front8
                awk '{sub(/^handoff8-2176probe-crestiw/,"",$4); print (NR==1 ? "-" : $4)}' "$trials" >guest/test/crestiw
            elif grep -q ' handoff8-2176probe-fast' "$trials"; then
                awk '{print (NR==1 ? "-" : $4=="handoff8-2176probe-fast1" ? "500" : "1000")}' "$trials" >guest/test/front8
                awk '{print (NR==1 ? "-" : $4=="handoff8-2176probe-fast1" ? "2" : "0")}' "$trials" >guest/test/bend8
            elif grep -q ' handoff8-2176probe-bend' "$trials"; then
                awk '{print (NR==1 ? "-" : substr($4,length($4)))}' "$trials" >guest/test/bend8
            elif grep -q ' handoff8-2176probe-timer' "$trials"; then
                awk '{print (NR==1 ? "-" : "1000")}' "$trials" >guest/test/front8
                awk '{print (NR==1 ? "-" : substr($4,length($4)))}' "$trials" >guest/test/clock8
                touch guest/test/fixed8
            else
                awk '{sub(/^handoff8-2176probe-(front|crest|clock)/,"",$4); print (NR==1 ? "-" : $4)}' "$trials" >guest/test/front8
                if grep -q ' handoff8-2176probe-clock' "$trials"; then
                    awk '{print (NR==1 ? "-" : $4=="handoff8-2176probe-clock500" ? "1" : "0")}' "$trials" >guest/test/clock8
                fi
            fi
        elif grep -Eq ' handoff8-2176probe-phase[12]$' "$trials"; then
            awk '{print (NR==1 ? "-" : "10")}' "$trials" >guest/test/wide10
            awk '{print (NR==1 ? "-" : "2")}' "$trials" >guest/test/pick8
            awk '{print (NR==1 ? "-" : substr($4,length($4)) * 1000)}' "$trials" >guest/test/phase8
        elif grep -q ' handoff8-2176probe-fifo$' "$trials"; then
            awk '{print (NR==1 ? "-" : "10")}' "$trials" >guest/test/wide10
            awk '{print (NR==1 ? "-" : $4=="handoff8-2176probe-fifo" ? "0" : $4=="handoff8-2176probe-pick" ? "1" : "2")}' "$trials" >guest/test/pick8
        elif grep -q ' handoff8-2176probe-w10$' "$trials"; then
            awk '{print (NR==1 ? "-" : $4=="handoff8-2176probe-w10" ? "10" : "6")}' "$trials" >guest/test/wide10
        fi
    fi
    awk '{print $1}' "$trials" >guest/test/wire
elif grep -q ' burst8-' "$trials"; then
    awk 'NR==1 {if ($0!="base down 1") exit 1; print "-"; next}
         NF!=4 || $1!="group3840bothfq2432pendingrfstick2s2240r256w6p32c9250d64a2v2u2048eq0l15ts1fine" ||
         $2!="both" || $3!="timed10" || $4 !~ /^burst8-[12]$/ {exit 1}
         NR%2==0 {first=$4}
         NR%2==1 && first==$4 {exit 1}
         {print substr($4,8)} END {if (NR<3 || NR%2!=1) exit 1}' "$trials" >guest/test/margin
    awk '{print (NR==1 ? "-" : "1")}' "$trials" >guest/test/coast8
    cp guest/test/margin guest/test/burst8
    awk '{print $1}' "$trials" >guest/test/wire
elif grep -q ' cpuset8-' "$trials"; then
    awk 'NR==1 {if ($0!="base down 1") exit 1; print "-"; next}
         NF!=4 || $1!="group3840bothfq2432pendingrfstick2s2240r256w6p32c9250d64a2v2u2048eq0l15ts1fine" ||
         $2!="both" || $3!="timed10" || $4 !~ /^cpuset8-(255|192)$/ {exit 1}
         NR%2==0 {first=$4}
         NR%2==1 && first==$4 {exit 1}
         {print substr($4,9)} END {if (NR<3 || NR%2!=1) exit 1}' "$trials" >guest/test/cpuset8
    awk '{print (NR==1 ? "-" : "1")}' "$trials" >guest/test/coast8
    cp guest/test/coast8 guest/test/margin
    awk '{print $1}' "$trials" >guest/test/wire
elif grep -q 'surge8' "$trials"; then
    awk 'NR==1 {if ($0!="base down 1") exit 1; print "-"; next}
         NF!=4 || $1 !~ /^group3840bothfq2432pendingrfstick2s2240r256w(6|10)p32c9250d64a2v2u2048eq0l15ts1fine$/ ||
         $2!="both" || $3!="timed10" || $4!="surge8" {exit 1}
         NR%2==0 {first=$1}
         NR%2==1 && first==$1 {exit 1}
         {print "1"} END {if (NR<3 || NR%2!=1) exit 1}' "$trials" >guest/test/coast8
    cp guest/test/coast8 guest/test/margin
    awk '{print $1}' "$trials" >guest/test/wire
elif grep -Eq 'stretch|damp8|dampstart|coast8|minflow' "$trials"; then
    policy=stretch
    if grep -q 'damp8' "$trials"; then policy=damp8; fi
    if grep -q 'dampstart' "$trials"; then policy=dampstart; fi
    if grep -q 'coast8' "$trials"; then policy=coast8; fi
    if grep -q 'minflow' "$trials"; then policy=minflow; fi
    awk -v policy="$policy" 'NR==1 {if ($0!="base down 1") exit 1; print "-"; next}
         NF!=4 || $1!="group3840bothfq2432pendingrfstick2s2240r256w6p32c9250d64a2v2u2048eq0l15ts1fine" ||
         $2!="both" || $3!="timed10" ||
         (policy=="stretch" && $4 !~ /^stretch(3200|4096)$/) ||
         (policy=="coast8" && $4 !~ /^coast8[01234567]$/) ||
         (policy=="minflow" && $4 !~ /^minflow(0|64)$/) ||
         (policy ~ /^damp/ && $4 !~ ("^" policy "(0|2048)$")) {exit 1}
         policy=="coast8" && $4!="coast81" {
             if (other && other!=$4) exit 1
             other=$4
         }
         (policy=="coast8" || policy=="minflow") && NR%2==0 {first=$4}
         (policy=="coast8" || policy=="minflow") && NR%2==1 && first==$4 {exit 1}
         {print substr($4,length(policy)+1)}
         END {if (NR<2 || ((policy=="minflow" || policy=="coast8") && (NR<3 || NR%2!=1))) exit 1}' "$trials" >"guest/test/$policy"
    awk '{print (NR==1 ? "-" : "1")}' "$trials" >guest/test/margin
    if [[ $policy == minflow ]]; then cp guest/test/margin guest/test/coast8; fi
    awk '{print $1}' "$trials" >guest/test/wire
elif grep -q 'probeup' "$trials"; then
    awk 'NR==1 {if ($0!="base down 1") exit 1; print "-"; next}
         NF!=4 || $1!="group3840bothfq2432pendingrfstick2s2240r256w6p32c9250d64a2v2u2048eq0l15ts1fine" ||
         $2 !~ /^(both|down8|up)$/ || $3!="timed10" || $4 !~ /^probeup(288|320)$/ {exit 1}
         {print substr($4,8)} END {if (NR<2) exit 1}' "$trials" >guest/test/probeup
    awk '{print (NR==1 ? "-" : "1")}' "$trials" >guest/test/margin
    awk '{print $1}' "$trials" >guest/test/wire
elif grep -q ' down-step-' "$trials"; then
    awk 'NR==1 {if ($0!="base down 1") exit 1; print "-"; next}
         NF!=4 || $4 !~ /^down-step-(64|32)$/ || $2!="down8" || $3!="timed10" ||
         $1!=("group3840bothfq2432pendingrfstick2s2240r256w10p32c9250d" substr($4,11) "a2v2u2048eq0l15ts0fine") {exit 1}
         NR%2==0 {first=$4}
         NR%2==1 && first==$4 {exit 1}
         {print substr($4,11)} END {if (NR<3 || NR%2!=1) exit 1}' "$trials" >guest/test/down_step
    awk '{print (NR==1 ? "-" : "0")}' "$trials" >guest/test/down_ts
    awk '{print (NR==1 ? "-" : "1")}' "$trials" >guest/test/margin
    awk '{print $1}' "$trials" >guest/test/wire
elif grep -q ' down-gap-' "$trials"; then
    awk 'NR==1 {if ($0!="base down 1") exit 1; print "-"; next}
         NF!=4 || $4 !~ /^down-gap-(625|1250|1875)$/ || $2!="down8" || $3!="timed10" ||
         $1!="group3840bothfq2432pendingrfstick2s2240r256w10p32c9250d64a2v2u2048eq0l15ts0fine" {exit 1}
         NR%2==0 {first=$4}
         NR%2==1 && (first=="down-gap-1250")==($4=="down-gap-1250") {exit 1}
         $4!="down-gap-1250" {if (other && $4!=other) exit 1; other=$4}
         {print substr($4,10)} END {if (NR<3 || NR%2!=1) exit 1}' "$trials" >guest/test/down_gap
    awk '{print (NR==1 ? "-" : "0")}' "$trials" >guest/test/down_ts
    awk '{print (NR==1 ? "-" : "1")}' "$trials" >guest/test/margin
    awk '{print $1}' "$trials" >guest/test/wire
elif grep -q ' down-ts-' "$trials"; then
    awk 'NR==1 {if ($0!="base down 1") exit 1; print "-"; next}
         NF!=4 || $4 !~ /^down-ts-[01]$/ || $2!="down8" || $3!="timed10" ||
         $1!=("group3840bothfq2432pendingrfstick2s2240r256w10p32c9250d64a2v2u2048eq0l15ts" substr($4,9) "fine") {exit 1}
         NR%2==0 {first=$4}
         NR%2==1 && first==$4 {exit 1}
         {print substr($4,9)} END {if (NR<3 || NR%2!=1) exit 1}' "$trials" >guest/test/down_ts
    awk '{print (NR==1 ? "-" : "1")}' "$trials" >guest/test/margin
    awk '{print $1}' "$trials" >guest/test/wire
elif grep -q 'wire' "$trials"; then
    awk 'NR==1 {if ($0!="base down 1") exit 1; print "-"; next}
         NF!=4 || $1 !~ /^group3840bothfq2432pendingrfstick2s2240r256w(6|10)p32c(9100|9250)d64a2v2u2048eq0l15ts1fine$/ ||
         ($1 ~ /c9100d/ && ($2!="both" || $4!="wire1")) ||
         $2 !~ /^(both|down8)$/ || $3!="timed10" || $4 !~ /^wire[12]$/ ||
         ($2=="down8" ? $4!="wire1" : $1 ~ /w10p32/) {exit 1}
         {print substr($4,5)} END {if (NR<2) exit 1}' "$trials" >guest/test/margin
    awk '{print $1}' "$trials" >guest/test/wire
elif grep -q 'margin' "$trials"; then
    awk 'NR==1 {if ($0!="base down 1") exit 1; print "-"; next}
         NF!=4 || $1!="group3840bothfq2432pendingrfstick2s2240r256w6p32c9250d64a2v2u2048eq0l15ts1fine" ||
         $2 !~ /^(both|down8|up)$/ || $3!="timed10" || $4 !~ /^margin[012]$/ {exit 1}
         {print substr($4,7)} END {if (NR<2) exit 1}' "$trials" >guest/test/margin
elif grep -q 'ackgap' "$trials"; then
    awk 'NR==1 {if ($0!="base down 1") exit 1; print "-"; next}
         NF!=4 || $1 !~ /^group3840bothfq2432pendingrfstick2s2240r256w(6|10)p32c9250d64a2v2u2048eq0l15ts1fine$/ ||
         ($1 ~ /w10p32/ && ($2!="down8" || $4=="ackgap40")) ||
         $2 !~ /^(both|down8|up)$/ || $3!="timed10" || $4 !~ /^ackgap(0|20|40)$/ {exit 1}
         {print substr($4,7),$1} END {if (NR<2) exit 1}' "$trials" >guest/test/ackgap
elif grep -q 'w10p32c9250d64a2v2u2048eq0' "$trials"; then
    awk 'NR==1 {if ($0!="base down 1") exit 1; next}
         NF!=3 || $1 !~ /^group3840bothfq2432pendingrfstick2s2240r256w(6|10)p32c9250d64a2v2u2048eq0l15ts1fine$/ ||
         $2!="down8" || $3!="timed10" {exit 1}' "$trials"
    awk '{print $1}' "$trials" >guest/test/downstart
fi
if [[ -f guest/test/ackgap || -f guest/test/downstart || -f guest/test/margin ]]; then
    # Normalize the relay mode name. /test/wire retains the router options.
    awk '{sub(/w10p32/,"w6p32",$1); sub(/c9100d/,"c9250d",$1);
          if ($4 ~ /^handoff8-2176(probe(64|-w10|-fifo|-pick|-small|-phase[012]|-(front|clock)(500|1000)|-crest(750|1000|iw10|iw14|(gro|rps|list|v[46]iw|total|least|wide|quarter|eighth|short|long)[01])|-(timer|bend|fast)[01])?)?$/) sub(/s2176r/,"s2240r",$1)
          if ($4 ~ /^down-step-/) sub(/d32a2/,"d64a2",$1)
          if ($4=="stamp8-0" || $4=="down-ts-0" || $4 ~ /^(wide10|batch8|launch|rounds|rttdip|openup|earlyup|buffer20|rampback|softdown|fdwarm|even8|smooth8|gap8|handoff8|sacknr|sackus|down-gap|down-step)-/) sub(/l15ts0fine$/,"l15ts1fine",$1)
          print $1,$2,$3}' "$trials" >"$work/relay.trials"
    trials="$work/relay.trials"
fi
awk 'NF!=3 ||
    ($1 ~ /c9250d64a/ && ($3 != "timed10" || ($2 == "up" && $1 !~ /l15ts1fine$/))) ||
    ($1 !~ /^(base|basepc|fq|small|smallfq|lowat|rmem|buffers|wan|rx4|peerbbr|single(16|96|ack|bdp[36]|peak9[05]|auto(4|8|16|32)|step(0|512|1536))?(peer)?|start500|start1250|start2000|fqwan1250|rx[34]start1250)$/ &&
     $1 !~ /^ramp(1024|1536|2048|3072|4096|6144)x(180|600)$/ && $1 !~ /^ack(quick|nodefer|both)$/ &&
     $1 !~ /^group3840bothfq2432pendingrfstick2s2240r256w6p32c9250d64a([012]l(15|20)|2v([012345]l(15|18|20)|2u(0e?|2048(e(q[0123])?)?|3840)l15))ts1fine$/ &&
     $1 !~ /^group(3200|3840(wan|lan|cubic|both(cubic|low|fq|fqlow|fq2304|fq2432(s(16|32|64)|lan|map|dual|(map|watch|lift|mild|auto|edge|room|keep|wide|plain|wait|audit|quiet|sendcubic|lead120|direct|over(30|60)|reserve|batch(8|16|32)|flight(4|20|40)|rise(64|128|256)|each(64|256)|rank(1024|1280|1792)|boost7?|prompt|flush|promptflush|unmerged|first(4|6|dual2?)|credit(16|32|64)|soft32|early(32|128)|pending(16|64|256|1024|auto|hold|3x9|9x3|pace(0|8|16)|rfs(off|wan|lan|both|split|swap|go[248]|cpu[123]|ofo[012]|gain(277|200|150)|tick(1s2240r256w6p32c9250|2(iw(10|40|80)|rw10|s(2240(tx(0|24|32)|r(32|128|256(w(6(p(28|32(c(9000|9100|9250ts[01]|9250d(0|64|96)ts1|9250(g[013]|m((0|1(j[01]|j1i[012])?)p?|1j1t[01])|b[012]|r(0|32|64|0i(640|896)))?))?|36))?|8|10))?))?|2336|2432))?|5|10)|buf(0|256)|bdp(0|3|12)|front[01]|step(24|40)|copy(0|16|64|2x(0|64))))|gap(875|1600|1875|mix))?fine)?|fq2560|bulk|fqbulk|fqprio)?)?)$/) ||
    $2 !~ /^(up|down|down8|both|solo4|solo6)$/ ||
    ($1 ~ /^group3840bothfq2432pendingrfs(front|step|bdp)/ && $2 !~ /^(both|down8)$/) ||
    ($1=="basepc" && ($2 !~ /^(both|down8|up)$/ || $3 !~ /^(timed|timed10)$/)) ||
    ($1 ~ /^single/ && ($2 !~ /^solo[46]$/ || $3!="timed10")) ||
    ($1 ~ /^ramp/ && ($2=="down8" || $3 !~ /^(timed|timed10)$/)) ||
    ($1 ~ /^group/ && $3 !~ /^(timed|timed10)$/) ||
    ($1 ~ /^group3840bothfq2432(keep|wide|plain|wait|audit|quiet|sendcubic|lead120|reserve|batch(8|16|32)|flight(4|20|40)|rise(64|128|256)|each(64|256)|rank(1024|1280|1792)|boost7?|prompt|flush|promptflush|unmerged|first(4|6|dual2?)|credit(16|32|64)|soft32|early(32|128)|pending(3x9|9x3)|gap(875|1600|1875|mix))fine$/ && $2 !~ /^(both|down8)$/) ||
    ($1 ~ /^group3840bothfq2432(s|watch|lift|mild|auto|edge|room|keep|wide|direct|over(30|60)|pending(16|64|256|1024|auto|hold|3x9|9x3|pace(0|8|16)|rfs(off|wan|lan|both|split|swap|go[248]|cpu[123]|ofo[012]|gain(277|200|150)|tick(1s2240r256w6p32c9250|2(iw(10|40|80)|rw10|s(2240(tx(0|24|32)|r(32|128|256(w(6(p(28|32(c(9000|9100|9250ts[01]|9250d(0|64|96|64a([012]l(15|20)|2v([012345]l(15|18|20)|2u(0e?|2048(e(q[0123])?)?|3840)l15)))ts1|9250(g[013]|m((0|1(j[01]|j1i[012])?)p?|1j1t[01])|b[012]|r(0|32|64|0i(640|896)))?))?|36))?|8|10))?))?|2336|2432))?|5|10)|buf(0|256)|bdp(0|3|12)|front[01]|step(24|40)|copy(0|16|64|2x(0|64)))))/ && $2 !~ /^(both|down8|up)$/) ||
    ($3 !~ /^(timed|timed10)$/ && ($3 !~ /^[0-9]+$/ || $3 < 1 || $3 > 512)) {exit 1}
    {print $1,$2,$3} END{if(NR<1 || NR>64)exit 1}' "$trials" >guest/test/trials
if grep -q '^basepc ' guest/test/trials; then
    grep -q '^group3840bothfq2432pendingrfsofo2fine ' guest/test/trials
    awk 'NR==1 {if ($0!="base down 1") exit 1; next}
        $1!="basepc" && $1!="group3840bothfq2432pendingrfsofo2fine" {exit 1}' guest/test/trials
fi
if grep -Eq "^group3840bothfq2432(${adaptive_modes})fine " guest/test/trials; then
    test -f "$guest_test" || { echo "lift trials require the Go test binary" >&2; exit 2; }
    cp "$guest_test" guest/test/lift-test
    chmod +x guest/test/lift-test
fi
n=$(wc -l <guest/test/trials)
steering=0
if grep -Eq "^group3840(wan|lan|cubic|both(cubic|low|fq|fqlow|fq2304|fq2432(s(16|32|64)|lan|map|dual|(map|${adaptive_modes})?fine)?|fq2560|bulk|fqbulk|fqprio)?) " guest/test/trials; then
    steering=1
    test "${RELAY_HOST_CPU:-0}" != 1 || { echo "RPS trials require the 8 CPU profile" >&2; exit 2; }
fi
extra=
if [[ ${RELAY_MORE_MEMORY:-0} == 1 ]]; then extra=relay-more-memory; fi
case ${RELAY_ISP_MBIT:-8200} in
    8200) ;;
    10000) extra="$extra relay-10g" ;;
    *) echo "RELAY_ISP_MBIT must be 8200 or 10000" >&2; exit 2 ;;
esac
(cd guest && find . -print0 | cpio --null --quiet -o -H newc --owner=0:0 | gzip -1 >../initramfs.gz)
cpu=(-accel kvm -accel tcg -smp 8)
if [[ ${RELAY_HOST_CPU:-0} == 1 ]]; then
    cpu=(-accel kvm -cpu host -smp 12)
    echo "CPU_PROFILE host-12"
fi
timeout "$((60+n*36))" qemu-system-x86_64 "${cpu[@]}" -m 9216 \
    -nodefaults -nographic -serial stdio -monitor none -nic none -no-reboot \
    -kernel "$kernel" -initrd initramfs.gz \
    -append "console=ttyS0 rdinit=/init quiet panic=1 relay-lab $extra" </dev/null >guest.log 2>&1 ||
    { cat guest.log; exit 1; }
tr -d '\r' <guest.log
grep -q '^RELAY-PASS' guest.log
read -r endpoints timed downloads < <(awk '{
    count = ($2=="solo4" || $2=="solo6") ? 2 : ($2=="down8" ? 16 : 32)
    total += count
    if ($2!="up") senders += ($2=="both" ? 8 : count/2)
    if ($3=="timed" || $3=="timed10") windows += count
} END {print total, windows+0, senders+0}' guest/test/trials)
test "$(grep -c '^FLOW ' guest.log)" = "$endpoints"
if [[ ${RELAY_CLIENT_START:-0} == 1 ]]; then
    test "$(grep -c '^CLIENT_RX ' guest.log)" = "$(((n - 1) * 8))"
fi
test "$(grep -c '^ENDPOINT_CC ' guest.log)" = "$endpoints"
read -r stamp_rounds stamp_peers < <(awk '/c9250(ts[01]|d(0|64|96|64a([012]l(15|20)|2v([012345]l(15|18|20)|2u(0e?|2048(e(q[0123])?)?|3840)l15)))ts1)fine / {n++; p+=($2=="down8" ? 16 : 32)}
    END {print n+0,p+0}' guest/test/trials)
test "$(grep -c '^STAMP_SETTING ' guest.log)" = "$stamp_rounds"
test "$(grep -c '^STAMP_RESTORED ' guest.log)" = "$stamp_rounds"
test "$(grep -c '^STAMP_PEER ' guest.log)" = "$stamp_peers"
flight_trials=$(grep -Ec 'c9250d64a([012]l(15|20)|2v([012345]l(15|18|20)|2u(0e?|2048(e(q[0123])?)?|3840)l15))ts1fine ' guest/test/trials || true)
rebound_trials=$(grep -Ec 'c9250d64a2v([012345]l(15|18|20)|2u(0e?|2048(e(q[0123])?)?|3840)l15)ts1fine ' guest/test/trials || true)
inlet_trials=$(grep -Ec 'c9250d64a2v2u(0e?|2048(e(q[0123])?)?|3840)l15ts1fine ' guest/test/trials || true)
if [[ -f guest/test/active8 ]]; then
    test "$(grep -c '^ACTIVE8 ' guest.log)" = "$((n - 1))"
    if grep -qx 5 guest/test/active8; then
        test "$(grep -c '^FAMILY_DIAL ' guest.log)" = "$(((n - 1) * 16))"
        if [[ ${RELAY_FAMILY_RX:-0} == 1 ]]; then
            test "$(grep -c '^FAMILY_RX ' guest.log)" = "$(((n - 1) * 16))"
        fi
    fi
    if [[ -f guest/test/share8 ]]; then
        test "$(grep -c '^SHARE_LOAD ' guest.log)" = "$((n - 1))"
        test "$(grep -c '^SHARE_PACE ' guest.log)" = "$(awk 'NR>1 {sum+=$1} END {print sum+0}' guest/test/share8)"
    fi
    test "$(grep -c '^ACTIVE_LOAD ' guest.log)" = "$((n - 1))"
    test "$(grep -c '^ACTIVE_RX ' guest.log)" = "$(grep -c '^LIFT ' guest.log)"
    test "$(grep -c '^ACTIVE_PHASE ' guest.log)" = "$(((n - 1) * 8))"
    test "$(grep -c '^ACTIVE_PAUSE ' guest.log)" = "$(awk 'NR>1 {sum+=$1} END {print sum+0}' guest/test/quiet8)"
fi
if [[ -f guest/test/minflow ]]; then
    test "$(grep -c '^MINFLOW ' guest.log)" = "$((n - 1))"
fi
if [[ -f guest/test/cpuset8 ]]; then
    test "$(grep -c '^CPUSET8 ' guest.log)" = "$((n - 1))"
    test "$(grep -c '^CPUSET_SAMPLE ' guest.log)" = "$((4*(n - 1)))"
fi
if [[ -f guest/test/coast8 ]]; then
    test "$(grep -c '^COAST8 ' guest.log)" = "$((n - 1))"
    if [[ -f guest/test/batch8 ]]; then
        test "$(grep -c '^BATCH8 ' guest.log)" = "$((n - 1))"
    fi
    if [[ -f guest/test/burst8 ]]; then
        test "$(grep -c '^BURST8 ' guest.log)" = "$((n - 1))"
        test "$(grep -c '^BURST_LINK ' guest.log)" = "$((2 * 1881 * (n - 1)))"
        if [[ -f guest/test/paceshift ]]; then
            test "$(grep -c '^PACE_SHIFT ' guest.log)" = "$((3 * (n - 1)))"
        fi
        if [[ -f guest/test/windowlead ]]; then
            test "$(grep -c '^WINDOW_LEAD ' guest.log)" = "$((n - 1))"
        fi
        if [[ -f guest/test/crestsplit ]]; then
            test "$(grep -c '^WAN_IW ' guest.log)" = "$((n - 1))"
        fi
        if [[ -f guest/test/crestlist ]]; then
            test "$(grep -c '^WAN_LIST ' guest.log)" = "$((n - 1))"
        fi
        if [[ -f guest/test/crestrps ]]; then
            test "$(grep -c '^WAN_RPS_END ' guest.log)" = "$((n - 1))"
        fi
        if [[ -f guest/test/crestgro ]]; then
            test "$(grep -c '^WAN_GRO ' guest.log)" = "$((2 * (n - 1)))"
            test "$(grep -c '^GRO_FLOW ' guest.log)" = "$((8 * 8 * (n - 1)))"
        fi
        if grep -q ' handoff8-2176probe-crest' "$trials"; then
            test "$(grep -c '^CREST_LINK ' guest.log)" = "$((2 * 151 * (n - 1)))"
        fi
    fi
    if [[ -f guest/test/burst8 ]] || grep -qx 7 guest/test/coast8; then
        test "$(grep -c '^CROSS_LINK ' guest.log)" = "$((47 * (n - 1)))"
        test "$(grep -c '^CROSS_TICK ' guest.log)" = "$((n - 1 + $(grep -c '^LIFT ' guest.log)))"
    fi
fi
if [[ -f guest/test/dampstart ]]; then
    test "$(grep -c '^DAMPSTART ' guest.log)" = "$((n - 1))"
fi
if [[ -f guest/test/damp8 ]]; then
    test "$(grep -c '^DAMP8 ' guest.log)" = "$((n - 1))"
fi
if [[ -f guest/test/stretch ]]; then
    test "$(grep -c '^STRETCH ' guest.log)" = "$((n - 1))"
fi
if [[ -f guest/test/queue8 ]]; then
    test "$(grep -c '^QUEUE8 ' guest.log)" = "$(((n - 1) * 3))"
fi
if [[ -f guest/test/launch ]]; then
    test "$(grep -c '^LAUNCH ' guest.log)" = "$(((n - 1) * 3))"
fi
if [[ -f guest/test/down_gap ]]; then
    test "$(grep -c '^DOWN_GAP ' guest.log)" = "$((n - 1))"
fi
if [[ -f guest/test/sacknr ]]; then
    test "$(grep -c '^SACK_LIMIT ' guest.log)" = "$(((n - 1) * 3))"
fi
if [[ -f guest/test/buffer20 ]]; then
    test "$(grep -c '^BUFFER20 ' guest.log)" = "$(((n - 1) * 3))"
fi
if [[ -f guest/test/rampback ]]; then
    test "$(grep -c '^RAMPBACK ' guest.log)" = "$(((n - 1) * 3))"
fi
if [[ -f guest/test/gap8 ]]; then
    test "$(grep -c '^GAP8 ' guest.log)" = "$((n - 1))"
fi
if [[ -f guest/test/bend8 ]]; then
    test "$(grep -c '^BEND8 ' guest.log)" = "$((n - 1))"
fi
if [[ -f guest/test/phase8 ]]; then
    test "$(grep -c '^PHASE8 ' guest.log)" = "$((n - 1))"
fi
if [[ -f guest/test/pick8 ]]; then
    test "$(grep -c '^PICK8 ' guest.log)" = "$((16 * (n - 1)))"
fi
if [[ -f guest/test/smooth8 ]]; then
    test "$(grep -c '^SMOOTH8 ' guest.log)" = "$((n - 1))"
fi
if [[ -f guest/test/even8 ]]; then
    test "$(grep -c '^EVEN8 ' guest.log)" = "$((n - 1))"
fi
if [[ -f guest/test/fdwarm ]]; then
    test "$(grep -c '^FD_TABLE ' guest.log)" = "$((n - 1))"
    test "$(grep -c '^FDWARM ' guest.log)" = "$((n - 1))"
fi
if [[ -f guest/test/softdown ]]; then
    test "$(grep -c '^SOFTDOWN ' guest.log)" = "$(((n - 1) * 3))"
fi
if [[ -f guest/test/sacknr || -f guest/test/buffer20 || -f guest/test/rampback || -f guest/test/softdown || -f guest/test/fdwarm ]]; then
    test "$(grep -c '^RECOVERY ' guest.log)" = "$(((n - 1) * 8 * 377))"
fi
if [[ -f guest/test/sackus ]]; then
    test "$(grep -c '^SACK_TIMER ' guest.log)" = "$(((n - 1) * 3))"
fi
if [[ -f guest/test/rounds ]]; then
    test "$(grep -c '^ROUNDS ' guest.log)" = "$(((n - 1) * 3))"
fi
if [[ -f guest/test/openup ]]; then
    test "$(grep -c '^OPENUP ' guest.log)" = "$((n - 1))"
fi
if [[ -f guest/test/rttdip ]]; then
    test "$(grep -c '^RTTDIP ' guest.log)" = "$(((n - 1) * 3))"
fi
if [[ -f guest/test/earlyup ]]; then
    test "$(grep -c '^EARLYUP ' guest.log)" = "$(((n - 1) * 3))"
fi
if [[ -f guest/test/delay8 ]]; then
    test "$(grep -c '^DELAY8 ' guest.log)" = "$(((n - 1) * 3))"
fi
if [[ -f guest/test/probeup ]]; then
    test "$(grep -c '^PROBE_UP ' guest.log)" = "$(((n - 1) * 3))"
fi
if [[ -f guest/test/wire ]]; then
    test "$(grep -c '^WIRE_TOTAL ' guest.log)" = "$n"
fi
if [[ -f guest/test/margin ]]; then
    test "$(grep -c '^WAN_MARGIN ' guest.log)" = "$(((n - 1) * 2))"
fi
if [[ -f guest/test/ackgap ]]; then
    rounds=$(($(wc -l <guest/test/ackgap) - 1))
    test "$(grep -c '^ACK_GAP ' guest.log)" = "$((rounds*2))"
    test "$(grep -c '^ACK_RESET ' guest.log)" = "$rounds"
fi
guard_trials=$(grep -Ec '2u2048eq[0123]l15ts1fine ' guest/test/trials || true)
test "$(grep -c '^GUARD8 ' guest.log)" = "$guard_trials"
test "$(grep -c '^INLET ' guest.log)" = "$inlet_trials"
test "$(grep -c '^REBOUND ' guest.log)" = "$rebound_trials"
test "$(grep -c '^FLIGHT8 ' guest.log)" = "$flight_trials"
test "$(grep -c '^FLIGHT_LINK ' guest.log)" = "$flight_trials"
test "$(grep -c '^DOWNLOAD_RATIO ' guest.log)" = "$(grep -Ec 'c9250d(0|64|96|64a([012]l(15|20)|2v([012345]l(15|18|20)|2u(0e?|2048(e(q[0123])?)?|3840)l15)))ts1fine ' guest/test/trials)"
test "$(grep -c '^ACCEPT ' guest.log)" = "$((endpoints/2))"
test "$(grep -c '^SINGLE_RAMP ' guest.log)" = "$(grep -c '^singlestep' guest/test/trials)"
single=$(grep -c '^single' guest/test/trials || true)
auto=$(grep -c '^singleauto' guest/test/trials || true)
test "$(grep -c '^SINGLE_AUTO ' guest.log)" = "$auto"
bdp=$(grep -Ec '^single(bdp|peak)' guest/test/trials || true)
test "$(grep -c '^SINGLE_BDP ' guest.log)" = "$bdp"
test "$(grep -c '^SINGLE_PATH ' guest.log)" = "$((bdp ? single : 0))"
test "$(grep -c '^SINGLE_START ' guest.log)" = "$((auto || bdp ? single : 0))"
for key in SINGLE_TX SINGLE_INFO SINGLE_RX; do
    test "$(grep -c "^$key " guest.log)" = "$single"
done
legs=0
if grep -Eq "^group3840(cubic|both(cubic|low|fq|fqlow|fq2304|fq2432(s(16|32|64)|lan|map|dual|(map|${adaptive_modes})?fine)?|fq2560|bulk|fqbulk|fqprio)) " guest/test/trials; then legs=$((endpoints/2)); fi
test "$(grep -c '^LEGS ' guest.log)" = "$legs"
if grep -Eq "^group3840bothfq(2304|2432(s(16|32|64)|lan|map|dual|(map|${adaptive_modes})?fine)?|2560) " guest/test/trials; then
    test "$(grep -c '^CLAMP ' guest.log)" = "$(grep -c '^group' guest/test/trials)"
    test "$(grep -c '^WINDOW_SAMPLE ' guest.log)" = "$downloads"
fi
if grep -Eq '^group3840bothfq2432s(16|32|64) ' guest/test/trials; then
    test "$(grep -c '^STAGE ' guest.log)" = "$(grep -Ec '^group3840bothfq2432s[0-9]+ (both|down8) ' guest/test/trials)"
fi
if grep -Eq "^group3840bothfq2432(lan|map|dual|(map|${adaptive_modes})?fine) " guest/test/trials; then
    test "$(grep -c '^PATH_QUEUE ' guest.log)" = "$((4*n))"
fi
if grep -Eq "^group3840bothfq2432(s(16|32|64)|lan|map|dual|(map|${adaptive_modes})?fine) " guest/test/trials; then
    test "$(grep -c '^EARLY ' guest.log)" = "$((timed/2))"
fi
if grep -Eq "^group3840bothfq2432(map|${adaptive_modes})?fine " guest/test/trials; then
    read -r meters receivers < <(awk '$3=="timed10" {
        n++
        rx += ($2=="solo4" || $2=="solo6") ? 1 : ($2=="down8" ? 8 : 16)
    } END {print 4*n, rx+0}' guest/test/trials)
    test "$(grep -c '^METER ' guest.log)" = "$meters"
    test "$(grep -c '^STEADY ' guest.log)" = "$receivers"
fi
if grep -Eq "^group3840bothfq2432(${adaptive_modes})fine " guest/test/trials; then
    test "$(tr -d '\r' <guest.log | grep -cx 'LIFT_TESTS PASS')" = 1
    test "$(grep -c '^LIFT_END ' guest.log)" = "$(grep -Ec "^group3840bothfq2432(${adaptive_modes})fine (both|down8) " guest/test/trials)"
fi
if grep -Eq '^group3840bothfq2432(direct|over(30|60))fine ' guest/test/trials; then
    expected=$(awk '$1=="group3840bothfq2432lead120fine" && $2=="both" {n+=8} END{print n+0}' guest/test/trials)
    test "$(grep -c '^LEAD ' guest.log)" = "$expected"
elif grep -q '^group3840bothfq2432lead120fine ' guest/test/trials; then
    test "$(grep -c '^LEAD ' guest.log)" = "$((endpoints/2-downloads))"
fi
affinity=$(grep -Ec '^group3840bothfq2432pendingrfs(off|wan|lan|both|split|swap|go[248]|cpu[123]|ofo[012]|gain(277|200|150)|tick(1s2240r256w6p32c9250|2(iw(10|40|80)|rw10|s(2240(tx(0|24|32)|r(32|128|256(w(6(p(28|32(c(9000|9100|9250ts[01]|9250d(0|64|96|64a([012]l(15|20)|2v([012345]l(15|18|20)|2u(0e?|2048(e(q[0123])?)?|3840)l15)))ts1|9250(g[013]|m((0|1(j[01]|j1i[012])?)p?|1j1t[01])|b[012]|r(0|32|64|0i(640|896)))?))?|36))?|8|10))?))?|2336|2432))?|5|10)|buf(0|256)|bdp(0|3|12)|front[01]|step(24|40)|copy(0|16|64|2x(0|64)))fine ' guest/test/trials || true)
test "$(grep -c '^RFS ' guest.log)" = "$((6*affinity))"
test "$(grep -c '^HYSTART ' guest.log)" = "$((12*affinity))"
workers=$(grep -Ec '^group3840bothfq2432pendingrfs(go[248]|cpu[123]|ofo[012]|gain(277|200|150)|tick(1s2240r256w6p32c9250|2(iw(10|40|80)|rw10|s(2240(tx(0|24|32)|r(32|128|256(w(6(p(28|32(c(9000|9100|9250ts[01]|9250d(0|64|96|64a([012]l(15|20)|2v([012345]l(15|18|20)|2u(0e?|2048(e(q[0123])?)?|3840)l15)))ts1|9250(g[013]|m((0|1(j[01]|j1i[012])?)p?|1j1t[01])|b[012]|r(0|32|64|0i(640|896)))?))?|36))?|8|10))?))?|2336|2432))?|5|10)|buf(0|256)|bdp(0|3|12)|front[01]|step(24|40)|copy(0|16|64|2x(0|64)))fine ' guest/test/trials || true)
test "$(grep -c '^WORKERS ' guest.log)" = "$workers"
cpu_samples=$(awk '/^group3840bothfq2432pendingrfs(cpu[123]|ofo[012]|gain(277|200|150)|tick(1s2240r256w6p32c9250|2(iw(10|40|80)|rw10|s(2240(tx(0|24|32)|r(32|128|256(w(6(p(28|32(c(9000|9100|9250ts[01]|9250d(0|64|96|64a([012]l(15|20)|2v([012345]l(15|18|20)|2u(0e?|2048(e(q[0123])?)?|3840)l15)))ts1|9250(g[013]|m((0|1(j[01]|j1i[012])?)p?|1j1t[01])|b[012]|r(0|32|64|0i(640|896)))?))?|36))?|8|10))?))?|2336|2432))?|5|10)|buf(0|256))fine / {n+=($3=="timed10" ? 4 : 3)}
    END {print n+0}' guest/test/trials)
test "$(grep -c '^RELAY_CPU ' guest.log)" = "$cpu_samples"
cadence=$(grep -Ec '^group3840bothfq2432pendingrfstick(1s2240r256w6p32c9250|2(iw(10|40|80)|rw10|s(2240(tx(0|24|32)|r(32|128|256(w(6(p(28|32(c(9000|9100|9250ts[01]|9250d(0|64|96|64a([012]l(15|20)|2v([012345]l(15|18|20)|2u(0e?|2048(e(q[0123])?)?|3840)l15)))ts1|9250(g[013]|m((0|1(j[01]|j1i[012])?)p?|1j1t[01])|b[012]|r(0|32|64|0i(640|896)))?))?|36))?|8|10))?))?|2336|2432))?|5|10)fine ' guest/test/trials || true)
test "$(grep -c '^CADENCE ' guest.log)" = "$cadence"
settle=$(grep -Ec '^group3840bothfq2432pendingrfstick[12]s(2240(tx(0|24|32)|r(32|128|256(w(6(p(28|32(c(9000|9100|9250ts[01]|9250d(0|64|96|64a([012]l(15|20)|2v([012345]l(15|18|20)|2u(0e?|2048(e(q[0123])?)?|3840)l15)))ts1|9250(g[013]|m((0|1(j[01]|j1i[012])?)p?|1j1t[01])|b[012]|r(0|32|64|0i(640|896)))?))?|36))?|8|10))?))?|2336|2432)fine ' guest/test/trials || true)
test "$(grep -c '^SETTLE ' guest.log)" = "$settle"
cruise=$(grep -Ec '^group3840bothfq2432pendingrfstick[12]s2240r256w6p32c(9000|9100|9250ts[01]|9250d(0|64|96|64a([012]l(15|20)|2v([012345]l(15|18|20)|2u(0e?|2048(e(q[0123])?)?|3840)l15)))ts1|9250(g[013]|m((0|1(j[01]|j1i[012])?)p?|1j1t[01])|b[012]|r(0|32|64|0i(640|896)))?)fine ' guest/test/trials || true)
test "$(grep -c '^CRUISE ' guest.log)" = "$cruise"
stagger=$(grep -Ec '^group3840bothfq2432pendingrfstick2s2240r256w6p32c9250(g[013]|m((0|1(j[01]|j1i[012])?)p?|1j1t[01])|b[012]|r(0|32|64|0i(640|896)))fine ' guest/test/trials || true)
test "$(grep -c '^STAGGER ' guest.log)" = "$stagger"
capacity=$(grep -Ec 'c9250m((0|1(j[01]|j1i[012])?)p?|1j1t[01])fine ' guest/test/trials || true)
paused=$(grep -Ec 'c9250m(0|1(j[01]|j1i[012])?)pfine ' guest/test/trials || true)
test "$(grep -c '^CAPACITY ' guest.log)" = "$capacity"
test "$(grep -c '^REJOIN ' guest.log)" = "$(grep -c 'c9250m1j' guest/test/trials || true)"
test "$(grep -c '^IDLE_STEP ' guest.log)" = "$(grep -c 'c9250m1j1i' guest/test/trials || true)"
test "$(grep -c '^TRIM ' guest.log)" = "$(grep -c 'c9250m1j1t' guest/test/trials || true)"
test "$(grep -c '^PAUSE_PAIR ' guest.log)" = "$((2 * paused))"
balance=$(grep -Ec '^group3840bothfq2432pendingrfstick2s2240r256w6p32c9250b[012]fine ' guest/test/trials || true)
test "$(grep -c '^BIAS ' guest.log)" = "$balance"
rescue=$(grep -Ec '^group3840bothfq2432pendingrfstick2s2240r256w6p32c9250r(0|32|64|0i(640|896))fine ' guest/test/trials || true)
test "$(grep -c '^RESCUE ' guest.log)" = "$rescue"
traced=0
ramp_points=0
if [[ ${RELAY_DIP_TRACE:-0} == 1 ]]; then
    traced=$cruise
    ramp_points=$((49 * rescue))
fi
test "$(grep -c '^RAMP_LINK ' guest.log)" = "$ramp_points"
test "$(grep -c '^DIP_LINK ' guest.log)" = "$((47*traced))"
test "$(grep -c '^DIP_TCP ' guest.log)" = "$((8*47*traced))"
read -r plans buffers < <(awk '/^group3840bothfq2432pendingrfstick2s2240tx(0|24|32)fine / {
    n++; u+=($2=="up" ? 16 : $2=="both" ? 8 : 0)
} END {print n+0, u+0}' guest/test/trials)
test "$(grep -c '^TXPLAN ' guest.log)" = "$plans"
test "$(grep -c '^TXBUF ' guest.log)" = "$buffers"
read -r order_cases order_flows < <(awk '/^(basepc|group3840bothfq2432pendingrfs(ofo[012]|gain(277|200|150)|tick(1s2240r256w6p32c9250|2(iw(10|40|80)|rw10|s(2240(tx(0|24|32)|r(32|128|256(w(6(p(28|32(c(9000|9100|9250ts[01]|9250d(0|64|96|64a([012]l(15|20)|2v([012345]l(15|18|20)|2u(0e?|2048(e(q[0123])?)?|3840)l15)))ts1|9250(g[013]|m((0|1(j[01]|j1i[012])?)p?|1j1t[01])|b[012]|r(0|32|64|0i(640|896)))?))?|36))?|8|10))?))?|2336|2432))?|5|10))fine) / {
    cases++; flows+=($2=="down8" ? 8 : 16)
} END {print cases+0,flows+0}' guest/test/trials)
test "$(grep -c '^ORDER_PC ' guest.log)" = "$((order_cases*2))"
for key in REORDER_BEGIN REORDER_END; do
    test "$(grep -c "^$key " guest.log)" = "$order_flows"
done
bodies=$(grep -Ec '^group3840bothfq2432pendingrfsbuf(0|256)fine (both|down8) ' guest/test/trials || true)
test "$(grep -c '^DOWN_COPY ' guest.log)" = "$((8*bodies))"
steps_at=$(grep -Ec '^group3840bothfq2432pendingrfs(step(24|40)|tick[12]s2240r(32|128|256(w(6(p(28|32(c(9000|9100|9250ts[01]|9250d(0|64|96|64a([012]l(15|20)|2v([012345]l(15|18|20)|2u(0e?|2048(e(q[0123])?)?|3840)l15)))ts1|9250(g[013]|m((0|1(j[01]|j1i[012])?)p?|1j1t[01])|b[012]|r(0|32|64|0i(640|896)))?))?|36))?|8|10))?))fine ' guest/test/trials || true)
test "$(grep -c '^TAKEOFF ' guest.log)" = "$steps_at"
fronts=$(grep -Ec '^group3840bothfq2432pendingrfsfront[01]fine ' guest/test/trials || true)
test "$(grep -c '^FRONT 1 ' guest.log)" = "$fronts"
prefixes=$(awk '/^group3840bothfq2432pendingrfscopy(0|16|64|2x(0|64))fine / {
    n += ($2=="up" ? 16 : $2=="both" ? 8 : 0)
} END {print n+0}' guest/test/trials)
test "$(grep -c '^PREFIX ' guest.log)" = "$prefixes"
read -r spreads slots traces < <(awk '/^group3840bothfq2432pending(pace(0|8|16)|rfs(off|wan|lan|both|split|swap|go[248]|cpu[123]|ofo[012]|gain(277|200|150)|tick(1s2240r256w6p32c9250|2(iw(10|40|80)|rw10|s(2240(tx(0|24|32)|r(32|128|256(w(6(p(28|32(c(9000|9100|9250ts[01]|9250d(0|64|96|64a([012]l(15|20)|2v([012345]l(15|18|20)|2u(0e?|2048(e(q[0123])?)?|3840)l15)))ts1|9250(g[013]|m((0|1(j[01]|j1i[012])?)p?|1j1t[01])|b[012]|r(0|32|64|0i(640|896)))?))?|36))?|8|10))?))?|2336|2432))?|5|10)|buf(0|256)|bdp(0|3|12)|front[01]|step(24|40)|copy(0|16|64|2x(0|64))))fine / {
    n++
    u += ($2=="up" ? 16 : $2=="both" ? 8 : 0)
    if ($2!="up") d += 64
} END {print n+0, u+0, d+0}' guest/test/trials)
test "$(grep -c '^SPREAD ' guest.log)" = "$spreads"
test "$(grep -c '^SLOT ' guest.log)" = "$slots"
test "$(grep -c '^STARTFLOW ' guest.log)" = "$traces"
decisions=$(awk '/^group3840bothfq2432pending(auto|hold)fine / {n += ($2=="down8" ? 8 : 16)}
    END {print n+0}' guest/test/trials)
test "$(grep -c '^SOLO ' guest.log)" = "$decisions"
samples=$(awk '/^group3840bothfq2432pending/ {n += ($3=="timed10" ? 3 : 2)*($2=="down8" ? 8 : 16)}
    END {print n+0}' guest/test/trials)
test "$(grep -c '^UNSENT ' guest.log)" = "$samples"
steps=$(grep -Ec '^group3840bothfq2432(soft32|early(32|128)|pending(16|64|256|1024|auto|hold|3x9|9x3|pace(0|8|16)|rfs(off|wan|lan|both|split|swap|go[248]|cpu[123]|ofo[012]|gain(277|200|150)|tick(1s2240r256w6p32c9250|2(iw(10|40|80)|rw10|s(2240(tx(0|24|32)|r(32|128|256(w(6(p(28|32(c(9000|9100|9250ts[01]|9250d(0|64|96|64a([012]l(15|20)|2v([012345]l(15|18|20)|2u(0e?|2048(e(q[0123])?)?|3840)l15)))ts1|9250(g[013]|m((0|1(j[01]|j1i[012])?)p?|1j1t[01])|b[012]|r(0|32|64|0i(640|896)))?))?|36))?|8|10))?))?|2336|2432))?|5|10)|buf(0|256)|bdp(0|3|12)|front[01]|step(24|40)|copy(0|16|64|2x(0|64)))))fine ' guest/test/trials || true)
test "$(grep -c '^HEADROOM ' guest.log)" = "$steps"
if grep -Eq '^group3840bothfq2432(credit(16|32|64)|soft32|early(32|128)|pending(16|64|256|1024|auto|hold|3x9|9x3|pace(0|8|16)|rfs(off|wan|lan|both|split|swap|go[248]|cpu[123]|ofo[012]|gain(277|200|150)|tick(1s2240r256w6p32c9250|2(iw(10|40|80)|rw10|s(2240(tx(0|24|32)|r(32|128|256(w(6(p(28|32(c(9000|9100|9250ts[01]|9250d(0|64|96|64a([012]l(15|20)|2v([012345]l(15|18|20)|2u(0e?|2048(e(q[0123])?)?|3840)l15)))ts1|9250(g[013]|m((0|1(j[01]|j1i[012])?)p?|1j1t[01])|b[012]|r(0|32|64|0i(640|896)))?))?|36))?|8|10))?))?|2336|2432))?|5|10)|buf(0|256)|bdp(0|3|12)|front[01]|step(24|40)|copy(0|16|64|2x(0|64)))))fine ' guest/test/trials; then
    test "$(grep -c '^CREDIT ' guest.log)" = "$(grep -Ec '^group3840bothfq2432(credit(16|32|64)|soft32|early(32|128)|pending(16|64|256|1024|auto|hold|3x9|9x3|pace(0|8|16)|rfs(off|wan|lan|both|split|swap|go[248]|cpu[123]|ofo[012]|gain(277|200|150)|tick(1s2240r256w6p32c9250|2(iw(10|40|80)|rw10|s(2240(tx(0|24|32)|r(32|128|256(w(6(p(28|32(c(9000|9100|9250ts[01]|9250d(0|64|96|64a([012]l(15|20)|2v([012345]l(15|18|20)|2u(0e?|2048(e(q[0123])?)?|3840)l15)))ts1|9250(g[013]|m((0|1(j[01]|j1i[012])?)p?|1j1t[01])|b[012]|r(0|32|64|0i(640|896)))?))?|36))?|8|10))?))?|2336|2432))?|5|10)|buf(0|256)|bdp(0|3|12)|front[01]|step(24|40)|copy(0|16|64|2x(0|64)))))fine ' guest/test/trials)"
fi
if grep -q '^group3840bothfq2432unmergedfine ' guest/test/trials; then
    test "$(grep -c '^SACK_BATCH ' guest.log)" = "$n"
fi
if grep -Eq '^group3840bothfq2432(prompt|flush|promptflush|unmerged|first(4|6|dual2?)|credit(16|32|64)|soft32|early(32|128)|pending(16|64|256|1024|auto|hold|3x9|9x3|pace(0|8|16)|rfs(off|wan|lan|both|split|swap|go[248]|cpu[123]|ofo[012]|gain(277|200|150)|tick(1s2240r256w6p32c9250|2(iw(10|40|80)|rw10|s(2240(tx(0|24|32)|r(32|128|256(w(6(p(28|32(c(9000|9100|9250ts[01]|9250d(0|64|96|64a([012]l(15|20)|2v([012345]l(15|18|20)|2u(0e?|2048(e(q[0123])?)?|3840)l15)))ts1|9250(g[013]|m((0|1(j[01]|j1i[012])?)p?|1j1t[01])|b[012]|r(0|32|64|0i(640|896)))?))?|36))?|8|10))?))?|2336|2432))?|5|10)|buf(0|256)|bdp(0|3|12)|front[01]|step(24|40)|copy(0|16|64|2x(0|64)))))fine ' guest/test/trials; then
    expected=$(awk '$3 ~ /^timed(10)?$/ {n+=($2=="both" || $2=="down8") ? 8 : 0} END{print 4*n}' guest/test/trials)
    test "$(grep -Ec '^ACK_(TIME|SHORT) ' guest.log)" = "$expected"
    if grep -Eq '^group3840bothfq2432(first(4|6|dual2?)|credit(16|32|64)|soft32|early(32|128)|pending(16|64|256|1024|auto|hold|3x9|9x3|pace(0|8|16)|rfs(off|wan|lan|both|split|swap|go[248]|cpu[123]|ofo[012]|gain(277|200|150)|tick(1s2240r256w6p32c9250|2(iw(10|40|80)|rw10|s(2240(tx(0|24|32)|r(32|128|256(w(6(p(28|32(c(9000|9100|9250ts[01]|9250d(0|64|96|64a([012]l(15|20)|2v([012345]l(15|18|20)|2u(0e?|2048(e(q[0123])?)?|3840)l15)))ts1|9250(g[013]|m((0|1(j[01]|j1i[012])?)p?|1j1t[01])|b[012]|r(0|32|64|0i(640|896)))?))?|36))?|8|10))?))?|2336|2432))?|5|10)|buf(0|256)|bdp(0|3|12)|front[01]|step(24|40)|copy(0|16|64|2x(0|64)))))fine ' guest/test/trials; then
        test "$(grep -c '^SYN_OPTIONS ' guest.log)" = "$n"
        test "$(grep -c '^SYN_WND ' guest.log)" = "$((expected/4))"
        meters=$((4*meters))
    fi
    test "$(grep -c '^START_LINK ' guest.log)" = "$meters"
    test "$(grep -c '^GROWTH ' guest.log)" = "$downloads"
fi
if grep -Eq '^group3840bothfq2432boost7?fine ' guest/test/trials; then
    test "$(grep -c '^BOOST ' guest.log)" = "$(grep -Ec '^group3840bothfq2432(quiet|boost7?)fine ' guest/test/trials)"
fi
if grep -Eq '^group3840bothfq2432rank(1024|1280|1792)fine ' guest/test/trials; then
    test "$(grep -c '^RANK ' guest.log)" = "$((8 * $(grep -Ec '^group3840bothfq2432(quiet|rank[0-9]+)fine ' guest/test/trials)))"
fi
if grep -Eq '^group3840bothfq2432each(64|256)fine ' guest/test/trials; then
    test "$(grep -c '^PERFLOW ' guest.log)" = "$(grep -c '^OPENING ' guest.log)"
fi
if grep -Eq '^group3840bothfq2432(rise(64|128|256)|each(64|256))fine ' guest/test/trials; then
    test "$(grep -c '^GROWTH ' guest.log)" = "$downloads"
fi
if grep -Eq '^group3840bothfq2432(flight(4|20|40)|pendingrfstick[12](iw(10|40|80)|rw10|s2240r256w(6(p(28|32(c(9000|9100|9250ts[01]|9250d(0|64|96|64a([012]l(15|20)|2v([012345]l(15|18|20)|2u(0e?|2048(e(q[0123])?)?|3840)l15)))ts1|9250(g[013]|m((0|1(j[01]|j1i[012])?)p?|1j1t[01])|b[012]|r(0|32|64|0i(640|896)))?))?|36))?|8|10)))fine ' guest/test/trials; then
    test "$(grep -c '^CWND ' guest.log)" = "$((endpoints/2))"
fi
if grep -Eq '^group3840bothfq2432(batch(8|16|32)|flight(4|20|40)|pendingrfstick[12](iw(10|40|80)|rw10|s2240r256w(6(p(28|32(c(9000|9100|9250ts[01]|9250d(0|64|96|64a([012]l(15|20)|2v([012345]l(15|18|20)|2u(0e?|2048(e(q[0123])?)?|3840)l15)))ts1|9250(g[013]|m((0|1(j[01]|j1i[012])?)p?|1j1t[01])|b[012]|r(0|32|64|0i(640|896)))?))?|36))?|8|10)))fine ' guest/test/trials; then
    test "$(grep -c '^BATCH ' guest.log)" = "$((4*n))"
    test "$(grep -c '^START_RTT ' guest.log)" = "$downloads"
fi
bulk=0
if grep -Eq '^group3840both(bulk|fqbulk|fqprio) ' guest/test/trials; then bulk=1; fi
test "$(grep -c '^UPLOAD ' guest.log)" = "$((bulk*endpoints/2))"
test "$(grep -c '^EGRESS ' guest.log)" = "$((bulk*n*2))"
test "$(grep -c '^DOWNLOAD_INFO ' guest.log)" = "$downloads"
if grep -Eq '^(ack|group|singleack)| down8 ' guest/test/trials; then
    test "$(grep -c '^ACK_OPTIONS ' guest.log)" = "$n"
    test "$(grep -c '^ACK_SAMPLE ' guest.log)" = "$downloads"
fi
test "$(grep -c '^RAMP ' guest.log)" = "$(grep -c '^ramp' guest/test/trials)"
test "$(grep -c '^GROUP ' guest.log)" = "$(grep -c '^group' guest/test/trials)"
test "$(grep -c '^RPS_MASK ' guest.log)" = "$((steering*n*2))"
test "$(grep -c '^SOFTNET ' guest.log)" = "$((steering*n*16))"
test "$(grep -c '^WINDOW ' guest.log)" = "$timed"
test "$(grep -c '^RETRANS ' guest.log)" = "$n"
test "$(grep -c '^SERVER_RETRANS_TOTAL ' guest.log)" = "$n"
test "$(grep -c '^TUNNEL ' guest.log)" = "$((4*(n+1)))"
test "$(grep -c '^WAN_OPTIONS ' guest.log)" = "$n"
! grep -Eq 'RELAY-FAILED|Kernel panic|Oops:|BUG:|WARNING: CPU:' guest.log || exit 1
