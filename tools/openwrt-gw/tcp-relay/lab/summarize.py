"""Report verified payload rates for whole transfers and the shared timed interval."""
import csv
import math
import re
import statistics
import sys
from decimal import Decimal, InvalidOperation
from pathlib import Path


SINGLE = {mode + peer: mib for mode, mib in (("single", 32), ("single16", 16), ("single96", 96))
          for peer in ("", "peer")}
SINGLE_STEP = {f"singlestep{kib}{peer}": kib for kib in (0, 512, 1536) for peer in ("", "peer")}
SINGLE.update(dict.fromkeys(SINGLE_STEP, 32))
SINGLE_ACK = ("singleack", "singleackpeer")
SINGLE.update(dict.fromkeys(SINGLE_ACK, 32))
SINGLE_AUTO = {f"singleauto{d}{peer}": d for d in (4, 8, 16, 32) for peer in ("", "peer")}
SINGLE.update(dict.fromkeys(SINGLE_AUTO, 32))
SINGLE_BDP = {f"singlebdp{m}{peer}": m for m in (3, 6) for peer in ("", "peer")}
SINGLE_PEAK = {f"singlepeak{p}{peer}": p for p in (90, 95) for peer in ("", "peer")}
SINGLE_BDP.update(dict.fromkeys(SINGLE_PEAK, 6))
SINGLE.update(dict.fromkeys(SINGLE_BDP, 32))
PATH_MS = (550, 600, 650, 700, 750, 800, 900, 1000, 1250, 1500, 2000, 3000, 5000, 9000)
BDP_FIELDS = ("path_first_retrans_sample_ms",
              *(f"path_{key}_{ms}ms" for ms in (1000, 2000, 9000)
                for key in ("retransmitted", "acked", "window")),
              "bdp_margin_pct", "bdp_intervals", "bdp_changes", "bdp_final_KiB",
              "bdp_last_us", "bdp_received_bytes", "bdp_peak_pct", "bdp_peak_bytes", "bdp_fin")
AUTO_FIELDS = ("single_first_retrans_sample_ms", "single_cwnd_500ms", "single_acked_500ms",
               "single_retransmitted_500ms", "single_divisor", "single_window_updates",
               "single_first_update_us", "single_release_us", "single_release_bytes", "single_timeout")
SINGLE_FIELDS = ("relay_rx_max_MiB", "server_tx_max_bytes", "server_final_sndbuf_bytes",
                 "server_sndbuf_limited_us", "server_sndbuf_limited_pct", "server_final_mss",
                 "server_final_cwnd_segments", "server_final_srtt_us", "single_steady_down_Gbps",
                 "single_step_KiB", "single_final_clamp_bytes", "single_full_us")
RX_MIB = {"rx3start1250": 3, "rx4start1250": 4}
RAMPS = {f"ramp{kib}x{ms}": (kib, ms)
         for kib in (1024, 1536, 2048, 3072, 4096, 6144) for ms in (180, 600)}
ACK_OPTIONS = {"ackquick": (1, 1), "acknodefer": (0, 0), "ackboth": (1, 0)}
UNMERGED = "group3840bothfq2432unmergedfine"
ACK_TIMING = {UNMERGED: (0, 1), "group3840bothfq2432promptfine": (1, 1), "group3840bothfq2432flushfine": (0, 0),
              "group3840bothfq2432promptflushfine": (1, 0)}
SYN_WINDOW = {f"group3840bothfq2432first{k}fine": pair
              for k, pair in (("4", (6, 0)), ("6", (0, 6)), ("dual", (6, 6)), ("dual2", (2, 2)))}
CREDIT = {f"group3840bothfq2432credit{n}fine": n for n in (16, 32, 64)}
HEADROOM = {f"group3840bothfq2432{name}fine": flags for name, flags in (
    ("soft32", (True, False)), ("early128", (False, True)), ("early32", (True, True)))}
UNSENT = {f"group3840bothfq2432pending{n}fine": n * 1024 for n in (16, 64, 256, 1024)}
SOLO = {f"group3840bothfq2432pending{name}fine": name for name in ("auto", "hold")}
SKEW = {f"group3840bothfq2432pending{a}x{b}fine": (a, b) for a, b in ((3, 9), (9, 3))}
SPREAD = {f"group3840bothfq2432pendingpace{n}fine": n for n in (0, 8, 16)}
AFFINITY = {f"group3840bothfq2432pendingrfs{name}fine": pair for name, pair in (
    ("off", (0, 0)), ("wan", (32768, 0)), ("lan", (0, 32768)), ("both", (32768, 32768)),
    ("split", (0, 0)), ("swap", (0, 0)))}
WORKERS = {f"group3840bothfq2432pendingrfsgo{n}fine": n for n in (2, 4, 8)}
CPU_MODES = {f"group3840bothfq2432pendingrfscpu{n}fine": n for n in (1, 2, 3)}
DOWNCOPY = {f"group3840bothfq2432pendingrfsbuf{n}fine": n for n in (0, 256)}
CPU_MODES.update(dict.fromkeys(DOWNCOPY, 2))
REORDER = {f"group3840bothfq2432pendingrfsofo{n}fine": pair
           for n, pair in enumerate(((3, "0"), (128, "0"), (3, "ff")))}
ORDER_FIELDS = ("relay_initial_reordering", "pc_rps_mask", "pc_ofo_queue", "pc_dsack_old",
                "pc_dsack_ofo", "pc_rcv_q_drop", "pc_backlog_drop", "pc_ofo_drop",
                "lan_dsack_dups", "lan_reord_seen", "wan_dsack_dups", "wan_reord_seen")
WAN_GAIN = {f"group3840bothfq2432pendingrfsgain{gain}fine": cc
            for gain, cc in ((277, "bbr"), (200, "bbr_g200"), (150, "bbr_g150"))}
CADENCE = {f"group3840bothfq2432pendingrfstick{ms}fine": ms for ms in (2, 5, 10)}
INITIAL_CWND = {f"group3840bothfq2432pendingrfstick2iw{n}fine": n for n in (10, 40, 80)}
# In the receive comparison only initrwnd changes. Also verify the sender's initial cwnd.
INITIAL_RWND = "group3840bothfq2432pendingrfstick2rw10fine"
INITIAL_CWND[INITIAL_RWND] = 10
SETTLE = {f"group3840bothfq2432pendingrfstick2s{n}fine": n for n in (2240, 2336, 2432)}
TXBUF = {f"group3840bothfq2432pendingrfstick2s2240tx{n}fine": n for n in (0, 24, 32)}
TXBUF_FIELDS = ("tx_start_budget_MiB", "tx_changed_sockets", "tx_min_active", "tx_min_initial_bytes",
                "tx_max_initial_bytes", "tx_max_duration_us", "tx_median_sndbuf_limited_us")
TAPER = {f"group3840bothfq2432pendingrfstick2s2240r{n}fine": (36, n) for n in (32, 128, 256)}
SYN_START = {f"group3840bothfq2432pendingrfstick2s2240r256w{n}fine": (n, n) for n in (6, 8, 10)}
TAPER.update(dict.fromkeys(SYN_START, (36, 256)))
for pivot in (28, 32, 36):
    setting = f"group3840bothfq2432pendingrfstick2s2240r256w6p{pivot}fine"
    TAPER[setting] = (pivot, 256)
    SYN_START[setting] = (6, 6)
CRUISE = {f"group3840bothfq2432pendingrfstick2s2240r256w6p32c{n}fine": n for n in (9000, 9100, 9250)}
TICK_ONE = "group3840bothfq2432pendingrfstick1s2240r256w6p32c9250fine"
CRUISE[TICK_ONE] = 9250
STAMPS = {f"group3840bothfq2432pendingrfstick2s2240r256w6p32c9250ts{n}fine": n for n in (0, 1)}
RAMP8 = {f"group3840bothfq2432pendingrfstick2s2240r256w6p32c9250d{n}ts1fine": n for n in (0, 64, 96)}
FLIGHT8 = {f"group3840bothfq2432pendingrfstick2s2240r256w6p32c9250d64a{a}l{ms}ts1fine": (a, ms)
           for a in (0, 1, 2) for ms in (15, 20)}
FLIGHT8_FIELDS = ("flight8_policy", "sim_rtt_after_ms", "sim_delay_set_us",
                  "balanced_growth_steps", "flight8_peak_buffer_KiB")
REBOUND = {f"group3840bothfq2432pendingrfstick2s2240r256w6p32c9250d64a2v{v}l{ms}ts1fine": (v, ms)
           for v in (0, 1, 2, 3, 4, 5) for ms in (15, 18, 20)}
REBOUND_FIELDS = ("rebound_policy", "rebound_steps", "first_rebound_sample",
                  "wan_rx_samples_9_16_Gbps", "wan_rx_9Gbps_pair_end_sample")
SNAP8_FIELDS = ("first_early_signal", "wan_rx_sample_9_Gbps", "wan_rx_samples_9_12_Gbps")
INLET = {f"group3840bothfq2432pendingrfstick2s2240r256w6p32c9250d64a2v2u{kib}{suffix}l15ts1fine": (kib, start)
         for suffix, start, sizes in (("", 1024, (0, 2048, 3840)), ("e", 64, (0, 2048))) for kib in sizes}
INLET_FIELDS = ("inlet_buffer_KiB", "inlet_after_KiB", "inlet_uploads", "inlet_unread_2s_bytes", "inlet_unread_9s_bytes")
GUARD8 = {f"group3840bothfq2432pendingrfstick2s2240r256w6p32c9250d64a2v2u2048eq{policy}l15ts1fine": policy
          for policy in (0, 1, 2, 3)}
GUARD8_FIELDS = ("guard8_policy", "out_of_order_packets", "disorder_samples", "guard8_held_samples",
                 "guard8_rollbacks", "guard8_expansions", "first_disordered_dip", "after_dip_4_samples_Gbps")
WIDE_START = "group3840bothfq2432pendingrfstick2s2240r256w10p32c9250d64a2v2u2048eq0l15ts1fine"
GUARD8[WIDE_START] = 0
WIRE_FIT = "group3840bothfq2432pendingrfstick2s2240r256w6p32c9100d64a2v2u2048eq0l15ts1fine"
GUARD8[WIRE_FIT] = 0
STAMP_OFF = "group3840bothfq2432pendingrfstick2s2240r256w6p32c9250d64a2v2u2048eq0l15ts0fine"
HANDOFF = STAMP_OFF.replace("s2240r", "s2176r")
HANDOFF_WIDE = HANDOFF.replace("w6p32", "w10p32")
GUARD8[STAMP_OFF] = GUARD8[HANDOFF] = GUARD8[HANDOFF_WIDE] = 0
STAMP_OFF_WIDE = STAMP_OFF.replace("w6p32", "w10p32")
GUARD8[STAMP_OFF_WIDE] = 0
DOWN_STEP = STAMP_OFF_WIDE.replace("d64a2", "d32a2")
GUARD8[DOWN_STEP] = 0
WIRE_KERNEL = "6.12.112-relaywirelab"
PROBE_KERNEL = "6.12.112-relayprobeuplab"
DELAY_KERNEL = "6.12.112-relaydelaylab"
QUEUE_KERNEL = "6.12.112-relayqueuelab"
LAUNCH_KERNEL = "6.12.112-relaylaunchlab"
EASE_KERNEL = "6.12.112-relayeaselab"
ROUNDS_KERNEL = "6.12.112-relayroundslab"
RTTDIP_KERNEL = "6.12.112-relayrttdiplab"
STARTUP_KERNELS = (LAUNCH_KERNEL, EASE_KERNEL)
EARLYUP_KERNEL = "6.12.112-relayearlyuplab"
BUFFER20_KERNEL = "6.12.112-relaybuffer20lab"
RAMPBACK_KERNEL = "6.12.112-relayrampbacklab"
SOFTDOWN_KERNEL = "6.12.112-relaysoftdownlab"
SHIFT_KERNEL = "6.12.112-relayshiftlab"
DIP_KERNELS = (RTTDIP_KERNEL, SHIFT_KERNEL, EARLYUP_KERNEL, BUFFER20_KERNEL, RAMPBACK_KERNEL, SOFTDOWN_KERNEL)
EXTRA_KERNELS = (*STARTUP_KERNELS, ROUNDS_KERNEL, *DIP_KERNELS)
DELAY_KERNELS = (DELAY_KERNEL, QUEUE_KERNEL, *EXTRA_KERNELS)
WIRE_KERNELS = (WIRE_KERNEL, PROBE_KERNEL, *DELAY_KERNELS)
MARGIN_KERNELS = ("6.12.112-relaypacelab", *WIRE_KERNELS)
CLIENT_MS = (100, 125, 150, 250)
CLIENT_FIELDS = tuple(f"client_down_{ms}ms_bytes" for ms in CLIENT_MS)
MINFLOW_FIELDS = ("minflow_step_KiB", "minflow_peak_extra_KiB", "minflow_target_us")
COAST8_FIELDS = ("coast8_policy", "coast8_first_fast_sample", "coast8_first_fast_KiB",
                 "coast8_held_samples", "coast8_releases")
DRAIN8_FIELDS = ("drain8_signals", "drain8_resets", "drain8_first_sample", "drain8_next_4_samples_Gbps")
DAMP8_FIELDS = ("damp8_threshold", "damp8_signals", "damp8_reductions", "damp8_first_sample",
                "damp8_after_4_Gbps", "damp8_sample_limit")
STRETCH_FIELDS = ("stretch_first_sample", "stretch_steps", "stretch_before_2_Gbps", "stretch_after_4_Gbps")
PROBE_FIELDS = ("wan_probe_up_gain", "wan_probe_up_selections")
WIRE_FIELDS = tuple(f"wire_{way}_{stat}" for way in ("up", "down")
                    for stat in ("bytes", "frames", "ipip_repeats", "ipv6_repeats")) + (
    "wire_down_payload_pct", "wire_down_ideal_Gbps")
MARGIN_FIELDS = ("wan_probe_margin_pct", "wan_probe_rate_calculations")
ACKGAP_FIELDS = ("ack_gap_us", "wan_ack_mape", "wan_ack_ipv6", "wan_ack_scheduled",
                 "wan_ack_saturated", "wan_ack_total_wait_ns", "wan_ack_sent",
                 "wan_ack_short_in", "wan_ack_short_out", "wan_ack_over_100us", "wan_ack_short_pct")
INLET.update(dict.fromkeys(GUARD8, (2048, 64)))
REBOUND.update(dict.fromkeys(INLET, (2, 15)))
FLIGHT8.update({mode: (2, ms) for mode, (_, ms) in REBOUND.items()})
RAMP8.update(dict.fromkeys(FLIGHT8, 64))
RAMP8[DOWN_STEP] = 32
STAMPS.update(dict.fromkeys(RAMP8, 1))
STAMPS[HANDOFF_WIDE] = STAMPS[HANDOFF] = STAMPS[STAMP_OFF] = STAMPS[STAMP_OFF_WIDE] = STAMPS[DOWN_STEP] = 0
STAMP_FIELDS = ("tcp_timestamps", "timestamp_peers_checked", "wan_ipv4_mss", "wan_ipv6_mss")
CRUISE.update(dict.fromkeys(STAMPS, 9250))
CRUISE[WIRE_FIT] = 9100
STAGGER = {f"group3840bothfq2432pendingrfstick2s2240r256w6p32c9250g{n}fine": n for n in (0, 1, 3)}
STAGGER_FIELDS = ("resize_spacing_ms", "resize_groups", "resize_median_span_us", "resize_max_span_us")
BALANCE = {f"group3840bothfq2432pendingrfstick2s2240r256w6p32c9250b{i}fine": bias
           for i, bias in enumerate((0, 128, -128))}
BALANCE_FIELDS = ("faster_half_bias_KiB", "opening_rank_us", "opening_allocations", "peak_shift_KiB",
                  "faster_half_acked_250ms_pct", "faster_half_acked_500ms_pct",
                  "peak_resending_flows_100_250ms", "resending_flows_250_500ms",
                  "sender_cwnd_under_1MiB_500ms")
RESCUE = {f"group3840bothfq2432pendingrfstick2s2240r256w6p32c9250r{n}fine": n for n in (0, 32, 64)}
ENTRY = {f"group3840bothfq2432pendingrfstick2s2240r256w6p32c9250r0i{n}fine": n for n in (640, 896)}
RESCUE.update(dict.fromkeys(ENTRY, 0))
RESCUE_FIELDS = ("opening_blend_ms", "opening_target_us", "opening_final_group_step_KiB",
                 "opening_late_peak_step_KiB", "opening_adjusted_ticks")
CAPACITY = {f"group3840bothfq2432pendingrfstick2s2240r256w6p32c9250m{n}{p}fine": (n, bool(p))
            for n in (0, 1) for p in ("", "p")}
REJOIN = {f"group3840bothfq2432pendingrfstick2s2240r256w6p32c9250m1j{n}{p}fine": n
          for n in (0, 1) for p in ("", "p")}
TRIM = {f"group3840bothfq2432pendingrfstick2s2240r256w6p32c9250m1j1t{n}fine": n for n in (0, 1)}
TRIM_FIELDS = ("trim_enabled", "trim_steps", "first_trim_check", "increases_after_trim")
IDLE = {f"group3840bothfq2432pendingrfstick2s2240r256w6p32c9250m1j1i{n}{p}fine": n
        for n in (0, 1, 2) for p in ("", "p")}
IDLE_FIELDS = ("idle_step_enabled", "idle_double_steps", "idle_hold_enabled",
               "idle_hold_checks", "idle_hold_updates")
REJOIN.update(dict.fromkeys((*TRIM, *IDLE), 1))
CAPACITY.update({mode: (1, mode.endswith("pfine")) for mode in REJOIN})
REJOIN_FIELDS = ("reset_on_resume", "resume_count", "first_resume_us", "resume_delay_us", "reset_socket_updates")
CAPACITY_FIELDS = ("adaptive_buffer", "paused_pair", "peak_group_buffer_KiB",
                   "expanded_group_writes", "first_buffer_expansion_us")
STAGGER.update(dict.fromkeys((*BALANCE, *RESCUE, *CAPACITY), 0))
CRUISE.update(dict.fromkeys(STAGGER, 9250))
CRUISE_FIELDS = ("growth_threshold_Mbps", "growth_at_9Gbps", "reached_9Gbps", "samples_below_8_after_9")
TAPER.update(dict.fromkeys(CRUISE, (32, 256)))
SYN_START.update(dict.fromkeys(CRUISE, (6, 6)))
SYN_START[HANDOFF_WIDE] = SYN_START[WIDE_START] = SYN_START[STAMP_OFF_WIDE] = SYN_START[DOWN_STEP] = (10, 10)
INITIAL_CWND.update(dict.fromkeys(SYN_START, 10))
SETTLE.update(dict.fromkeys((*TXBUF, *TAPER), 2240))
SETTLE[HANDOFF] = SETTLE[HANDOFF_WIDE] = 2176
CADENCE.update(dict.fromkeys((*INITIAL_CWND, *SETTLE), 2))
CADENCE[TICK_ONE] = 1
CADENCE_FIELDS = ("opening_interval_ms", "opening_samples", "opening_median_interval_us",
                  "opening_largest_group_increase_KiB")
REORDER.update(dict.fromkeys((*WAN_GAIN, *CADENCE), (3, "ff")))
CPU_MODES.update(dict.fromkeys(REORDER, 2))
# Untuned router with the same monitored PC. No worker or CPU probe here.
REORDER["basepc"] = (3, "ff")
WORKERS.update(CPU_MODES)
CPU_FIELDS = (*(f"{name}_{phase}" for phase in ("0_2s", "2_9s")
                for name in ("relay_cpu_cores", "vm_busy_pct", "vm_softirq_pct", "vm_steal_pct")),
              "cpu_meter_max_lag_us")
PREFIX = {f"group3840bothfq2432pendingrfscopy{n}fine": n for n in (0, 16, 64)}
WORKERS.update(dict.fromkeys(PREFIX, 8))
COMBINED = {f"group3840bothfq2432pendingrfscopy2x{kib}fine": kib for kib in (0, 64)}
PREFIX.update(COMBINED)
WORKERS.update(dict.fromkeys(COMBINED, 2))
FRONT = {f"group3840bothfq2432pendingrfsfront{n}fine": n for n in (0, 1)}
WORKERS.update(dict.fromkeys(FRONT, 8))
TAKEOFF = {f"group3840bothfq2432pendingrfsstep{n}fine": (n, 128) for n in (24, 40)}
TAKEOFF.update(TAPER)
WORKERS.update(dict.fromkeys(TAKEOFF, 2))
FLOCK = {f"group3840bothfq2432pendingrfsbdp{n}fine": n for n in (0, 3, 12)}
WORKERS.update(dict.fromkeys(FLOCK, 2))
FLOCK_FIELDS = ("group_margin_pct", "group_min_srtt_us", "group_150ms_KiB", "group_changed_ticks")
AFFINITY.update(dict.fromkeys(WORKERS, (0, 0)))
SPREAD.update(dict.fromkeys(AFFINITY, 0))
UNSENT.update(dict.fromkeys((*SOLO, *SKEW, *SPREAD), 256 << 10))
HEADROOM.update(dict.fromkeys(UNSENT, (True, True)))
CREDIT.update(dict.fromkeys(HEADROOM, 32))
SYN_WINDOW.update(dict.fromkeys(CREDIT, (6, 6)))
SYN_WINDOW.update(SKEW)
SYN_WINDOW[INITIAL_RWND] = (10, 10)
SYN_WINDOW.update(SYN_START)
START_MS = (100, 125, 150, 175, 200, 225)
ACK_TIMING.update(dict.fromkeys(SYN_WINDOW, (0, 1)))
ACK_OPTIONS.update(ACK_TIMING)
LAN_CUBIC = {"group3840cubic", "group3840bothcubic"}
BULK = {"group3840bothbulk": "bulk", "group3840bothfqbulk": "bulk", "group3840bothfqprio": "prio"}
STAGES = {f"group3840bothfq2432s{ms}": ms for ms in (16, 32, 64)}
RESERVE = "group3840bothfq2432reservefine"
WAN_CUBIC = "group3840bothfq2432sendcubicfine"
LEAD = "group3840bothfq2432lead120fine"
OVERLAP = {f"group3840bothfq2432over{ms}fine": ms for ms in (30, 60)}
OVERLAP["group3840bothfq2432directfine"] = 0
BOOST = {"group3840bothfq2432boostfine": 8000, "group3840bothfq2432boost7fine": 7000}
RANK = {f"group3840bothfq2432rank{n}fine": n for n in (1024, 1280, 1792)}
PER_FLOW = {f"group3840bothfq2432each{n}fine": n for n in (64, 256)}
RISE = {f"group3840bothfq2432rise{n}fine": n for n in (64, 128, 256)}
RISE.update(PER_FLOW)
FLIGHT = {f"group3840bothfq2432flight{n}fine": n for n in (4, 20, 40)}
FLIGHT.update(INITIAL_CWND)
BATCH = {f"group3840bothfq2432batch{n}fine": n for n in (8, 16, 32)}
MIXED_GAP = "group3840bothfq2432gapmixfine"
SPACING = {f"group3840bothfq2432gap{us}fine": us for us in (875, 1600, 1875)}
SPACING[MIXED_GAP] = 1875
UPLOAD_CHECK = {"group3840bothfq2432auditfine": 2432, "group3840bothfq2432quietfine": 1536,
                RESERVE: 1536, WAN_CUBIC: 1536, LEAD: 1536,
                **dict.fromkeys((*SPACING, *BATCH, *FLIGHT, *RISE, *OVERLAP, *RANK, *BOOST, *ACK_TIMING), 1536)}
OPENING = {**UPLOAD_CHECK, "group3840bothfq2432plainfine": 2432, "group3840bothfq2432waitfine": 1536}
WAN_RX = {"group3840bothfq2432keepfine": 3840, "group3840bothfq2432widefine": 4608}
LAN_RX = {"group3840bothfq2432autofine": 0, "group3840bothfq2432edgefine": 1024,
          "group3840bothfq2432roomfine": 3840}
LIFT = {"group3840bothfq2432watchfine": 2432, "group3840bothfq2432liftfine": 3200,
        "group3840bothfq2432mildfine": 2688, **dict.fromkeys((*LAN_RX, *WAN_RX, *OPENING), 3200),
        RESERVE: 5504}
FINE = {**dict.fromkeys(LIFT, ("noqueue", "noqueue")),
        "group3840bothfq2432fine": ("noqueue", "noqueue"), "group3840bothfq2432mapfine": ("noqueue", "fq")}
PATH_FQ = {"group3840bothfq2432lan": ("fq", "noqueue"), "group3840bothfq2432map": ("noqueue", "fq"),
           "group3840bothfq2432dual": ("fq", "fq"), **FINE}
CLAMPS = {"group3840bothfqlow": 2880, **{f"group3840bothfq{k}": k for k in (2304, 2432, 2560)},
          **dict.fromkeys((*STAGES, *PATH_FQ), 2432)}
WAN_QUEUE = {"group3840bothlow": ("fq_codel", 262144), "group3840bothfq": ("fq", 0),
             **dict.fromkeys(CLAMPS, ("fq", 262144)), "group3840bothbulk": ("fq_codel", 262144),
             "group3840bothfqbulk": ("fq", 262144), "group3840bothfqprio": ("fq", 262144)}
WAN_QUEUE.update({mode: ("fq", lowat) for mode, lowat in UNSENT.items()})
RPS_MASKS = {"group3840wan": ("ff", "0"), "group3840lan": ("0", "ff"),
             "group3840both": ("ff", "ff"), "group3840cubic": ("0", "0"),
             "group3840bothcubic": ("ff", "ff"), **dict.fromkeys(WAN_QUEUE, ("ff", "ff"))}
RPS_MASKS.update({"group3840bothfq2432pendingrfssplitfine": ("55", "aa"),
                  "group3840bothfq2432pendingrfsswapfine": ("aa", "55")})
GROUP_KIB = {"group3200": 3200, "group3840": 3840, **dict.fromkeys(RPS_MASKS, 3840)}
START_GAPS = {"start500": 500, "start1250": 1250, "start2000": 2000, "fqwan1250": 1250,
              **dict.fromkeys((*RX_MIB, *RAMPS, *ACK_OPTIONS, *GROUP_KIB), 1250),
              **dict.fromkeys(SINGLE, 0), **SPACING}
ACK_OPTIONS.update(dict.fromkeys(SINGLE_ACK, (1, 0)))
TUNNEL_COUNTERS = ("rx_errors", "tx_errors", "rx_dropped", "tx_dropped")
DURATIONS = {"timed": 2.25, "timed10": 10.0}


def stream_ids(direction):
    if direction == "solo4":
        return (0,)
    if direction == "solo6":
        return (1,)
    if direction == "down8":
        return range(8, 16)
    return range(16)


def steering_stats(trials, masks, snapshots, wan_rps):
    if not any(t[0] in RPS_MASKS for t in trials.values()):
        if masks or snapshots:
            raise ValueError("unexpected steering diagnostics")
        return {}
    expected = {(idx, dev): value for idx, trial in trials.items()
                for dev, value in zip(("wan", "lan"), RPS_MASKS.get(trial[0], ("0", "0")))}
    # Only the WAN mask varies. LAN and PC steering remain enabled.
    for idx, mask in wan_rps.items():
        expected[idx, "wan"] = mask
    if masks != expected:
        raise ValueError("wrong receive CPU masks")
    if snapshots.keys() != {(i, p, c) for i in trials for p in ("before", "after") for c in range(8)}:
        raise ValueError("incomplete CPU snapshots")
    result = {}
    for idx, trial in trials.items():
        per_cpu = []
        for cpu in range(8):
            before = snapshots[idx, "before", cpu]
            after = snapshots[idx, "after", cpu]
            if any(a < b for a, b in zip(after, before)):
                raise ValueError("decreasing softnet counter")
            per_cpu.append(tuple(a - b for a, b in zip(after, before)))
        processed, dropped, squeeze, rps = zip(*per_cpu)
        # softnet counters include the PC namespace as well.
        enabled = trial[0] == "basepc" or any(mask != "0" for mask in RPS_MASKS.get(trial[0], ()))
        if not sum(processed) or bool(sum(rps)) != enabled:
            raise ValueError("softnet activity does not match steering policy")
        result[idx] = (sum(processed), sum(dropped), sum(squeeze), sum(rps),
                       sum(x > 0 for x in rps), round(100 * max(processed) / sum(processed), 3))
    return result


UNSENT_MS = (500, 2000, 9000)


HYSTART_MS = (-100, 50, 75, *START_MS, 250, 500, -1)
AFFINITY_FIELDS = ("wan_rfs_entries", "lan_rfs_entries", "hystart_train_100ms", "hystart_delay_100ms",
                   "hystart_train_250ms", "hystart_delay_250ms", "hystart_train", "hystart_delay",
                   "hystart_train_cwnd_sum", "hystart_delay_cwnd_sum")


WORKER_FIELDS = ("go_max_procs", "go_lag_75ms_us", "go_lag_early_max_us", "go_lag_max_us",
                 "server_lag_75ms_us", "server_lag_early_max_us")


def prefix_stats(trials, slots, prefixes):
    """Verify exactly one first-MiB report per upload and its write boundaries."""
    result = {}
    for idx, (mode, direction, _, flows) in trials.items():
        if mode not in PREFIX:
            continue
        kib = PREFIX[mode]
        total = peak = 0
        for i in stream_ids(direction):
            if flows[i, "client"][0] != "up":
                continue
            key = idx, i
            if key not in prefixes or key not in slots:
                raise ValueError("missing upload prefix")
            size, amount, writes, largest = prefixes.pop(key)
            if size != kib or amount != 1 << 20 or amount != slots[key][1]:
                raise ValueError("incorrect upload prefix size")
            if kib:
                if not (1 <= largest <= kib * 1024 and writes <= amount <= largest * writes):
                    raise ValueError("invalid buffered write counters")
            elif writes or largest:
                raise ValueError("unexpected buffered writes")
            total += writes
            peak = max(peak, largest)
        result[idx] = kib, total, peak
    if prefixes:
        raise ValueError("unexpected upload prefix")
    return result


def reorder_stats(trials, legs, peers, opening, closing):
    """Check both socket readbacks and the simulated PC independently."""
    result = {}
    for idx, (mode, direction, _, _) in trials.items():
        if mode not in REORDER:
            continue
        threshold, mask = REORDER[mode]
        pair = peers.pop(idx, [])
        if [s[:3] for s in pair] != [(p, threshold, mask) for p in ("before", "after")]:
            raise ValueError("missing or incorrect PC steering or relay threshold")
        deltas = tuple(b - a for a, b in zip(pair[0][3:], pair[1][3:]))
        if len(deltas) != 6 or min(*deltas, *pair[0][3:]) < 0:
            raise ValueError("invalid cumulative PC counters")
        totals = [0] * 4
        for stream in stream_ids(direction):
            key = idx, stream
            if opening.pop(key, None) != (threshold, threshold) or key not in legs or key not in closing:
                raise ValueError("missing or wrong TCP reordering on relay socket")
            counters = closing.pop(key)
            if len(counters) != 4 or not all(0 <= x < 2**32 for x in counters):
                raise ValueError("invalid socket reordering counters")
            totals = [a + b for a, b in zip(totals, counters)]
        result[idx] = threshold, mask, *deltas, *totals
    if peers or opening or closing:
        raise ValueError("unexpected reordering records")
    return result


def body_stats(trials, windows, bodies):
    """Match each bulk WAN-to-LAN copy to its receiver, excluding the initial 64 KiB."""
    result = {}
    for idx, (mode, direction, _, flows) in trials.items():
        if mode not in DOWNCOPY:
            continue
        kib, calls, largest = DOWNCOPY[mode], 0, 0
        for stream in stream_ids(direction):
            if flows[stream, "client"][0] != "down":
                continue
            key = idx, stream
            if key not in bodies:
                raise ValueError("missing download copy")
            size, n, writes, peak = bodies.pop(key)
            if size != kib or n <= 0 or n != (windows[idx][stream, "client"][1] - 1) * 65536:
                raise ValueError("wrong download copy size or byte count")
            if kib == 0:
                if writes or peak:
                    raise ValueError("buffered write in default copy")
            elif not (0 < peak <= kib * 1024 and writes + peak - 1 <= n <= writes * peak):
                raise ValueError("invalid buffered download writes")
            calls += writes
            largest = max(largest, peak)
        result[idx] = kib, calls, largest
    if bodies:
        raise ValueError("unexpected download copy")
    return result


CPUSET_FIELDS = ("relay_cpu_mask", "relay_min_threads", "relay_max_threads",
                 "vm_peak_busy_pct_2_9s", "vm_cpu67_busy_pct_2_9s", "vm_cpu67_softirq_pct_2_9s")


def cpuset_stats(masks, snapshots, samples):
    """Check every scheduler readback against the requested mask and CPU clock."""
    if masks.keys() != snapshots.keys() or (masks and masks.keys() != samples.keys()):
        raise ValueError("incomplete relay CPU placement")
    result = {}
    for idx, mask in masks.items():
        trace = snapshots[idx]
        if len(trace) != 4:
            raise ValueError("expected four affinity snapshots")
        previous = None
        threads = []
        for row, sample in zip(trace, samples[idx]):
            pid, second, actual, count, *ticks = row
            if (pid, second, actual) != (*sample[:2], mask) or count < 2 or min(ticks) < 0:
                raise ValueError("wrong relay affinity, PID, time or thread count")
            threads.append(count)
            # /proc/stat rounds each counter to ticks independently for each CPU.
            _, _, _, _, _, _, busy, rest, soft, stolen = sample
            for column, total, fields in ((0, busy, 5), (1, rest + stolen, 3), (2, soft, 1)):
                if abs(total - sum(ticks[column::3])) > 8 * fields:
                    raise ValueError("inconsistent aggregate and per-CPU counters")
            if previous is not None:
                delta = [b - a for a, b in zip(previous, ticks)]
                if min(delta) < 0 or any(net > active for net, active in zip(delta[2::3], delta[::3])):
                    raise ValueError("invalid per-CPU interval")
            previous = ticks

        def utilization(cpus):
            diffs = [b - a for a, b in zip(trace[2][4:], trace[3][4:])]
            active, rest, net = (sum(diffs[3 * c + i] for c in cpus) for i in range(3))
            if active + rest <= 0:
                raise ValueError("missing per-CPU ticks")
            return tuple(round(100 * n / (active + rest), 4) for n in (active, net))

        peak = max(utilization([cpu])[0] for cpu in range(8))
        result[idx] = mask, min(threads), max(threads), peak, *utilization((6, 7))
    return result


def cpu_stats(trials, timers, samples):
    """Use actual sample timestamps, keeping process and whole-VM counters separate."""
    expected = {i for i, (mode, *_) in trials.items() if mode in CPU_MODES}
    if samples.keys() != expected:
        raise ValueError("missing or unexpected CPU samples")
    result = {}
    for idx in expected:
        _, _, duration, _ = trials[idx]
        marks = (0, 1, 2, 9) if duration == "timed10" else (0, 1, 2)
        trace = samples[idx]
        if len(trace) != len(marks) or len({s[0] for s in trace}) != 1:
            raise ValueError("invalid CPU sample count or PID")
        previous = None
        for sec, row in zip(marks, trace):
            pid, mark, epoch, start, end, cpu, busy, idle, soft, steal = row
            due = epoch + sec
            if not (pid > 1 and mark == sec and round(epoch * 1e6) == timers[idx][2]
                    and due <= start <= end <= due + 0.025 and min(row[5:]) >= 0 and soft <= busy):
                raise ValueError("invalid CPU probe identity, deadline or counters")
            if previous:
                used, active, rest, net, stolen = (b - a for a, b in zip(previous[5:], row[5:]))
                if not (0 < used <= (end - previous[3]) * 8e9 and 0 <= net <= active and
                        min(rest, stolen) >= 0 and active + rest + stolen > 0):
                    raise ValueError("invalid interval CPU accounting")
            previous = row

        def interval(a, b):
            used, active, rest, net, stolen = (y - x for x, y in zip(a[5:], b[5:]))
            total = active + rest + stolen
            return (round(used / ((b[3] - a[3]) * 1e9), 5),
                    *(round(n * 100 / total, 4) for n in (active, net, stolen)))

        steady = interval(trace[2], trace[3]) if len(marks) == 4 else (None,) * 4
        lag = max(round((row[4] - row[2] - row[1]) * 1e6) for row in trace)
        result[idx] = (*interval(trace[0], trace[2]), *steady, lag)
    return result


def worker_stats(trials, timers, events):
    """Compare absolute timer deadlines in Go and the simulated CUBIC sender."""
    if timers.keys() != {idx for idx, (mode, *_) in trials.items() if mode in WORKERS}:
        raise ValueError("missing or unexpected Go timer record")
    result = {}
    for idx, (initial, final, epoch, *stamps) in timers.items():
        mode, direction, _, flows = trials[idx]
        if initial != WORKERS[mode] or final != initial or len(stamps) != 30:
            raise ValueError("unexpected relay concurrency or timer count")
        # The complete server timeline and its origin are checked by affinity_stats.
        early = {ms: round(begin * 1e6) - epoch - ms * 1000
                 for ms, origin, begin, *_ in events[idx] if 0 < ms <= 100}
        if epoch != round(events[idx][0][1] * 1e6):
            raise ValueError("wrong relay timer epoch")
        delays = [stamp - epoch - 5000 * n for n, stamp in enumerate(stamps, 1)]
        finish = max(flows[i, role][2] for i in stream_ids(direction) for role in ("client", "server"))
        if min(delays) < 0 or stamps != sorted(stamps) or stamps[-1] >= finish * 1e6:
            raise ValueError("invalid relay wake-up times")
        result[idx] = initial, delays[14], max(delays[:20]), max(delays), early[75], max(early.values())
    return result


def affinity_stats(trials, windows, tables, events):
    """Check both queue readbacks and the simulated server's namespace counters."""
    results = {}
    for idx, (mode, direction, _, flows) in trials.items():
        if mode not in AFFINITY:
            continue
        wan, lan = AFFINITY[mode]
        for phase in ("before", "after"):
            for dev, size in (("global", max(wan, lan)), ("wan", wan), ("lan", lan)):
                if tables.pop((idx, phase, dev), None) != size:
                    raise ValueError("incorrect RFS table size")
        trace = events.pop(idx, [])
        if [point[0] for point in trace] != list(HYSTART_MS):
            raise ValueError("missing or out-of-order HyStart samples")
        epoch = windows[idx][next(iter(stream_ids(direction))), "client"][0]
        finish = max(flows[i, role][2] for i in stream_ids(direction) for role in ("client", "server"))
        previous, last = None, 0
        counts = []
        for ms, origin, begin, end, *current in trace:
            due = finish if ms == -1 else epoch + ms / 1000
            limit = 5 if ms == -1 else 0.025
            if not (origin == epoch and last <= begin and due - 1e-6 <= begin <= end <= due + limit):
                raise ValueError("incorrect HyStart sample time")
            if min(current) < 0 or (previous and any(x < y for x, y in zip(current, previous))):
                raise ValueError("invalid HyStart counters")
            if previous is None:
                base = current
            if ms in (100, 250, -1):
                train, train_sum, delay, delay_sum = (x - y for x, y in zip(current, base))
                counts.extend((train, delay))
            previous, last = current, end
        if ((not train) != (not train_sum) or (not delay) != (not delay_sum)
                or train_sum < train or delay_sum < delay or (direction == "up" and any(counts))):
            raise ValueError("inconsistent HyStart event totals")
        results[idx] = (wan, lan, *counts, train_sum, delay_sum)
    if tables or events:
        raise ValueError("unexpected RFS or HyStart record")
    return results


def send_buffer_stats(trials, slots, plans, samples, lines):
    """Match the WAN reads to actual uploads, before spread_stats consumes the slots."""
    expected = {i: TXBUF[m] for i, (m, *_) in trials.items() if m in TXBUF}
    maxima = [line for line in lines if line.startswith("TX_MAX ")]
    if plans != expected or maxima != (["TX_MAX 16777216 33554432"] if expected else []):
        raise ValueError("missing or incorrect send memory settings")
    result = {}
    for idx, mib in plans.items():
        _, direction, _, flows = trials[idx]
        uploads = [s for s in stream_ids(direction) if flows[s, "client"][0] == "up"]
        changed = 0
        counts, sizes, times, limited = [], [], [], []
        for stream in uploads:
            key = idx, stream
            if key not in slots or key not in samples:
                raise ValueError("missing send buffer trace")
            active, start, before, initial, end, held, final, blocked = samples.pop(key)
            ready = slots[key][-1]
            if not (1 <= active <= len(uploads) and ready <= start <= ready + 25000
                    and 250000 <= end - start <= 275000 and 0 <= blocked <= end - start + 1000
                    and all(0 < v <= 32 << 20 for v in (before, initial, held, final))):
                raise ValueError("invalid send buffer sample")
            if mib and active >= 8:
                share = (mib * 1024 // active) << 10
                if (initial, held, final) != (share, share, 32 << 20):
                    raise ValueError("unexpected send buffer allocation or expansion")
                changed += 1
            counts.append(active)
            sizes.append(initial)
            times.append(end - start)
            limited.append(blocked)
        result[idx] = (mib, changed, min(counts, default=None), min(sizes, default=None),
                       max(sizes, default=None), max(times, default=None),
                       statistics.median(limited) if limited else None)
    if samples:
        raise ValueError("unexpected send buffer trace")
    return result


def spread_stats(trials, windows, legs, growth, gaps, slots, traces):
    """Replay the single reservation per upload and check the sender's startup counters."""
    if gaps != {i: SPREAD[mode] for i, (mode, *_) in trials.items() if mode in SPREAD}:
        raise ValueError("wrong upload restart interval")
    result = {}
    for idx, gap in gaps.items():
        _, direction, _, flows = trials[idx]
        resumes, progress = [], []
        for i in stream_ids(direction):
            key = idx, i
            if flows[i, "client"][0] == "up":
                if key not in slots:
                    raise ValueError("missing upload restart")
                seq, volume, active, start, ready, due, actual = slots.pop(key)
                origin = round(windows[idx][i, "client"][0] * 1e6)
                sent, lost, _ = legs[key][1]
                if not (origin <= start <= origin + 150000 and start <= ready <= due <= actual <= due + 25000
                        and actual < origin + 500000 and volume == 1 << 20 and volume <= sent - lost
                        and 0 <= active <= (0 if direction == "up" else 8)):
                    raise ValueError("invalid bulk restart")
                resumes.append((seq, ready, start, active, due, actual))
                continue
            samples = traces.pop(key, [])
            if [s[0] for s in samples] != [*START_MS, 250, 500]:
                raise ValueError("incomplete sender startup trace")
            last = data = retries = accepted = 0
            for ms, us, cwnd, threshold, rtt, tx, lost, acked in samples:
                if not (last < us and 0 <= us - ms * 1000 <= 25000 and min(cwnd, threshold, rtt) > 0
                        and retries <= lost <= tx and data <= tx - lost and accepted <= acked <= tx - lost):
                    raise ValueError("inconsistent sender startup trace")
                last, data, retries, accepted = us, tx - lost, lost, acked
            if (us, cwnd, tx, lost) != (growth[key][0], growth[key][1], *growth[key][3:]):
                raise ValueError("sender trace disagrees with growth sample")
            progress.append(samples)
        previous = next_slot = 0
        waits = []
        for expected, (seq, ready, start, active, due, actual) in enumerate(sorted(resumes), 1):
            target = ready
            if gap and active == 8 and ready - start < 250000 and next_slot - ready <= 112000:
                target = max(ready, next_slot)
                next_slot = target + 1000 * gap
            if seq != expected or ready < previous or due != target:
                raise ValueError("incorrect bulk restart order or deadline")
            waits.append(actual - ready)
            previous = ready
        acked = [sum(s[-1] for s in point) for point in zip(*progress)]
        result[idx] = (gap, sum(d > r for _, r, _, _, d, _ in resumes), max(waits, default=0),
                       *(acked or (None,) * (len(START_MS) + 2)))
    if slots or traces:
        raise ValueError("unexpected bulk restart or sender trace")
    return result


def unsent_stats(trials, windows, legs, samples, choices):
    """Verify WAN readback and compute byte-weighted retransmission by interval."""
    result, policies = {}, {}
    for idx, (mode, direction, mib, flows) in trials.items():
        if mode not in UNSENT:
            continue
        if direction not in ("both", "up", "down8") or mib not in DURATIONS:
            raise ValueError("invalid WAN sampling workload")
        if mode in SKEW and direction == "up":
            raise ValueError("initial window comparison requires downloads")
        peak_lag = 0
        previous = {}
        values = []
        marks = dict.fromkeys(stream_ids(direction), UNSENT[mode])
        if mode in SOLO:
            for stream in marks:
                if (idx, stream) not in choices or (idx, stream, 500) not in samples:
                    raise ValueError("missing solo decision or first sample")
                policy, start, at, fresh, active, mark = choices.pop((idx, stream))
                origin = round(windows[idx][stream, "client"][0] * 1e6)
                tx, lost = samples[idx, stream, 500][-2:]
                if not (origin <= start <= origin + 150000 and 300000 <= at - start <= 325000
                        and 0 <= fresh <= tx - lost and active == (0 if direction == "up" else 8)):
                    raise ValueError("invalid solo decision timing, bytes or download count")
                change = policy == "auto" and not active and fresh >= 1 << 20
                if policy != SOLO[mode] or mark != (64 << 10 if change else marks[stream]):
                    raise ValueError("incorrect solo decision")
                marks[stream] = mark
            policies[idx] = SOLO[mode], sum(mark != UNSENT[mode] for mark in marks.values())
        for ms in UNSENT_MS:
            if ms == 9000 and mib != "timed10":
                values.extend((None, None, None, None))
                continue
            waiting = sent = retry = 0
            for stream in stream_ids(direction):
                key = idx, stream, ms
                if key not in samples:
                    raise ValueError("missing WAN socket sample")
                epoch, at, mark, queued, tx, lost = samples.pop(key)
                lag = at - epoch - 1000 * ms
                origin = round(windows[idx][stream, "client"][0] * 1e6)
                if epoch != origin or not 0 <= lag <= 25000 or mark != marks[stream]:
                    raise ValueError("incorrect WAN sample time or low-water mark")
                peak_lag = max(peak_lag, lag)
                before, retries = previous.get(stream, (0, 0))
                full, final, _ = legs[idx, stream][1]
                if not (retries <= lost <= final and queued >= 0 and
                        before - retries <= tx - lost <= full - final - queued):
                    raise ValueError("WAN sample disagrees with completed transfer")
                if flows[stream, "client"][0] == "up" and tx <= lost:
                    raise ValueError("missing WAN payload at sample time")
                waiting += queued
                sent += tx - before
                retry += lost - retries
                previous[stream] = tx, lost
            values.extend((waiting, sent, retry, round(100 * retry / sent, 6) if sent else None))
        result[idx] = peak_lag, *values
    if samples:
        raise ValueError("unexpected WAN socket sample")
    if choices:
        raise ValueError("unexpected solo decision")
    return result, policies


def leg_stats(legs, index, flows, streams, records, mib):
    if not legs:
        return (None,) * 8
    totals = []
    total_segments = 0
    for pos, direction in enumerate(("down", "up")):
        sent = resent = segments = 0
        for stream in streams:
            data, retrans, count = legs[index, stream][pos]
            payload = 0
            if flows[stream, "client"][0] == direction:
                payload = records[stream, "client"][1] * 65536 if records else int(mib) * 2**20
            if min(data, retrans, count) < 0 or data - retrans != payload or (not payload and data):
                raise ValueError("relay leg bytes differ from verified transfer")
            sent += data
            resent += retrans
            segments += count
        totals.extend((sent, resent, segments, round(100 * resent / sent, 6) if sent else None))
        total_segments += segments
    # The isolated router namespace has no other TCP senders.
    if total_segments != flows["retrans"]:
        raise ValueError("relay retransmissions differ from the router counter")
    return totals


def path_stats(trials, legs, queues):
    if not any(case[0] in PATH_FQ for case in trials.values()):
        if queues:
            raise ValueError("unexpected path queues")
        return {}
    devices = ("lan", "mape")
    if queues.keys() != {(i, dev, p) for i in trials for dev in devices for p in ("before", "after")}:
        raise ValueError("missing path queue snapshot")
    result = {}
    for idx, (mode, direction, _, _) in trials.items():
        counters, rates = [], []
        expected = PATH_FQ.get(mode, ("noqueue", "noqueue"))
        for pos, dev in enumerate(devices):
            before, after = (queues[idx, dev, phase] for phase in ("before", "after"))
            if before[:2] != after[:2] or before[0] != expected[pos]:
                raise ValueError("wrong or changed path queue")
            delta = [a - b for a, b in zip(after[2:], before[2:])]
            if min(delta) < 0:
                raise ValueError("decreasing path queue counter")
            counters.extend([before[0], *delta])
            payload = 0
            for family in (0, 1):
                # Even stream IDs use IPv4 inside the tunnel. LAN carries both families.
                group = [legs[idx, s][pos] for s in stream_ids(direction) if s % 2 == family]
                sent, retry = (sum(x[k] for x in group) for k in (0, 1))
                rates.append(round(100 * retry / sent, 6) if sent else None)
                if dev == "lan" or family == 0:
                    payload += sent - retry
            traffic = dev == "lan" or any(s % 2 == 0 for s in stream_ids(direction))
            if before[0] == "fq" and (delta[0] < payload or (traffic and not delta[1])):
                raise ValueError("FQ did not carry the expected traffic")
        result[idx] = (*counters, *rates)
    return result


def upload_stats(trials, legs, uploads, egress, wan_options):
    if not any(case[0] in BULK for case in trials.values()):
        if uploads or egress:
            raise ValueError("unexpected upload diagnostics")
        return {}
    if uploads.keys() != legs.keys() or egress.keys() != {(i, p) for i in trials for p in ("before", "after")}:
        raise ValueError("incomplete upload diagnostics")
    result = {}
    previous = (0, 0, 0, 0)
    for idx, (mode, direction, _, _) in trials.items():
        policy = BULK.get(mode, "all")
        tuned = 0
        marked = [0, 0]
        for stream in stream_ids(direction):
            # Use verified payload, not a port range or the requested direction.
            sent, resent, _ = legs[idx, stream][1]
            active = sent - resent >= 65536
            lowat = wan_options[idx][1] if policy == "all" or active else 0
            priority = int(policy == "prio" and active)
            if uploads[idx, stream] != (policy, lowat, priority):
                raise ValueError("unexpected upload socket options")
            tuned += int(lowat != 0)
            marked[stream % 2] += priority
        before, after = egress[idx, "before"], egress[idx, "after"]
        if any(b < p for b, p in zip(before, previous)):
            raise ValueError("WAN packet counters decreased between trials")
        previous = after
        delta = [a - b for a, b in zip(after, before)]
        for family in range(2):
            total, bulk = delta[2 * family:2 * family + 2]
            present = any(s % 2 == family for s in stream_ids(direction))
            # At least the handshake predates the 64 KiB threshold.
            if not 0 <= bulk <= total or (total > bulk) != present or bool(bulk) != bool(marked[family]):
                raise ValueError("WAN packet priority does not match upload sockets")
        result[idx] = (policy, tuned, sum(marked), *delta)
    return result


def link_deltas(lines, trials, wire):
    rounds = len(trials)
    frames, totals = [], [(0,) * 12]
    # init.sh prints the edge uplink then the core downlink, starting before trial 1.
    snapshots = []
    current = 0
    for pos, line in enumerate(lines):
        if line.startswith("CASE "):
            current += 1
        if line.startswith("qdisc tbf "):
            if pos + 1 == len(lines):
                raise ValueError("truncated TBF snapshot")
            match = re.match(r"\s*Sent (\d+) bytes (\d+) pkt \(dropped (\d+),", lines[pos + 1])
            if not match or len(snapshots) // 2 != current:
                raise ValueError("missing or misplaced TBF counters")
            sent, packets, dropped = map(int, match.groups())
            snapshots.append((line.split()[2], sent, dropped))
            frames.append(packets)
        if line.startswith("WIRE_TOTAL "):
            _, idx, *values = line.split()
            if (not wire or idx != str(current) or current != len(totals)
                    or len(snapshots) != 2 * (current + 1) or len(values) != 12):
                raise ValueError("unexpected wire counters")
            totals.append(tuple(map(int, values)))
    if wire and (len(totals) != rounds + 1 or any(frames[:2])):
        raise ValueError("missing wire counters or nonempty initial links")
    if len(snapshots) != 2 * (rounds + 1) or snapshots[0][0] == snapshots[1][0]:
        raise ValueError("missing simulated links")
    result, costs = {}, {}
    for i in range(1, rounds + 1):
        delta, cost = [], []
        for k in (2 * i, 2 * i + 1):
            handle, sent, lost = snapshots[k]
            old, base, drops = snapshots[k - 2]
            if handle != old or sent <= base or lost < drops:
                raise ValueError("changed link or inconsistent TBF counters")
            delta.extend((sent - base, lost - drops))
            if wire:
                j = 6 * (k % 2)
                raw, charged, count, inner, native, invalid = (
                    totals[i][p] - totals[i - 1][p] for p in range(j, j + 6))
                # On these two 192.0.2.x IPIP endpoints Linux 6.12 counts
                # 48 bytes for each repeated inner header. IPv4 + TCP
                # occupies 40 bytes plus 12 when timestamps are negotiated.
                inner_delta = 40 + 12 * STAMPS.get(trials[str(i)][0], 1) - 48
                if (raw != sent - base or count != frames[k] - frames[k - 2] or invalid
                        or min(inner, native) < 0 or inner + native >= count
                        or charged != raw + 24 * count + inner_delta * inner):
                    raise ValueError("inconsistent wire bytes, GSO segments or header sizes")
                cost.extend((charged, count, inner, native))
        result[str(i)] = delta
        if wire:
            costs[str(i)] = cost
    return result, snapshots, costs


def batch_stats(trials, lines, ack_samples, batch_flags, crest_iw, family_iw):
    expected = {i: batch_flags.get(i, BATCH.get(t[0], 65535)) for i, t in trials.items()}
    flight = any(t[0] in FLIGHT for t in trials.values())
    active = flight or any(t[0] in BATCH for t in trials.values())
    cwnds = {}
    counters, samples = {}, {}
    current = 0
    for line in lines:
        if line.startswith("CASE "):
            current += 1
        if line.startswith("CWND "):
            _, port, value = line.split()
            key = str(current), int(port)
            if not flight or key in cwnds:
                raise ValueError("unexpected WAN initial congestion window")
            cwnds[key] = int(value)
            continue
        if not line.startswith(("BATCH ", "START_RTT ")):
            continue
        kind, idx, *args = line.split()
        if not active or idx != str(current):
            raise ValueError("misplaced batch measurement")
        if kind == "BATCH":
            dev, phase, size, segs, sent, packets = args
            key = idx, dev, phase
            if (key in counters or int(size) != 65536 or int(segs) != expected[idx]
                    or min(int(sent), int(packets)) < 0):
                raise ValueError("invalid GSO settings or counters")
            counters[key] = int(sent), int(packets)
        else:
            stream, count, total, peak = map(int, args)
            key = idx, stream
            if key in samples or key not in ack_samples:
                raise ValueError("unexpected startup sample")
            _, n, full, high = ack_samples[key]
            if trials[idx][2] in DURATIONS:
                if not (0 < count <= n and 0 < peak <= high and peak <= total <= min(full, peak * count)):
                    raise ValueError("invalid startup RTT")
            elif (count, total, peak) != (0, 0, 0):
                raise ValueError("startup RTT outside timed transfer")
            samples[key] = count, total, peak
    if not active:
        return {}
    if samples.keys() != ack_samples.keys():
        raise ValueError("missing startup RTT")
    result = {}
    for idx, (mode, direction, _, _) in trials.items():
        values = [expected[idx]]
        for dev in ("wan", "mape"):
            before = counters.pop((idx, dev, "before"), None)
            after = counters.pop((idx, dev, "after"), None)
            if not before or not after or any(a < b for a, b in zip(after, before)):
                raise ValueError("missing or decreasing transmit counters")
            sent, packets = (a - b for a, b in zip(after, before))
            if sent < packets or (not packets and (sent or dev != "mape" or direction != "solo6")):
                raise ValueError("inconsistent transmit counters")
            values.extend((sent, packets))
        startup = [v for (r, _), v in samples.items() if r == idx and v[0]]
        if startup:
            count, total, peak = zip(*startup)
            values.extend((sum(count), round(sum(total) / sum(count), 3), max(peak)))
        else:
            values.extend((0, None, None))
        initial = crest_iw.get(idx, FLIGHT.get(mode, 10)) if flight else None
        pair = family_iw.get(idx, (initial, initial))
        if flight:
            for stream in stream_ids(direction):
                port = 5100 + int(idx) * 16 + stream
                if cwnds.pop((idx, port), None) != pair[stream % 2]:
                    raise ValueError("missing or incorrect initial WAN congestion window")
        result[idx] = [*values, pair[0] if pair[0] == pair[1] else None]
    if cwnds:
        raise ValueError("extra WAN congestion window measurements")
    if counters:
        raise ValueError("extra transmit measurements")
    return result


DELAY_FIELDS = ("delay8_enabled", "delay8_up_selections", "delay8_up_delayed", "delay8_up_held")
LAUNCH_FIELDS = ("launch_enabled", "launch_samples", "launch_delayed", "launch_early_exits")
EASE_FIELDS = ("easeup_enabled", "easeup_samples", "easeup_delayed", "easeup_paced")
ROUNDS_FIELDS = ("rounds_enabled", "rounds_samples", "rounds_different", "rounds_changed")
RTTDIP_FIELDS = ("rttdip_enabled", "rttdip_timers", "rttdip_eligible", "rttdip_shortened")
EARLYUP_FIELDS = ("earlyup_enabled", "earlyup_selections", "earlyup_375_749us", "earlyup_held")
BUFFER20_FIELDS = ("buffer20_enabled", "buffer20_cruise_checks", "buffer20_eligible", "buffer20_applied")
RAMPBACK_FIELDS = ("rampback_enabled", "rampback_cruise_checks", "rampback_eligible", "rampback_applied",
                   "rampback_full_checks", "rampback_taper_checks", "rampback_taper_eligible",
                   "rampback_normal_checks")
SOFTDOWN_FIELDS = ("softdown_enabled", "softdown_selections", "softdown_eligible", "softdown_applied",
                   "drain_intervals", "drain_loss_intervals", "other_intervals", "other_loss_intervals")
RTTDIP_WINDOWS = ((4500, 5000), (5000, 5500), (5200, 5400), (5500, 6000))
RTTDIP_RATES = tuple(f"sim_{direction}_{a}_{b}ms_Gbps" for direction in ("up", "down")
                     for a, b in RTTDIP_WINDOWS)
QUEUE_FIELDS = ("queue8_enabled", "queue8_cruise_selections", "queue8_cruise_delayed", "queue8_cruise_eased")
BURST_FIELDS = ("burst8_peak_drops_5ms", "burst8_peak_end_ms", "burst8_up_prior_drops",
                "burst8_up_prior_max_bytes", "burst8_down_before_Gbps", "burst8_down_after_Gbps",
                "burst8_onset_end_ms", "burst8_onset_up_prior_drops", "burst8_onset_up_prior_max_bytes",
                "burst8_onset_down_before_Gbps", "burst8_onset_down_after_Gbps", "burst8_onset_down_later_Gbps",
                "burst8_control_up_drops", "burst8_control_up_max_bytes")


def rttdip_rates(traces, idx):
    """Use the validated 5 ms link samples, independent of the kernel switch."""
    rates = []
    for dev in ("u", "d"):
        rows = traces[idx, dev]
        for start, stop in RTTDIP_WINDOWS:
            a, b = rows[(start - 500) // 5], rows[(stop - 500) // 5]
            elapsed = ((b[1] - a[1]) + (b[2] - a[2])) / 2
            rates.append(round((b[3] - a[3]) * 8e-9 / elapsed, 4))
    return tuple(rates)


SMOOTH8_FIELDS = ("smooth8_step_KiB", "smooth8_deferred_ticks", "smooth8_peak_step_KiB", "smooth8_last_step_KiB")
EVEN8_FIELDS = ("even8_enabled", "even8_eligible", "even8_held")
FDWARM_FIELDS = ("fdwarm_enabled", "fd_slots_before", "fd_slots_after", "fdwarm_us")


def drain_intervals(up, down, epoch):
    """Count fresh downlink loss with and without a preceding uplink backlog drop."""
    counts = [0, 0, 0, 0]
    # Each interval ends at j. Require 20 ms without loss before its start.
    # Leave 5 ms between the last uplink reading and the start of the bin.
    for j in range(5, len(down)):
        if down[j - 5][4] != down[j - 1][4]:
            continue
        before, after = up[j - 4], up[j - 2]
        if any(round(row[2] * 1e9) >= round(epoch * 1e9) + (row[0] + 2) * 1000000
               for row in (before, after, down[j - 5], down[j - 1], down[j])):
            continue
        pos = 0 if before[5] >= 1000000 and after[5] < 250000 else 2
        counts[pos] += 1
        counts[pos + 1] += down[j][4] > down[j - 1][4]
    return tuple(counts)


GRO_TIMES = (100, 175, 250, 500)
GRO_FIELDS = ("wan_gro", *(f"down_{field}_{ms}ms" for ms in GRO_TIMES
                          for field in ("retrans_flows", "retrans_segments", "dsack_dups", "reord_seen")))


def pacing_shift_stats(kernel, trials, records):
    """Cross-check the guest readbacks against cumulative WAN BBR counters."""
    if kernel != SHIFT_KERNEL:
        if records:
            raise ValueError("unexpected WAN pacing shift")
        return {}
    if len(trials) < 3 or len(records) != 3 * (len(trials) - 1):
        raise ValueError("missing WAN pacing shift records")
    width = len(records[0])
    if width not in (8, 15) or any(len(row) != width for row in records):
        raise ValueError("mixed WAN pacing shift formats")
    previous = (0, 0, 0, 0)
    start_previous = (0,) * 5
    result = {}
    for i in range(2, len(trials) + 1):
        idx = str(i)
        offset = 3 * (i - 2)
        before, after, reset = records[offset:offset + 3]
        shift = before[2]
        if (shift not in ("9", "10", "12", "13") or before[:4] != [idx, "before", shift, shift]
                or after[:4] != [idx, "after", shift, shift] or reset[:4] != [idx, "reset", shift, "10"]
                or tuple(map(int, before[4:8])) != previous or reset[4:8] != after[4:8]):
            raise ValueError("inconsistent WAN pacing shift readback")
        current = tuple(map(int, after[4:8]))
        sockets, calls, segs, errors = (a - b for a, b in zip(current, previous))
        if sockets != 16 or errors or calls <= 0 or not calls <= segs <= calls * 65535:
            raise ValueError("incorrect WAN pacing shift counters")
        start_mib = None
        delta = (None,) * 5
        if width == 15:
            cap = before[8]
            if (shift != "10" or cap not in ("0", "2", "16") or before[8:10] != [cap, cap]
                    or after[8:10] != [cap, cap] or reset[8:10] != [cap, "0"]
                    or tuple(map(int, before[10:])) != start_previous or reset[10:] != after[10:]):
                raise ValueError("inconsistent WAN startup readback")
            start_mib = int(cap)
            snapshot = tuple(map(int, after[10:]))
            delta = tuple(a - b for a, b in zip(snapshot, start_previous))
            entered, restored, active, first, last = delta
            # Eight upload sockets. Allow for the gap between TSO decisions.
            if start_mib:
                bound = start_mib << 20
                if (entered != 8 or restored != 8 or not 8 <= active < calls
                        or not 8 * 65536 <= first < 8 * bound
                        or not 8 * bound <= last < 8 * (bound + (1 << 20))):
                    raise ValueError("incorrect WAN startup transitions")
            elif any(delta):
                raise ValueError("unexpected WAN startup activity")
            start_previous = snapshot
        result[idx] = (int(shift), start_mib, calls, segs, *delta)
        previous = current
    return result


def gro_stats(settings, records, traces, totals, wan_rps, gro_list, family_iw, leads, shifts):
    """Use the same sender TCP_INFO snapshots as STARTFLOW, before spread_stats consumes them."""
    if records.keys() != {(idx, stream) for idx in settings for stream in range(8, 16)}:
        raise ValueError("missing or unexpected WAN GRO sender trace")
    result = {}
    for idx, enabled in settings.items():
        sums = {ms: [0, 0, 0, 0] for ms in GRO_TIMES}
        for stream in range(8, 16):
            key = idx, stream
            series = records[key]
            if [s[0] for s in series] != [*START_MS, 250, 500] or len(series) != len(traces[key]):
                raise ValueError("incomplete WAN GRO sender trace")
            last = dup = seen = 0
            for (ms, us, retrans, dsack, reorder), snapshot in zip(series, traces[key]):
                if (snapshot[:2] != (ms, us) or not last <= retrans <= totals[key]
                        or bool(retrans) != bool(snapshot[6]) or dsack < dup or reorder < seen):
                    raise ValueError("inconsistent WAN GRO sender trace")
                last, dup, seen = retrans, dsack, reorder
                if ms in sums:
                    sums[ms][0] += int(retrans > 0)
                    sums[ms][1] += retrans
                    sums[ms][2] += dsack
                    sums[ms][3] += reorder
        result[idx] = (enabled, *(value for ms in GRO_TIMES for value in sums[ms]),
                       wan_rps.get(idx), gro_list.get(idx), *family_iw.get(idx, (None, None)), leads.get(idx),
                       *shifts.get(idx, (None,) * 9))
    return result


CREST_FIELDS = tuple(f"crest8_{dev}_{name}" for dev in ("up", "down")
                     for name in ("first_drop_end_ms", "drops_100_250", "peak_backlog_B", "late", "max_lag_us"))


def crest_stats(flags, traces, lines):
    """Keep delayed reads, but report their lag and bracket the first observed increase."""
    if traces.keys() != {(idx, dev) for idx in flags for dev in ("u", "d")}:
        raise ValueError("missing or unexpected startup link trace")
    if not flags:
        return {}
    anchors = {}
    for line in lines:
        if line.startswith("START_LINK "):
            _, idx, dev, ms, epoch, begin, end, sent, lost = line.split()
            anchors[idx, dev[0], int(ms)] = float(epoch), float(begin), float(end), int(sent), int(lost)
    result = {}
    for idx in flags:
        values = []
        for dev in ("u", "d"):
            rows = traces[idx, dev]
            if len(rows) != 151:
                raise ValueError("incomplete startup link trace")
            epoch = anchors[idx, dev, 100][0]
            previous, sent, lost = epoch, 0, 0
            first = None
            lag = []
            for i, (ms, begin, end, size, drops, backlog) in enumerate(rows):
                due = epoch + ms / 1000
                if (ms != 100 + i or not max(previous, due - 1e-6) <= begin <= end <= due + 0.025
                        or size < sent or drops < lost or backlog < 0
                        or (ms % 25 == 0 and anchors.get((idx, dev, ms)) != (epoch, begin, end, size, drops))):
                    raise ValueError("inconsistent startup link trace")
                if i and first is None and drops > lost:
                    first = ms
                lag.append(round((end - due) * 1e6, 3))
                previous, sent, lost = end, size, drops
            values.extend((first, lost - rows[0][4], max(r[5] for r in rows),
                           sum(us >= 1000 for us in lag), max(lag)))
        result[idx] = tuple(values)
    return result


def burst_stats(flags, traces, links, lines, snapshots):
    """Compare loss onset and the largest burst with disjoint nominal 20 ms windows."""
    if traces.keys() != {(idx, dev) for idx in flags for dev in ("u", "d")}:
        raise ValueError("missing or unexpected duplex trace")
    if not flags:
        return {}
    anchors = {}
    for line in lines:
        if line.startswith(("METER ", "START_LINK ")):
            tag, idx, dev, offset, epoch, begin, end, size, drops = line.split()
            ms = int(offset) * (1000 if tag == "METER" else 1)
            anchors[idx, dev[0], ms] = float(epoch), float(begin), float(end), int(size), int(drops)
    result = {}
    for idx in flags:
        for ms, *reading in links[idx]:
            anchors[idx, "d", ms] = tuple(reading)
        for pos, dev in enumerate(("u", "d")):
            rows = traces[idx, dev]
            if len(rows) != 1881:
                raise ValueError("incomplete duplex trace")
            epoch = anchors[idx, dev, 500][0]
            previous, sent, lost = epoch, 0, 0
            for i, (ms, begin, end, size, drops, backlog) in enumerate(rows):
                due = epoch + ms / 1000
                anchor = anchors.get((idx, dev, ms))
                if (ms != 500 + i * 5 or not max(previous, due - 1e-6) <= begin <= end <= due + 0.025
                        or size < sent or drops < lost or backlog < 0
                        or (anchor and anchor != (epoch, begin, end, size, drops))):
                    raise ValueError("inconsistent duplex trace")
                previous, sent, lost = end, size, drops
            _, total, dropped = snapshots[2 * int(idx) + pos]
            if sent > total or lost > dropped:
                raise ValueError("duplex counters exceed link totals")

        up, down = traces[idx, "u"], traces[idx, "d"]
        jumps = [b[4] - a[4] for a, b in zip(down, down[1:])]
        peak = max(jumps)
        i = jumps.index(peak) + 1
        # The largest burst can be a consequence of earlier loss. Also
        # locate the first loss following 200 clear bins in this trace.
        onset = next((j for j in range(201, len(down))
                      if down[j][4] > down[j - 1][4] == down[j - 201][4]), None)

        def rate(a, b):
            elapsed = ((b[1] - a[1]) + (b[2] - a[2])) / 2
            return round((b[3] - a[3]) * 8e-9 / elapsed, 4)

        def upstream(j):
            return up[j - 2][4] - up[j - 6][4], max(row[5] for row in up[j - 6:j - 1])

        def timely(rows):
            return all(row[2] < epoch + (row[0] + 5) / 1000 for row in rows)

        def around(j):
            # Leave a 5 ms gap on both sides. Exclude incomplete windows
            # and reads delayed into the following bin.
            if (j is None or j < 6 or j + 5 >= len(down)
                    or not timely(up[j - 6:j - 1] + down[j - 6:j + 6])):
                return (None,) * 4
            return (*upstream(j), rate(down[j - 6], down[j - 2]), rate(down[j + 1], down[j + 5]))

        first = around(onset)
        later = control_loss = control_queue = None
        if first[0] is not None:
            if onset + 9 < len(down) and timely(down[onset + 6:onset + 10]):
                later = rate(down[onset + 5], down[onset + 9])
            # Same 20 ms window 500 ms earlier, inside the quiet second.
            if timely(up[onset - 106:onset - 101]):
                control_loss, control_queue = upstream(onset - 100)
        result[idx] = (peak, down[i][0] if peak else None, *around(i if peak else None),
                       down[onset][0] if onset else None, *first, later, control_loss, control_queue)
    return result


CROSS8_FIELDS = ("cross8_reduced_KiB", "cross8_tick_us", "cross8_next4_Gbps",
                 "cross8_link_start_ms", "cross8_next1s_drops", "cross8_first_fall_sample",
                 "cross8_fall_span_ms", "cross8_prior_drops", "cross8_fall_drops", "cross8_after_drops")


def crossing_loss(samples, ticks, records):
    """Bracket the first 1 Gbit/s dip and keep adjacent complete seconds separate."""
    for n in range(2, len(samples) + 1):
        previous, current = samples[n - 2:n]
        if 8 * (previous[3] * current[2] - current[3] * previous[2]) < 1000 * previous[2] * current[2]:
            continue
        # Monotonic tick times are truncated to microseconds. Exclude
        # counter queries that overlap either end of the relay interval.
        start, end = ticks[n - 1][0], ticks[n][1]
        left = max((i for i, row in enumerate(records) if row[3] * 1e6 + 1 < start), default=-1)
        right = next((i for i, row in enumerate(records) if row[2] * 1e6 > end + 1), len(records))
        if left < 5 or right + 5 >= len(records):
            return n, None, None, None, None
        a, b, c, d = (records[i][5] for i in (left - 5, left, right, right + 5))
        return n, records[right][0] - records[left][0], b - a, c - b, d - c
    return (None,) * 5


def cross_stats(coasting, checks, ticks, links, lines, snapshots, burst):
    """Match the first fast relay interval to subsequent downlink counter reads."""
    expected = set(coasting) if burst or any(v[0] == 7 for v in coasting.values()) else set()
    if ticks.keys() != expected or links.keys() != expected:
        raise ValueError("incomplete or unexpected first crossing trace")
    if not expected:
        return {}
    meters = {}
    for line in lines:
        if line.startswith(("METER ", "START_LINK ")):
            tag, idx, dev, offset, epoch, begin, end, size, drops = line.split()
            if dev == "downlink":
                ms = int(offset) * (1000 if tag == "METER" else 1)
                meters[idx, ms] = float(epoch), float(begin), float(end), int(size), int(drops)
    result = {}
    for idx in expected:
        _, first, window = coasting[idx][:3]
        records = links[idx]
        samples = ticks[idx]
        if len(samples) != len(checks[idx]) + 1 or len(records) != 47:
            raise ValueError("missing first crossing samples")
        # These three standard snapshots are independently checked by steady_stats.
        epoch, _, _, sent, lost = meters[idx, 500]
        for n, (ms, origin, begin, end, size, drops) in enumerate(records):
            due = epoch + ms / 1000
            if (ms != 600 + n * 200 or origin != epoch or not due - 1e-6 <= begin <= end <= due + 0.025
                    or size <= sent or drops < lost or (ms in (2000, 9000)
                    and meters[idx, ms] != (origin, begin, end, size, drops))):
                raise ValueError("inconsistent downlink crossing counters")
            sent, lost = size, drops
        _, total, dropped = snapshots[2 * int(idx) + 1]
        if sent > total or lost > dropped:
            raise ValueError("crossing counters exceed downlink totals")
        origin_us = round(epoch * 1e6)
        for n, (begin, end) in enumerate(samples):
            if not origin_us <= begin <= end <= min(begin + 25000, origin_us + 10000000):
                raise ValueError("invalid crossing timestamp")
            if n and abs(begin - samples[n - 1][0] - checks[idx][n - 1][2]) > 25000:
                raise ValueError("crossing clock and relay intervals disagree")
        # Count only complete observations after the update. Skip the link
        # interval containing the change, even when the setting did not change.
        change = 0
        tick = rate = start = loss = None
        if first is not None and 2176 <= window <= 2432:
            change = window - checks[idx][first - 1][6]
            finish = samples[first][1]
            tick = finish - origin_us
            following = checks[idx][first:first + 4]
            if len(following) == 4:
                rate = sample_rate(following)
            for n, rec in enumerate(records[:-5]):
                if rec[2] * 1e6 > finish + 1:
                    start, loss = rec[0], records[n + 5][5] - rec[5]
                    break
        result[idx] = (change, tick, rate, start, loss, *crossing_loss(checks[idx], samples, records))
    return result


def steady_stats(trials, lines, windows, early, snapshots, wan_options):
    active = any(mode in FINE for mode, *_ in trials.values())
    timing = any(mode in ACK_TIMING for mode, *_ in trials.values())
    offsets = START_MS if any(mode in SYN_WINDOW for mode, *_ in trials.values()) else ()
    slack, meters, blocks, received, losses = {}, {}, {}, {}, {}
    current = 0
    for line in lines:
        if line.startswith("CASE "):
            current += 1
        if not line.startswith(("SLACK ", "STEADY ", "METER ", "START_LINK ")):
            continue
        kind, idx, *args = line.split()
        if not active or idx != str(current):
            raise ValueError("misplaced steady measurement")
        if kind == "SLACK":
            dev, value = args
            key, target = (idx, dev), slack
        elif kind == "STEADY":
            stream, role, count = args
            key, target, value = (idx, int(stream), role), blocks, int(count)
        else:
            dev, offset, epoch, begin, end, sent, lost = args
            if int(offset) not in ((*offsets, 250, 500) if kind == "START_LINK" else (2, 9)):
                raise ValueError("invalid simulated link offset")
            ms = int(offset) if kind == "START_LINK" else int(offset) * 1000
            key, target = (idx, dev, ms), meters
            value = float(epoch), float(begin), float(end), int(sent), int(lost)
        if key in target:
            raise ValueError("duplicate steady measurement")
        target[key] = value
    if not active:
        return {}, {}, {}, {}

    result, start_drops = {}, {}
    for idx, (mode, direction, mib, flows) in trials.items():
        delay = 1 if mode in FINE else 10
        queues = (wan_options[idx][0], *PATH_FQ.get(mode, ("noqueue", "noqueue")))
        for dev, queue in zip(("wan", "lan", "mape"), queues):
            if queue == "fq" and slack.pop((idx, dev), None) != f"{delay}us":
                raise ValueError("incorrect FQ timer slack")
        if queues[0] == "fq":
            result[idx] = (delay, *([None] * 7))
        if mib != "timed10":
            continue
        ids = stream_ids(direction)
        epoch = windows[idx][ids[0], "client"][0]
        payload, links, initial, error, drops, detail = [], [], [], 0, [], []
        for pos, (way, role) in enumerate((("up", "server"), ("down", "client"))):
            counts = []
            for stream in ids:
                if flows[stream, "client"][0] != way:
                    continue
                key = idx, stream, role
                n = blocks.pop(key, -1)
                if not 0 <= n <= windows[idx][stream, role][1] - early[key][1]:
                    raise ValueError("missing or invalid steady payload")
                counts.append(n)
                if role == "client":
                    received[idx, stream] = n
            payload.append(round(sum(counts) * 65536 * 8e-9 / 7, 4) if counts else None)
            # Both TBFs also carry ACKs. Check absolute counters against tc -s
            # before and after this round, including rounds with no app data.
            k = 2 * int(idx) + pos
            samples = []
            for offset in ((*offsets, 250, 500, 2000, 9000) if timing else (2000, 9000)):
                key = idx, way + "link", offset
                if key not in meters:
                    raise ValueError("missing simulated link sample")
                origin, begin, end, sent, lost = meters.pop(key)
                due = epoch + offset / 1000
                if origin != epoch or not due - 1e-6 <= begin <= end <= due + 0.025:
                    raise ValueError("unsynchronised simulated link sample")
                error = max(error, end - due)
                samples.append(((begin + end) / 2, sent, lost))
            (t0, a, b), (t1, c, d) = samples[-2:]
            if timing:
                _, sent, lost = snapshots[k - 2]
                for _, size, count in samples[:-2]:
                    if not (sent <= size <= a and lost <= count <= b):
                        raise ValueError("inconsistent startup TBF counters")
                    sent, lost = size, count
                drops.extend(s[2] - snapshots[k - 2][2] for s in samples[-4:-2])
                detail.extend(s[2] - snapshots[k - 2][2] for s in samples[:-4])
            if not (snapshots[k - 2][1] <= a < c <= snapshots[k][1] and
                    snapshots[k - 2][2] <= b <= d <= snapshots[k][2]):
                raise ValueError("inconsistent steady TBF counters")
            initial.append(b - snapshots[k - 2][2])
            links.extend((round((c - a) * 8e-9 / (t1 - t0), 4), d - b))
        if timing:
            losses[idx] = (*drops, *detail)
        start_drops[idx] = tuple(initial)
        result[idx] = (delay if queues[0] == "fq" else None, *payload, *links, round(error * 1e6, 3))
    if slack or meters or blocks:
        raise ValueError("unexpected steady measurements")
    return result, start_drops, received, losses


def stamp_stats(trials, lines):
    result, peers = {}, {}
    current, setting = 0, None
    for line in lines:
        if line.startswith("CASE "):
            current += 1
        if not line.startswith("STAMP_"):
            continue
        tag, idx, *args = line.split()
        if idx != str(current) or idx not in trials or idx in result:
            raise ValueError("misplaced timestamp sample")
        mode, direction, duration, _ = trials[idx]
        if mode not in STAMPS or direction not in ("up", "down8", "both") or duration not in DURATIONS:
            raise ValueError("unexpected timestamp trial")
        enabled = STAMPS[mode]
        if tag == "STAMP_SETTING":
            if setting is not None or args != [str(enabled)]:
                raise ValueError("incorrect router timestamp setting")
            setting = idx
        elif setting != idx:
            raise ValueError("missing router timestamp setting")
        elif tag == "STAMP_PEER":
            stream, side, options, mss, adv = args
            key = int(stream), side
            flags = int(options)
            if key in peers or not 0 <= flags <= 255 or (flags & 7) != 6 + enabled:
                raise ValueError("duplicate peer or unexpected timestamps/SACK/window scale")
            # IPv4 on the WAN leg has 40 fewer bytes due to MAP-E.
            base = 1440 if key[0] % 2 else (1420 if side == "server" else 1460)
            if int(mss) != base - 12 * enabled or adv != mss:
                raise ValueError("incorrect peer data MSS")
            peers[key] = int(mss)
        elif tag == "STAMP_RESTORED":
            streams = stream_ids(direction)
            if args != ["1"] or peers.keys() != {(s, p) for s in streams for p in ("server", "client")}:
                raise ValueError("missing timestamp peers or router restore")
            result[idx] = (enabled, len(peers), peers[streams[0], "server"], peers[streams[1], "server"])
            setting, peers = None, {}
        else:
            raise ValueError("unknown timestamp sample")
    if result.keys() != {i for i, (mode, *_) in trials.items() if mode in STAMPS}:
        raise ValueError("incomplete timestamp comparison")
    return result


def syn_window_stats(trials, lines, downloads):
    active = any(t[0] in SYN_WINDOW for t in trials.values())
    current, routes, initial = 0, {}, {}
    for line in lines:
        if line.startswith("CASE "):
            current += 1
        if not line.startswith(("SYN_OPTIONS ", "SYN_WND ")):
            continue
        tag, idx, *args = line.split()
        if not active or idx != str(current):
            raise ValueError("unexpected initial window sample")
        if tag == "SYN_OPTIONS":
            if idx in routes or tuple(map(int, args)) != SYN_WINDOW.get(trials[idx][0], (0, 0)):
                raise ValueError("incorrect initrwnd policy")
            routes[idx] = tuple(map(int, args))
        else:
            stream, wnd, mss, scale = map(int, args)
            if idx not in routes or (idx, stream) in initial:
                raise ValueError("duplicate or misplaced initial window")
            segments = routes[idx][stream % 2]
            # Observe the third handshake packet at the sender before writing data.
            advertised_mss = 1440 if stream % 2 else 1420
            if mss != advertised_mss - 12 * STAMPS.get(trials[idx][0], 1) or scale != 10:
                raise ValueError("wrong MSS or receive window scale")
            unit = 1 << scale
            # Fresh active opens use the advertised MSS before timestamp options.
            expected = ((segments * advertised_mss + unit - 1) // unit * unit) if segments else 65536
            if wnd != expected:
                raise ValueError(f"unexpected pre-write window {line}")
            initial[idx, stream] = wnd
    if active and routes.keys() != trials.keys():
        raise ValueError("missing initrwnd policy")
    result = {}
    for idx, (mode, direction, mib, _) in trials.items():
        if not active or mib not in DURATIONS:
            continue
        if direction == "up" and (mode in UNSENT or mode == "basepc"):
            result[idx] = (*routes[idx], None, None)
            continue
        by_family = [[], []]
        for stream in stream_ids(direction):
            if (idx, stream) in downloads:
                by_family[stream % 2].append(initial.pop((idx, stream), None))
        if any(not values or None in values for values in by_family):
            raise ValueError("missing pre-write window")
        result[idx] = (*routes[idx], *(statistics.median(v) for v in by_family))
    if initial:
        raise ValueError("unexpected pre-write windows")
    return result


RECOVERY_FIELDS = ("recovery_traces", "recovery_events", "recovery_by_100ms",
                   "recovery_by_500ms", "recovery_by_1s", "recovery_repeated_1s")


PHASE_FIELDS = ("phase8_spacing_us", "phase8_batches", "phase8_min_span_us", "phase8_max_span_us")


def phase_stats(idx, spacing, updates, ticks, checks):
    # Reconstruct the changed windows from independently validated LIFT writes.
    expected = []
    prior = 0
    for sample in checks[:6]:
        _, n, _, _, _, _, size, writes = sample
        if writes != prior:
            expected.append((n, size))
        prior = writes
    if [(r[0], r[1]) for r in updates] != expected:
        raise ValueError("missing or extra early socket write batch")
    # The paired mode waits only before sockets 3, 5 and 7.
    group = 2 if spacing == 1000 else 1
    spans = []
    for n, _, *stamps in updates:
        start, end = ticks[n]
        if (len(stamps) != 8 or stamps[0] < start or stamps[-1] > end
                or any(b - a < (spacing if i % group == 0 else 0)
                       for i, (a, b) in enumerate(zip(stamps, stamps[1:]), 1))):
            raise ValueError("incorrect early socket write spacing in trial " + idx)
        spans.append(stamps[-1] - stamps[0])
    return spacing, len(spans), min(spans, default=None), max(spans, default=None)


FRONT_DIAL_FIELDS = ("front8_gap_us", "front8_last_slot_ms", "front8_mean_down_accept_ms",
                     "front8_nanosleep", "front8_median_lag_us", "front8_max_lag_us")


def front_dial_stats(idx, records, accepts, windows, expected_timer=None):
    # Replay the monotonic reservation times in ns. Timers may run late,
    # so measure actual acceptance independently at the remote sockets.
    if len(records) != 16:
        raise ValueError("incomplete WAN reservation trace")
    gap = records[0][0]
    previous = due = 0
    late = []
    previous_fire = 0
    for i, (us, ticket, arrived, slot, *timer) in enumerate(records):
        if (us != gap or ticket != i or arrived < previous or (i == 0 and arrived)
                or arrived - previous >= 30_000_000 or slot != max(arrived, due)):
            raise ValueError("invalid initial WAN reservation in trial " + idx)
        if timer:
            method, fired = timer
            if method != expected_timer or fired < max(previous_fire, slot):
                raise ValueError("invalid WAN dispatch timestamp in trial " + idx)
            previous_fire = fired
            late.append((fired - slot) / 1000)
        previous = arrived
        due = slot + (gap if i < 4 else 1000) * 1000
    start = windows[idx][8, "client"][0]
    mean_ms = sum(accepts[idx, s] - start for s in range(8, 16)) * 1000 / 8
    timer_stats = (expected_timer, round(statistics.median(late), 4), max(late)) if late else (None,) * 3
    return gap, round(slot / 1e6, 6), round(mean_ms, 6), *timer_stats


PICK_FIELDS = ("pick8_enabled", "pick8_promotions", "pick8_max_deferral", "pick8_max_head_us",
               "pick8_bulk_first8", "pick8_down_first8", "pick8_accepted_down_first8")


def pick_stats(index, records, accept_times):
    # Replay admission order from the queue depth and LAN byte-count masks.
    if len(records) != 16 or len({r[0] for r in records}) != 16:
        raise ValueError("missing or duplicate dial selection")
    enabled = records[0][1]
    pending = []
    admitted = promoted = lag = oldest = bulk_first = down_first = 0
    for seq, (port, policy, turn, ticket, depth, mask, age) in enumerate(records):
        stream = port - 5100 - 16 * int(index)
        if (stream not in range(16) or policy != enabled or enabled not in (0, 1, 2) or turn != seq
                or not 1 <= depth <= 16 - seq or depth < len(pending)
                or not 0 <= mask < 1 << min(6, depth) or age < 0):
            raise ValueError("invalid dial queue sample")
        pending.extend(range(admitted, seq + depth))
        admitted = seq + depth
        at = 0
        if enabled and seq - pending[0] < 4 and age < 29000:
            want_bulk = (seq % 3 != 0) == (enabled == 1)
            at = next((i for i in range(min(depth, 6)) if bool(mask & (1 << i)) == want_bulk), 0)
        if ticket != pending.pop(at) or seq - ticket > 4:
            raise ValueError("incorrect WAN dial selection")
        promoted += at != 0
        lag = max(lag, seq - ticket)
        oldest = max(oldest, age)
        if seq < 8:
            bulk_first += bool(mask & (1 << at))
            down_first += stream >= 8
    accepted = sorted(range(16), key=lambda stream: accept_times[index, stream])
    return enabled, promoted, lag, oldest, bulk_first, down_first, sum(s >= 8 for s in accepted[:8])


def recovery_stats(rounds, samples, traces, downloads, windows):
    # Observe the first new retransmission after 200 ms without one at a
    # sustained rate. Compare disjoint 100 ms blocks within that stream.
    def rate(points, end):
        a, b = points[end - 4], points[end]
        return (b[-1] - a[-1]) * 8 / (b[1] - a[1])  # Mb/s

    if samples.keys() != {(i, s) for i in rounds for s in range(8, 16)}:
        raise ValueError("missing or unexpected recovery traces")
    result = {}
    for i in rounds:
        durations = []
        repeated = 0
        for stream in range(8, 16):
            key = i, stream
            points = samples[key]
            first = traces[key][-1]
            if (len(points) != 377 or points[0][:3] != first[:3] or points[0][-2:] != first[-2:]):
                raise ValueError("incomplete recovery trace or inconsistent startup")
            payload = windows[i][stream, "client"][1] * 65536
            resent = accepted = 0
            for n, (ms, us, cwnd, wnd, state, lost, acked) in enumerate(points):
                if not (ms == 500 + 25 * n and 0 <= us - ms * 1000 < 25000
                        and cwnd > 0 and wnd >= 0 and 0 <= state <= 4
                        and resent <= lost <= downloads[key][1] and accepted <= acked <= payload):
                    raise ValueError("invalid recovery sample")
                resent, accepted = lost, acked
            for n in range(9, len(points) - 40):
                if points[n - 9][-2] != points[n - 1][-2] or points[n - 1][-2] == points[n][-2]:
                    continue
                previous = rate(points, n - 1)
                if previous >= 800:
                    # None means the flow did not reach 90% within the next second.
                    durations.append(next((k * 25 for k in range(4, 41, 4)
                                           if rate(points, n + k) >= 0.9 * previous), None))
                    repeated += points[n + 40][-2] > points[n][-2]
                    break
        result[i] = (8, len(durations), *(sum(d is not None and d <= t for d in durations)
                                         for t in (100, 500, 1000)), repeated)
    return result


def sack_timer_stats(trials, records, *, limits=False):
    if not records:
        return {}
    if len(records) != 3 * (len(trials) - 1):
        raise ValueError("incomplete SACK timer snapshots")
    result, previous = {}, 0
    for n in range(2, len(trials) + 1):
        i = str(n)
        start = 3 * (n - 2)
        before, after, reset = records[start:start + 3]
        chosen = before[4] if limits else before[2]
        if chosen not in (("44", "8") if limits else ("1000000", "100000")):
            raise ValueError("invalid SACK count or delay")
        for row, phase, value in ((before, "before", chosen), (after, "after", chosen),
                                  (reset, "reset", "44" if limits else "1000000")):
            delay, count = ("1000000", value) if limits else (value, "44")
            expected = [i, phase, delay, "100000", count, "1", "1000000", "1000000"]
            if limits:
                expected.extend(["44", "44"])
            if row[:-1] != expected or not row[-1].isdigit():
                raise ValueError("SACK settings changed or not restored")
        if not previous <= int(before[-1]) <= int(after[-1]) == int(reset[-1]):
            raise ValueError("inconsistent SACK counters")
        previous = int(reset[-1])
        result[i] = int(before[2]), int(before[4]), int(after[-1]) - int(before[-1])
    return result


def ack_timing_stats(trials, lines, downloads, windows):
    active = any(t[0] in ACK_TIMING for t in trials.values())
    check_sack = any(t[0] == UNMERGED for t in trials.values())
    current, marks, sack = 0, {}, {}
    default_limit, previous = None, 0
    for line in lines:
        if line.startswith("CASE "):
            current += 1
        if line.startswith("SACK_BATCH "):
            _, idx, *values = line.split()
            default, limit, before, after = map(int, values)
            if not check_sack or idx != str(current) or idx in sack:
                raise ValueError("misplaced or duplicate SACK counters")
            if default_limit is None:
                default_limit = default
            expected = 0 if trials[idx][0] == UNMERGED else default
            if not (default == default_limit > 0 and limit == expected and previous <= before <= after
                    and (limit or before == after)):
                raise ValueError("inconsistent SACK compression")
            sack[idx] = limit, after - before
            previous = after
        if line.startswith(("ACK_TIME ", "ACK_SHORT ")):
            kind, idx, stream, size, *values = line.split()
            key = idx, int(stream), int(size)
            if not active or idx != str(current) or key in marks:
                raise ValueError("misplaced or duplicate ACK timestamp")
            if kind == "ACK_TIME":
                written, acked = map(int, values)
                marks[key] = written, acked
            else:
                blocks, = map(int, values)
                if not 0 < blocks * 65536 < int(size) or blocks != windows[idx][int(stream), "server"][1]:
                    raise ValueError("inconsistent unreached ACK offset")
                marks[key] = None, blocks
    result = {}
    for idx, (_, direction, mib, _) in trials.items():
        if not active or mib not in DURATIONS:
            continue
        times = []
        for stream in stream_ids(direction):
            if (idx, stream) not in downloads:
                continue
            sent, resent, _, _ = downloads[idx, stream]
            writes, acks = [], []
            for size in (65536, 1 << 20, 4 << 20, 16 << 20):
                written, acked = marks.pop((idx, stream, size), (-1, -1))
                if written is None:
                    if sent - resent != acked * 65536:
                        raise ValueError("unreached ACK offset disagrees with TCP counters")
                    acks.append(None)
                    continue
                if not (size <= sent - resent and 0 <= written < acked <= DURATIONS[mib] * 1e9
                        and (written == 0 if not writes else written > writes[-1] and acked >= acks[-1])):
                    raise ValueError("invalid cumulative ACK timestamp")
                writes.append(written)
                acks.append(acked)
            times.append(acks)
        if times:
            # Never bias an offset's median by silently removing the slower streams.
            result[idx] = tuple(None if None in v else round(statistics.median(v) / 1000, 3)
                                for v in zip(*times))
    if marks:
        raise ValueError("unexpected ACK timestamps")
    if check_sack and sack.keys() != trials.keys():
        raise ValueError("missing SACK counters")
    return result, sack


def boost_stats(trials, opening, traces, decisions):
    policies = {BOOST[m] for m, *_ in trials.values() if m in BOOST}
    if not decisions and not policies:
        return {}
    if len(policies) != 1:
        raise ValueError("one early lift threshold required per VM")
    # Mark controls against the same threshold, without enabling early writes.
    policy, = policies
    expected = {i for i, (mode, *_) in trials.items() if mode in BOOST or mode == "group3840bothfq2432quietfine"}
    if decisions.keys() != expected:
        raise ValueError("missing or unexpected early lift")
    result = {}
    for idx in expected:
        threshold = BOOST.get(trials[idx][0], 0)
        first = next(sample for sample in traces[idx] if sample[2] >= 100000)
        last = traces[idx][-1]
        elapsed, received = last[2] - first[2], last[4] - first[4]
        eligible = opening[idx][8] > 0 and elapsed >= 100000 and received * 8 < policy * elapsed
        applied = eligible and threshold != 0
        target, writes = (3200, 8) if applied else (2432, 0)
        if decisions[idx] != (threshold, first[2], last[2], received, target, writes):
            raise ValueError("incorrect early lift decision")
        speed = round(received * 8 / (elapsed * 1000), 4) if elapsed else None
        result[idx] = threshold, elapsed, received, speed, int(eligible), int(applied)
    return result


def front_stats(trials, windows, checks, opening, samples):
    expected = {idx for idx, (mode, *_) in trials.items() if mode in FRONT}
    if samples.keys() != expected:
        raise ValueError("missing or unexpected fastest-stream trace")
    result = {}
    for idx in expected:
        mode, direction, *_ = trials[idx]
        if direction not in ("both", "down8") or len(samples[idx]) != len(checks[idx]):
            raise ValueError("incomplete fastest-stream trace")
        enabled = FRONT[mode]
        limits = dict.fromkeys(range(8, 16), 2432)
        received = dict.fromkeys(limits, 0)
        first = updates = streak = 0
        previous = 2432
        for check, sample in zip(checks[idx], samples[idx]):
            _, seq, us, total, low, high, current, _ = check
            ready = opening[idx][0] == 896 and previous == 3200
            slow = ready and total*8 < 8500*us and low*8 < 900*us and high*8 >= 1280*us
            streak = streak + 1 if slow else 0
            if len(sample) != 27 or sample[:3] != (seq, enabled, streak):
                raise ValueError("invalid fastest-stream trigger")
            if streak == 2 and not first:
                first = seq
            amounts, actual = {}, {}
            for port, delta, kib in zip(sample[3::3], sample[4::3], sample[5::3]):
                stream = port - 5100 - 16 * int(idx)
                if stream not in limits or stream in amounts or delta < 0:
                    raise ValueError("invalid fastest-stream port or amount")
                received[stream] += delta
                if received[stream] > windows[idx][stream, "client"][1]*65536 + 1:
                    raise ValueError("fastest-stream bytes exceed transfer")
                amounts[stream], actual[stream] = delta, kib
                limits[stream] = max(current, limits[stream])
            values = amounts.values()
            if (sum(values), min(values), max(values)) != (total, low, high):
                raise ValueError("fastest-stream bytes differ from group sample")
            if enabled and streak and streak % 2 == 0:
                # Ties may select any one of the fastest sockets, including a capped one.
                leaders = [i for i in amounts if amounts[i] == high]
                changed = [i for i in leaders if actual[i] != limits[i]]
                leader = changed[0] if changed else max(leaders, key=limits.get)
                target = min(4096, limits[leader] + 256)
                updates += target != limits[leader]
                limits[leader] = target
            if actual != limits:
                raise ValueError("incorrect fastest-stream window update")
            previous = current
        result[idx] = enabled, first, updates, max(limits.values())
    return result


def credit_window(mode, total, us, target):
    if us >= 240000:
        return target
    progress = max(0, total - (8 << 20))
    extra = progress // (CREDIT[mode] * 1024)
    if mode in TAKEOFF:
        switch, ratio = TAKEOFF[mode]
        first = min(progress, (switch - 8) << 20)
        extra = first // (CREDIT[mode] * 1024) + (progress - first) // (ratio * 1024)
    return min(target, 896 + extra)


def rescue_stats(trials, windows, traces, blends, ends):
    expected = {i: RESCUE[m] for i, (m, *_) in trials.items() if m in RESCUE}
    if blends != expected:
        raise ValueError("missing or incorrect opening blend")
    result = {}
    for index, span in blends.items():
        result[index] = (span,) + (None,) * (len(RESCUE_FIELDS) - 1)
        if trials[index][1] != "both":
            continue
        mode = trials[index][0]
        previous = ENTRY.get(mode, 896)
        changed = peak = 0
        for initial, tick, us, _, total, actual, _ in traces[index]:
            if initial != ENTRY.get(mode, 896):
                raise ValueError("expected a duplex ramp")
            if actual != credit_window(mode, total, us, 2240):
                changed += 1
            increase = 8 * (actual - previous)
            # Use the same last 64 ms for the control and both blends.
            if us >= 176000:
                peak = max(peak, increase)
            if actual == 2240 and previous < actual:
                seq, epoch, begin, end = ends.pop(index, (0,) * 4)
                if (seq != tick or epoch != round(windows[index][8, "client"][0] * 1e6)
                        or not epoch + us <= begin <= end <= epoch + 500000):
                    raise ValueError("incorrect ramp completion time")
                result[index] = span, end - epoch, increase, peak, changed
            previous = actual
        if previous != 2240:
            raise ValueError("missing ramp completion")
    if ends:
        raise ValueError("unexpected ramp completion")
    return result


def balance_stats(trials, windows, traces, biases, ranks, shares, senders, growth):
    result = {}
    expected = {i: BALANCE[m] for i, (m, *_) in trials.items() if m in BALANCE}
    if biases != expected:
        raise ValueError("missing or incorrect opening bias")
    for index, bias in biases.items():
        result[index] = (bias,) + (None,) * (len(BALANCE_FIELDS) - 1)
        if trials[index][1] != "both":
            continue
        ports = {5100 + 16 * int(index) + i: i for i in range(8, 16)}
        order = ranks.pop(index, ())
        if len(order) != 17 or set(order[1::2]) != ports.keys():
            raise ValueError("incorrect opening membership")
        amounts = order[2::2]
        for port, amount in zip(order[1::2], amounts):
            if not 65536 <= amount <= windows[index][ports[port], "client"][1] * 65536 + 1:
                raise ValueError("ranked amount outside transfer")
        previous = 896
        count = peak = 0
        for initial, tick, elapsed, least, total, avg, _ in traces[index]:
            if initial != 896:
                raise ValueError("duplex opening not activated")
            if avg == previous:
                continue
            if not count:
                if (tick != order[0] or sum(amounts) != total or min(amounts) != least
                        or sorted(amounts, reverse=True) != list(amounts)):
                    raise ValueError("incorrect initial download order")
                ranked_at = elapsed
            values = shares.pop((index, tick), ())
            span = min(abs(bias), (avg - 896) // 2, (2240 - avg) // 2)
            shift = span if bias >= 0 else -span
            if values != (avg + shift,) * 4 + (avg - shift,) * 4:
                raise ValueError("incorrect opening allocation")
            peak = max(peak, span)
            count += 1
            previous = avg
        if not count or previous != 2240:
            raise ValueError("incomplete opening allocation")
        # spread_stats verified these sender snapshots at 25 ms intervals
        # from 100 to 250 ms. Keep the final 250 ms interval separate.
        flows = [senders[index, ports[p]] for p in order[1::2]]
        portions = []
        for pos in (-2, -1):
            acked = [flow[pos][-1] for flow in flows]
            portions.append(round(100 * sum(acked[:4]) / sum(acked), 4) if sum(acked) else None)
        retries = [sum(flow[k][-2] > flow[k - 1][-2] for flow in flows) for k in range(1, len(flows[0]))]
        small = sum(growth[index, i][1] * growth[index, i][2] < 1 << 20 for i in ports.values())
        result[index] = bias, ranked_at, count, peak, *portions, max(retries[:-1]), retries[-1], small
    if ranks or shares:
        raise ValueError("unexpected opening allocation")
    return result


def rejoin_stats(trials, windows, checks, flags, wakes, pauses, buffers):
    expected = {i: REJOIN[m] for i, (m, *_) in trials.items() if m in REJOIN}
    if flags != expected or wakes.keys() - flags.keys():
        raise ValueError("missing or unexpected rejoin policy")
    result, resets = {}, {}
    for idx, enabled in flags.items():
        mode, direction, duration, _ = trials[idx]
        paused = CAPACITY[mode][1]
        events = wakes.get(idx, [])
        if paused and len(events) != 1:
            raise ValueError("expected one download resumption")
        first, delay, previous = None, None, 0
        samples = checks.get(idx, ())
        for arm, seq, port, before, after, epoch, since, start, end, old, new, writes in events:
            stream = port - 5100 - 16 * int(idx)
            if (direction != "both" or stream not in range(8, 16)
                    or not previous < arm <= seq <= len(samples) or arm < 2
                    or samples[arm - 2][6] <= 2560 or samples[arm - 1][4] != 0
                    or old != samples[seq - 1][6] or (new, writes) != ((2304, 8) if enabled else (old, 0))):
                raise ValueError("invalid rejoin window or idle sample")
            base, count, _ = windows[idx][stream, "client"]
            if (epoch != round(base * 1e6) or not 0 < before < after <= count * 65536 + 1
                    or not epoch + arm * 250000 <= since <= start <= end <= epoch + (DURATIONS[duration] + 0.5) * 1e6
                    or start - since < 4000 or start < epoch + seq * 250000
                    or ((idx, arm) in buffers and since < buffers[idx, arm][2])
                    or ((idx, seq) in buffers and start < buffers[idx, seq][2])
                    or ((idx, seq + 1) in buffers and end > buffers[idx, seq + 1][1])):
                raise ValueError("invalid rejoin counters or timing")
            if paused:
                if (idx, stream) not in pauses:
                    raise ValueError("missing resumed sender")
                _, stop, resume, blocks = pauses[idx, stream]
                delay = start - round(resume * 1e6)
                if not stop * 1e6 < since < resume * 1e6 or delay < 0 or before != blocks * 65536:
                    raise ValueError("incorrect resumed byte count or time")
            if enabled:
                resets.setdefault(idx, {})[seq] = new
            if first is None:
                first = start - epoch
            previous = seq
        result[idx] = enabled, len(events), first, delay, len(events) * enabled * 8
    return result, resets


def capacity_stats(trials, windows, enabled, buffers, pauses, resizes):
    expected = {i: CAPACITY[m][0] for i, (m, *_) in trials.items() if m in CAPACITY}
    if enabled != expected:
        raise ValueError("missing or incorrect buffer policy")
    result = {}
    for index, flag in enabled.items():
        mode, direction, duration, _ = trials[index]
        paused = CAPACITY[mode][1]
        if paused:
            if (direction, duration) != ("both", "timed10"):
                raise ValueError("expected a ten-second pause experiment")
            for stream in (8, 9):
                epoch, count, _ = windows[index][stream, "client"]
                stamp, stop, resume, sent = pauses.pop((index, stream), (None,) * 4)
                if (stamp != epoch or not epoch + 2 <= stop <= epoch + 2.25
                        or not epoch + 7 <= resume <= epoch + 7.1 or not 0 < sent < count):
                    raise ValueError("incorrect download pause")
        peak = 3840 if direction != "up" else None
        expanded = 0
        first = None
        if direction == "both":
            epoch = round(windows[index][8, "client"][0] * 1e6)
            last = epoch
            for key, record in resizes.items():
                if key[0] != index:
                    continue
                window, *updates = record
                stamp, begin, end, size = buffers.pop(key, (None,) * 4)
                expected_size = max(3840, window * 3 // 2) if flag else 3840
                if (stamp != epoch or size != expected_size or begin < last
                        or not epoch + key[1] * 250000 <= begin <= end <= epoch + (DURATIONS[duration] + 0.5) * 1e6
                        or not updates or end - begin + 1 < updates[-1]):
                    raise ValueError("incorrect receive buffer update")
                last = end
                peak = max(peak, size)
                if size > 3840:
                    expanded += 1
                    if first is None:
                        first = end - epoch
        result[index] = flag, int(paused), peak, expanded, first
    if buffers or pauses:
        raise ValueError("unexpected receive buffer update or pause")
    return result


def stagger_stats(trials, checks, resizes, resets):
    result = {}
    for index, (mode, direction, *_) in trials.items():
        if mode not in STAGGER:
            continue
        spacing = STAGGER[mode]
        spans = []
        if direction == "both":
            ports = {5100 + 16 * int(index) + i for i in range(8, 16)}
            previous = SETTLE[mode]
            for _, seq, _, _, _, _, current, _ in checks[index]:
                previous = resets.get(index, {}).get(seq - 1, previous)
                if current == previous:
                    continue
                record = resizes.pop((index, seq), ())
                if len(record) != 17 or record[0] != current or set(record[1::2]) != ports:
                    raise ValueError("incorrect staggered window update")
                times = record[2::2]
                if times[0] < 0 or times[-1] >= 250000 or any(
                        b - a < spacing * 1000 for a, b in zip(times, times[1:])):
                    raise ValueError("incorrect window spacing")
                spans.append(times[-1] - times[0])
                previous = current
        result[index] = (spacing, len(spans), statistics.median(spans) if spans else None,
                         max(spans, default=None))
    if resizes:
        raise ValueError("unexpected window update")
    return result


def cruise_stats(mode, direction, samples, resets):
    if mode not in CRUISE:
        return (None,) * len(CRUISE_FIELDS)
    if not samples:
        return CRUISE[mode], None, None, None
    previous = SETTLE[mode] if direction == "both" else 2432
    growth = reached = dips = 0
    for _, seq, us, total, _, _, current, _ in samples:
        previous = resets.get(seq - 1, previous)
        if total * 8 >= 9000 * us:
            reached = 1
            growth += current > previous
        elif reached and total * 8 < 8000 * us:
            dips += 1
        previous = current
    return CRUISE[mode], growth, reached, dips


def lift_stats(trials, windows, checks, ends, boost, opening, resets, trim_flags, idle_flags, guard_flags,
               arrivals, ceilings, damp_flags, damp_limit, coast_flags, opening_floors, even_flags, even_holds):
    if guard_flags != {i: GUARD8[m] for i, (m, *_) in trials.items() if m in GUARD8}:
        raise ValueError("missing or incorrect duplex guard policy")
    if arrivals.keys() != {i for i in guard_flags if trials[i][1] != "up"}:
        raise ValueError("missing or unexpected arrival counters")
    guards = {i: (flag, 0, 0, 0, 0, 0, None, None) for i, flag in guard_flags.items()}
    if idle_flags != {i: IDLE[m] for i, (m, *_) in trials.items() if m in IDLE}:
        raise ValueError("missing or incorrect idle recovery policy")
    idle = {idx: (int(flag > 0), 0, int(flag == 2), 0, 0) for idx, flag in idle_flags.items()}
    if trim_flags != {i: TRIM[m] for i, (m, *_) in trials.items() if m in TRIM}:
        raise ValueError("missing or incorrect window reduction policy")
    trims = {idx: (flag, 0, None, 0) for idx, flag in trim_flags.items()}
    active = {i for i, (m, d, _, _) in trials.items() if m in LIFT and d != "up"}
    if checks.keys() != active or ends.keys() != active:
        raise ValueError("missing or unexpected adaptive window measurements")
    result = {}
    diagnostics = {}
    balanced_steps, rebounds, stretches, damping = {}, {}, {}, {}
    coasting = {}
    compare_drain = 5 in coast_flags.values()
    for idx, (mode, direction, mib, _) in trials.items():
        if mode not in LIFT:
            continue
        enabled = FLIGHT8.get(mode, (0,))[0]
        if mode in FLIGHT8:
            balanced_steps[idx] = 0
        policy = REBOUND.get(mode, (0,))[0]
        rapid = policy == 1 or (policy in (2, 3, 4, 5) and direction == "down8")
        min_rate = 350 if policy == 3 else 500
        if mode in REBOUND:
            rebounds[idx] = []
        peak_at = -4
        follow_until = 0
        dip = even = False
        limit = LIFT[mode]
        ceiling = ceilings.get(idx, limit)
        first_stretch, streak, steps = None, 0, 0
        first_signal, signals, cuts = None, 0, 0
        first_fast = fast_window = None
        hold_active = below = False
        pauses = releases = 0
        armed, drain_count, first_drain = True, 0, None
        if direction == "up":
            result[idx] = limit, 0, 0, None, None
            continue
        if direction not in ("both", "down8"):
            raise ValueError("adaptive window requires eight downloads")
        if idx in arrivals and len(arrivals[idx]) != len(checks[idx]) + 1:
            raise ValueError("incomplete arrival counters")
        last_good, good, hold_through = -9, None, 0
        packets = events = held = rollbacks = expansions = 0
        first_dip = None
        # Independently reconstruct each decision from the delivered bytes.
        advanced = idx in boost and boost[idx][-1]
        current = 3200 if advanced else 2432
        pending = previous_deep = False
        expected_writes = 8 if advanced else 0
        elapsed = received = slow = 0
        soft, early = HEADROOM.get(mode, (False, False))
        duplex = mode in HEADROOM and opening[idx][0] == opening_floors.get(idx, ENTRY.get(mode, 896))
        if compare_drain and idx in coast_flags and (not duplex or idx not in arrivals):
            raise ValueError("slowdown reset requires duplex arrival observations")
        if duplex:
            current = SETTLE.get(mode, current)
        threshold = CRUISE.get(mode, 9250)
        smaller = immediate = falls = 0
        fast = reductions = increases = double_steps = 0
        slow_streak = hold_checks = hold_updates = 0
        first_trim = None
        previous_rate = None
        for n, sample in enumerate(checks[idx], 1):
            maximum, seq, us, total, low, high, actual, writes = sample
            if (maximum != ceiling or seq != n or us < 250000 or
                    not 0 <= low <= high or not 7 * low + high <= total <= low + 7 * high):
                raise ValueError("invalid adaptive window sample")
            elapsed += us
            received += total
            eligible = total * 8 < 9000 * us and low * 8 < 1000 * us and high * 8 >= 1150 * us
            slow += eligible
            deep = total * 8 < 8500 * us
            small_step = 8 if duplex and coast_flags.get(idx) == 3 and not deep else 32
            rate = total * 8 / us
            if previous_rate is not None and previous_rate - rate >= 1000:
                falls += 1
            previous_rate = rate
            balanced = (enabled and current >= 2432 and total * 8 >= 6000 * us
                        and low * 8 >= 500 * us and high * 8 < 1150 * us)
            grow = even and balanced and current < limit
            even = balanced and not grow
            single = duplex and early and deep
            # Reconstruct the trigger from raw counts before checking the
            # recorded target. A slow sample breaks the two-sample streak.
            prior = current
            holding = idle_flags.get(idx) == 2 and duplex and low == 0 and current >= 2816
            if not holding or not (deep and eligible and current < limit):
                slow_streak = 0
            if trim_flags.get(idx) and duplex and current > 2304 and total * 8 >= 9300 * us:
                fast += 1
            else:
                fast = 0
            if rapid and total * 8 >= 9000 * us:
                peak_at = n
            dipped = (n - peak_at <= 3 and deep and total * 8 >= 6000 * us
                      and low * 8 >= min_rate * us and high * 8 < 1150 * us)
            immediate_jump = policy in (4, 5) and dipped and high * 8 < 1075 * us
            if policy == 5 and immediate_jump:
                follow_until = n + 2
            if not (6000 * us <= total * 8 < 9000 * us and low * 8 >= 500 * us and high * 8 < 1200 * us):
                follow_until = 0
            jump = (immediate_jump or n <= follow_until or (dipped and dip)) and current < limit
            dip = dipped
            expand = signal = False
            if idx in arrivals:
                deltas = [b - a for a, b in zip(arrivals[idx][n - 1], arrivals[idx][n])]
                packets += sum(deltas)
                if (idx in damp_flags and duplex and (damp_limit is None or n <= damp_limit)
                        and total * 8 >= 9000 * us and sum(deltas) >= 2048):
                    signal = True
                    signals += 1
                    if first_signal is None:
                        first_signal = n
                disorder = sum(delta >= 1024 for delta in deltas) >= 4
                events += disorder
                if duplex and total * 8 >= 9000 * us:
                    last_good, good = n, current
                recent_burst = disorder and n - last_good <= 8
                if recent_burst and deep and current < limit:
                    if first_dip is None:
                        first_dip = n
                    expand = guard_flags[idx] == 3
                if guard_flags[idx] in (1, 2) and recent_burst:
                    hold_through = n + 3
                    if guard_flags[idx] == 2 and current > good:
                        current = good
                        rollbacks += 1
                        expected_writes += 8
            # Reconstruct the hold with consecutive slow samples. Measure
            # the first fast window on the control path as well.
            drain = False
            if idx in coast_flags and duplex:
                hold_threshold = 9000 if coast_flags[idx] == 2 else 9100
                if total * 8 >= hold_threshold * us:
                    if first_fast is None:
                        first_fast, fast_window = n, current
                    hold_active = bool(coast_flags[idx])
                if hold_active and (deep or (below and total * 8 < 9000 * us)):
                    hold_active = False
                    releases += 1
                below = hold_active and total * 8 < 9000 * us
                # Observe the same episode boundaries on the unmodified arm.
                if compare_drain:
                    if total * 8 >= 9100 * us:
                        armed = True
                    if armed and previous_deep and deep and current > 2240 and sum(deltas) >= 2048:
                        armed = False
                        drain_count += 1
                        if first_drain is None:
                            first_drain = n
                        drain = coast_flags[idx] == 5
            # Replay the extra hold only when the existing hold would let go.
            defer_step = (idx in even_flags and not hold_active and 2272 <= current < 2432
                          and total * 8 >= 8900 * us and low * 8 >= 1060 * us)
            if defer_step != (n in even_holds.get(idx, ())):
                raise ValueError("incorrect extra hold decision")
            # Replay the same two full intervals in both arms. No sample
            # that caused the regular clamp to reach 3200 counts towards it.
            if idx in ceilings and duplex and current >= limit:
                qualifies = deep and low * 8 < 900 * us and high * 8 >= 1300 * us
                streak = streak + 1 if qualifies else 0
                if streak == 2:
                    if first_stretch is None:
                        first_stretch = n
                    streak = 0
                    if current < ceiling:
                        current = min(current + 256, ceiling)
                        steps += 1
                        expected_writes += 8
            elif hold_active:
                pauses += 1
                pending = even = False
                if (coast_flags[idx] == 8 and current < 2272 and 9000 * us <= total * 8 < threshold * us
                        and low * 8 >= 1000 * us and high * 8 < 1200 * us):
                    current = min(current + 32, 2272, limit)
                    expected_writes += 8
                    pauses -= 1
                if coast_flags[idx] == 7 and first_fast == n and 2240 <= current <= 2432:
                    current -= 64
                    expected_writes += 8
            elif defer_step and even_flags[idx]:
                pending = even = False
            elif drain:
                current = 2240
                pending = even = False
                expected_writes += 8
            elif signal and damp_flags[idx]:
                pending = even = False
                if current > 2240:
                    current = max(2240, current - 32)
                    cuts += 1
                    expected_writes += 8
            elif expand:
                current = min(current + 512, limit)
                even = pending = False
                expansions += 1
                expected_writes += 8
            elif n <= hold_through:
                held += 1
                even = pending = False
            elif jump:
                if n <= follow_until:
                    target = current + 192
                elif immediate_jump:
                    target = current + 512
                else:
                    target = current * 9100 * us // (total * 8)
                current = min(max(32 * ((target + 31) // 32), current + 128), current + 512, limit)
                rebounds[idx].append(n)
                expected_writes += 8
                peak_at = -4
                dip = even = pending = False
            elif grow:
                current = min(current + 128, limit)
                balanced_steps[idx] += 1
                expected_writes += 8
                pending = False
            elif holding:
                pending = False
                hold_checks += 1
                if deep and eligible and current < limit:
                    slow_streak += 1
                    if slow_streak == 2:
                        small = total * 8 >= 8000 * us
                        current = min(current + (32 if small else 128), limit)
                        smaller += small
                        hold_updates += 1
                        expected_writes += 8
                        slow_streak = 0
            elif fast == 2:
                current = max(2304, current - 32)
                expected_writes += 8
                reductions += 1
                if first_trim is None:
                    first_trim = n
                fast = 0
                pending = False
            elif duplex and current < 2432 and not eligible and total * 8 < threshold * us:
                current = min(current + small_step, 2432, limit)
                expected_writes += 8
                smaller += 1
                pending = False
            elif eligible and (pending or single) and current < limit:
                immediate += not pending
                step = 256 if mode == RESERVE and previous_deep and deep else 128
                if idle_flags.get(idx) and duplex and deep and low == 0 and current <= 2688:
                    step = 256
                    double_steps += 1
                if duplex and soft and not deep:
                    smaller += 1
                    step = small_step
                current = min(current + step, limit)
                expected_writes += 8
                pending = False
            else:
                pending = eligible
            previous_deep = deep
            if actual != current or writes != expected_writes:
                raise ValueError("adaptive window decision or update count differs")
            if reductions and current > prior:
                increases += 1
            if n in resets.get(idx, {}):
                current = resets[idx][n]
                pending = False
                fast = 0
                slow_streak = 0
        if idx in arrivals:
            # Compare the four complete intervals following the first eligible
            # slowdown. Exclude the triggering observation and partial tails.
            following = checks[idx][first_dip:first_dip + 4] if first_dip else []
            recovery = None
            if len(following) == 4:
                recovery = sample_rate(following)
            guards[idx] = guard_flags[idx], packets, events, held, rollbacks, expansions, first_dip, recovery
        if idx in trim_flags:
            trims[idx] = trim_flags[idx], reductions, first_trim, increases
        if idx in idle_flags:
            policy = idle_flags[idx]
            idle[idx] = int(policy > 0), double_steps, int(policy == 2), hold_checks, hold_updates
        count = len(checks[idx])
        duration = DURATIONS[mib] * 1e6
        delivered = sum(windows[idx][i, "client"][1] for i in range(8, 16)) * 65536
        if (not duration - 1e6 <= elapsed <= duration + 0.5e6 or not 0 < received <= delivered + 8 or
                ends[idx] != (ceiling, count, writes, current)):
            raise ValueError("incomplete adaptive window trace")
        result[idx] = ceiling, count, slow, writes, current
        if idx in coast_flags:
            coasting[idx] = coast_flags[idx], first_fast, fast_window, pauses, releases
            if compare_drain:
                after = None
                if first_drain is not None and first_drain + 4 <= count:
                    after = sample_rate(checks[idx][first_drain:first_drain + 4])
                coasting[idx] += (drain_count, drain_count if coast_flags[idx] == 5 else 0, first_drain, after)
            else:
                coasting[idx] += (None,) * len(DRAIN8_FIELDS)
        if idx in damp_flags:
            after = None
            if first_signal is not None and first_signal + 4 <= count:
                after = sample_rate(checks[idx][first_signal:first_signal + 4])
            damping[idx] = damp_flags[idx], signals, cuts, first_signal, after, damp_limit
        if idx in ceilings:
            before = after = None
            if first_stretch is not None:
                start = first_stretch
                before = sample_rate(checks[idx][start - 2:start])
                if start + 4 <= count:
                    after = sample_rate(checks[idx][start:start + 4])
            stretches[idx] = first_stretch, steps, before, after
        if mode in CREDIT:
            diagnostics[idx] = smaller, immediate, falls
    return result, diagnostics, trims, idle, balanced_steps, rebounds, guards, stretches, damping, coasting


def sample_rate(samples):
    return round(8 * sum(v[3] for v in samples) / (1000 * sum(v[2] for v in samples)), 6)


FAMILY_MS = tuple(range(100, 251, 25))
FAMILY_RX_FIELDS = tuple(f"family_{way}_{ms}ms_bytes" for way in ("up", "down") for ms in FAMILY_MS)
FAMILY_FIELDS = ("dial_families", "dial_max_planned_ms", "dial_max_wait_ms", "dial_mean_wait_ms")


def family_stats(policies, records, gaps):
    """Replay every reservation, independently of asynchronous log ordering."""
    expected = policies.keys() if 5 in policies.values() else set()
    if records.keys() != expected:
        raise ValueError("missing or unexpected family dial records")
    result = {}
    for idx, entries in records.items():
        split = policies[idx] in (5, 6)
        first = 5100 + 16 * int(idx)
        if len(entries) != 16 or {e[1] for e in entries} != set(range(first, first + 16)):
            raise ValueError("incomplete WAN dial group")
        available = {}
        planned, waits = [], []
        last = 0
        for i, (seq, port, version, at, slot, awake) in enumerate(sorted(entries), 1):
            lane = version if split else 0
            if (seq != i or version != 4 + (port % 2) * 2 or at < last or slot < at
                    or slot != max(at, available.get(lane, 0)) or awake < slot):
                raise ValueError("inconsistent WAN dial schedule")
            available[lane] = slot + gaps[idx] * 1000
            last = at
            planned.append(slot - at)
            waits.append(awake - at)
        result[idx] = (len(available), round(max(planned) / 1e6, 6),
                       round(max(waits) / 1e6, 6), round(sum(waits) / 16e6, 6))
    return result


ACTIVE_FIELDS = ("active8_policy", "active8_paused", "active8_peak_KiB", "active8_extra_writes",
                 "active8_restores", "active8_restore_ms", "down_2_4_Gbps", "down_4_7_Gbps", "down_7_9_Gbps")


SHARE_FIELDS = ("share8_paced", "share8_start_sample", "share8_return_sample",
                "share8_paced_4_7_Gbps", "share8_other_4_7_Gbps")


LEND_FIELDS = ("lend8_match_sample", "lend8_return_sample", "lend8_shift_KiB", "lend8_slow", "lend8_fast",
               "lend8_initial_Gbps", "lend8_next6_Gbps", "lend8_fast_initial_Gbps", "lend8_fast_next6_Gbps")


def share_targets(delta, us):
    slow = {p for p, n in delta.items() if n * 8 < 900 * us}
    fast = {p for p, n in delta.items() if n * 8 >= 1500 * us}
    if not slow or not fast or not min(delta.values()) or sum(delta.values()) * 8 >= 8500 * us:
        return {}
    step = 64 // max(len(slow), len(fast))
    result = dict.fromkeys(delta, 3200)
    for p in slow:
        result[p] -= len(fast) * step
    for p in fast:
        result[p] += len(slow) * step
    return result


def active_stats(trials, windows, received, checks, policies, loads, phases, stops, samples, restores, offsets,
                 paced, senders):
    """Replay per-socket overrides separately from the common LIFT window."""
    if loads.keys() != policies.keys():
        raise ValueError("incomplete active download workload")
    if paced.keys() != (policies.keys() if set(policies.values()) & {7, 8, 9, 10, 11} else set()):
        raise ValueError("missing or unexpected paced workload")
    result, shares, loans = {}, {}, {}
    compare_lending = 13 in policies.values()
    for idx, flag in policies.items():
        paused = loads[idx]
        slower = paced.get(idx, 0)
        paced_blocks = 0
        targets = {}
        shared_at = returned_at = None
        share_steps = 0
        history, stable = [], {}
        followup = []
        epoch = windows[idx][8, "client"][0]
        totals = [0, 0, 0]
        streams = range(8, 16)
        for stream in streams:
            key = idx, stream
            row = phases.pop(key, ())
            if len(row) != 3 or min(row) < 0 or sum(row) != received[key]:
                raise ValueError("inconsistent download phase bytes")
            totals = [a + b for a, b in zip(totals, row)]
            if stream < 8 + slower:
                stamp, begin, end, sent, count, drained = senders.pop(key, (None,) * 6)
                if (stamp != epoch or not epoch + 2 <= begin <= epoch + 2.25
                        or not epoch + 7 <= end <= epoch + 7.1 or not end <= drained < epoch + 10 or count != 3814
                        or not 0 < sent < sent + count < windows[idx][stream, "client"][1]):
                    raise ValueError("invalid paced server interval")
                paced_blocks += row[1]
            if stream < 8 + paused:
                stamp, begin, end, blocks = stops.pop(key, (None,) * 4)
                if (stamp != epoch or not epoch + 2 <= begin <= epoch + 2.25
                        or not epoch + 7 <= end <= epoch + 7.1
                        or not 0 < blocks < windows[idx][stream, "client"][1] or row[1]):
                    raise ValueError("incorrect active download pause")
        prior = 2240
        idle = set()
        extra = peak = writes = restored = 0
        first_restore = None
        ports = set(range(5108 + 16 * int(idx), 5116 + 16 * int(idx)))
        per_port = dict.fromkeys(ports, 0)
        for _, seq, us, total, low, high, common, _ in checks[idx]:
            key = idx, seq
            if key not in samples:
                raise ValueError("missing active download counters")
            size, updated, delta = samples.pop(key)
            counts = delta.values()
            if (delta.keys() != ports or min(counts) < 0 or
                    (sum(counts), min(counts), max(counts)) != (total, low, high)):
                raise ValueError("inconsistent active download counters")
            for port, amount in delta.items():
                per_port[port] += amount
            awake = {p for p in ports if delta[p]}
            if idle & awake:
                raise ValueError("missing active download restore")
            before = extra
            if (1 <= len(awake) <= 4 and 8 * total < 8500 * us and 8 * high >= 1000 * us):
                ceiling = min(8192, 18432 // len(awake))
                if flag == 1 and not extra:
                    extra = ceiling
                elif flag == 2 and prior == common == 3200:
                    extra = min(ceiling, (extra or common) + 128)
            arm = flag == 3 and not idle and 1 <= len(awake) <= 4 and common > 2560
            if (extra and not before) or arm:
                idle = ports - awake
            wanted = 8 - len(idle) if extra and (before != extra or common != prior) else 0
            if flag == 4:
                if common != prior:
                    # The eight writes belong to the normal LIFT update.
                    extra = wanted = 0
                if not writes and common <= 2432 and total * 8 >= 9100 * us:
                    ordered = sorted(ports, key=lambda p: (delta[p], p))
                    targets = {p: common + 112 - 32 * i for i, p in enumerate(ordered)}
                    if offsets.pop(key, None) != targets or sum(targets.values()) != 8 * common:
                        raise ValueError("incorrect per-connection download offsets")
                    extra, wanted = common + 112, 8
            if compare_lending:
                # Apply the same trigger to the control, without expecting any writes.
                if shared_at is None and seq <= 2 and low and total * 8 < 8900 * us:
                    slow = {p for p in ports if delta[p] * 8 < 800 * us}
                    fast = {p for p in ports if delta[p] * 8 >= 1050 * us}
                    if slow and fast:
                        shared_at = seq
                        step = min(384 // len(fast), 192 // len(slow)) if flag == 13 else 0
                        if step:
                            targets = dict.fromkeys(slow, -step * len(fast))
                            targets.update(dict.fromkeys(fast, step * len(slow)))
                if shared_at is not None and seq <= shared_at + 6:
                    # Keep the initial recipients fixed, including after an early return.
                    followup.append((us, total, sum(delta[p] for p in fast)))
            if flag == 13:
                wanted = 0  # Common writes can restore expired offsets on their own.
                if targets and (seq - shared_at >= 6 or not low or
                                any(delta[p] * 8 >= 900 * us for p in slow)):
                    targets = {}
                    returned_at = seq
                extra = common + max(targets.values()) if targets else 0
                if (targets and (seq == shared_at or prior != common)) or (seq == returned_at and prior == common):
                    expected = {p: common + targets.get(p, 0) for p in ports}
                    if offsets.pop(key, None) != expected or sum(expected.values()) != 8 * common:
                        raise ValueError("incorrect early download redistribution")
                    wanted = 8
            if flag in (8, 9, 10, 11):
                rates = {p: n * 8000 // us for p, n in delta.items()}
                history.append(rates)
                expected = targets.copy()
                if shared_at is None:
                    if (len(history) >= 4 and prior == common == 3200 and total * 8 < 8500 * us
                            and high * 8 >= 1200 * us):
                        stable = {}
                        for p in ports:
                            recent = [r[p] for r in history[-4:]]
                            lo, hi = min(recent), max(recent)
                            if 200000 <= lo and hi < 800000 and hi * 100 <= lo * 102:
                                stable[p] = hi
                        if flag >= 10:
                            stable = {p: v for p, v in stable.items()
                                      if sum(100 * max(v, w) <= 102 * min(v, w) for w in stable.values()) >= 3}
                        if len(stable) >= (3 if flag >= 10 else 2):
                            shared_at = seq
                            expected = dict.fromkeys(ports, 3200)
                            for p, hi in stable.items():
                                expected[p] = max(1024, (hi * 20 + 8191) // 8192)
                else:
                    for p, base in stable.items():
                        if flag >= 10 and (seq - shared_at >= 20 or
                                           (seq - shared_at >= 2 and
                                            100 * max(history[-2][p], rates[p]) < base * 85)):
                            expected[p] = 3200
                        elif 10 * rates[p] > 11 * base:
                            expected[p] = min(3200, targets[p] + (256 if flag == 9 else 128))
                        if flag == 11 and seq - shared_at < 20:
                            expected[p] = max(expected[p], 3200 - (shared_at + 20 - seq) * 256)
                if expected != targets:
                    if offsets.pop(key, None) != expected:
                        raise ValueError("incorrect stable sender clamp")
                    targets, wanted = expected, 8
                    extra = max((v for v in targets.values() if v < 3200), default=0)
                    if not extra:
                        returned_at = seq
            if flag == 7 and prior == common == 3200 and returned_at is None:
                expected = None
                if shared_at is None:
                    targets = share_targets(delta, us)
                    if targets:
                        shared_at = seq
                        share_steps = 1
                        expected = targets
                elif any(kib < 3200 and delta[p] * 8 >= 900 * us for p, kib in targets.items()):
                    returned_at = seq
                    expected = dict.fromkeys(ports, 3200)
                    targets = {}
                elif (share_steps < 6 and low and total * 8 < 8900 * us
                      and all(delta[p] * 8 >= 1500 * us for p in ports if targets[p] > 3200)):
                    share_steps += 1
                    expected = {p: 3200 + (v - 3200) * share_steps for p, v in targets.items()}
                if expected:
                    if offsets.pop(key, None) != expected or sum(expected.values()) != 8 * 3200:
                        raise ValueError("incorrect redistribution of the receive budget")
                    wanted = 8
                    extra = max(expected.values()) if targets else 0
            peak = max(peak, extra)
            if (size, updated) != (extra, wanted):
                raise ValueError("incorrect active download window")
            writes += wanted
            prior = common
            if key in restores:
                port, advance, at, base, changed = restores.pop(key)
                when = at - round(epoch * 1e6)
                later = samples.get((idx, seq + 1))
                expected = (2304, 8) if flag == 3 else (common, 8 - len(idle))
                if (not idle or port not in idle or advance <= 0 or (base, changed) != expected
                        or when <= 0 or when >= 11_000_000
                        or later and advance > later[2].get(port, 0)):
                    raise ValueError("invalid active download restore")
                if first_restore is None:
                    first_restore = when / 1000
                writes += changed
                restored += 1
                idle.clear()
                extra = 0
        if compare_lending:
            loans[idx] = (0, None, 0, 0, 0, None, None, None, None)
            if shared_at is not None:
                if targets or len(followup) != 7:
                    raise ValueError("incomplete early download recovery")
                first_us, first_total, first_fast = followup[0]
                next_us, next_total, next_fast = map(sum, zip(*followup[1:]))
                loans[idx] = (shared_at, returned_at, len(slow) * len(fast) * step, len(slow), len(fast),
                              round(first_total * 8e-3 / first_us, 6), round(next_total * 8e-3 / next_us, 6),
                              round(first_fast * 8e-3 / first_us, 6), round(next_fast * 8e-3 / next_us, 6))
        if idle or any(n > windows[idx][p - 5100 - 16 * int(idx), "client"][1] * 65536 + 1
                        for p, n in per_port.items()):
            raise ValueError("incomplete active download recovery")
        rates = [round(n * 65536 * 8e-9 / span, 4) for n, span in zip(totals, (2, 3, 2))]
        result[idx] = flag, paused, peak, writes, restored, first_restore, *rates
        if idx in paced:
            shares[idx] = (slower, shared_at, returned_at, round(paced_blocks * 65536 * 8e-9 / 3, 4),
                           round((totals[1] - paced_blocks) * 65536 * 8e-9 / 3, 4))
    if phases or stops or samples or restores or offsets or senders:
        raise ValueError("unexpected active download measurements")
    return result, shares, loans


def inlet_stats(trials, flags, changes, queues, slots, unsent):
    """Verify per-upload activation and both LAN socket snapshots against WAN sample times."""
    if flags != {i: INLET[m] for i, (m, *_) in trials.items() if m in INLET}:
        raise ValueError("missing or incorrect LAN upload policy")
    result = {}
    for idx, (kib, start) in flags.items():
        _, direction, _, flows = trials[idx]
        count = 0
        unread = {2000: 0, 9000: 0}
        for stream in stream_ids(direction):
            key = idx, stream
            upload = flows[stream, "client"][0] == "up"
            if upload:
                count += 1
                if key not in slots or changes.pop(key, None) != (start << 10, kib):
                    raise ValueError("missing or incorrect LAN upload trigger")
            for ms in unread:
                sample = idx, stream, ms
                if sample not in queues or sample not in unsent:
                    raise ValueError("missing LAN queue sample")
                at, size, clamp, waiting = queues.pop(sample)
                epoch, wan_at, *_ = unsent[sample]
                if not (wan_at <= at <= epoch + ms * 1000 + 25000 and size > 0
                        and clamp > 0 and 0 <= waiting <= size):
                    raise ValueError("invalid LAN queue sample")
                if upload:
                    if kib and (size, clamp) != (kib << 10, 256 << 10):
                        raise ValueError("incorrect LAN upload window readback")
                    unread[ms] += waiting
        result[idx] = kib, start, count, *(unread.values() if count else (None, None))
    if changes or queues:
        raise ValueError("unexpected LAN upload evidence")
    return result


def rebound_stats(trials, checks, flags, rebounds):
    if flags != {i: REBOUND[m][0] for i, (m, *_) in trials.items() if m in REBOUND}:
        raise ValueError("missing or incorrect rebound policy")
    result, early = {}, {}
    compare_early = any(flag in (4, 5) for flag in flags.values())
    for idx, flag in flags.items():
        steps = rebounds[idx]
        rate = pair_end = None
        if trials[idx][1] != "up":
            # Samples are relative to group formation, not the guest clock.
            samples = checks[idx][8:]
            if len(samples) < 8:
                raise ValueError("incomplete rebound measurement")
            def received_gbps(part):
                return round(8 * sum(s[3] for s in part) / sum(s[2] for s in part) / 1000, 6)

            rate = received_gbps(samples[:8])
            if compare_early and trials[idx][1] == "down8":
                # Compare the same rate signal in both arms and keep the
                # observation intervals fixed even when it never occurs.
                peak, first = -4, None
                for limit, n, us, total, low, high, _, _ in checks[idx]:
                    if total * 8 >= 9000 * us:
                        peak = n
                    elif (n - peak <= 3 and 6000 * us <= total * 8 < 8500 * us
                          and low * 8 >= 500 * us and high * 8 < 1075 * us
                          and checks[idx][n - 2][6] < limit):
                        first = n
                        break
                early[idx] = first, received_gbps(samples[:1]), received_gbps(samples[:4])
            previous = False
            for _, seq, us, total, *_ in samples:
                high = 8 * total >= 9000 * us
                if previous and high:
                    pair_end = seq
                    break
                previous = high
        result[idx] = flag, len(steps), steps[0] if steps else None, rate, pair_end
    return result, early


def check_flow_windows(values, idx, mode, seq, us, least, total, group_target, previous, totals, initial):
    # A complete sample has eight unordered (remote port, byte count, clamp) triples.
    if len(values) != 25 or values[0] != seq:
        raise ValueError("invalid per-flow opening tick")
    writes = 0
    snapshot = {}
    for port, amount, clamp in zip(values[1::3], values[2::3], values[3::3]):
        stream = port - 5100 - 16 * int(idx)
        if stream in snapshot or stream not in previous:
            raise ValueError("wrong or duplicate opening port")
        last, old = previous[stream]
        if not last <= amount <= totals[stream - 8] + 1:
            raise ValueError("inconsistent per-flow byte count")
        target = group_target
        if mode in PER_FLOW and initial == 1408:
            target = 2432 if us >= 240000 else min(2432, old + PER_FLOW[mode]) if amount >= 2 << 20 else old
        if clamp != target:
            raise ValueError("incorrect individual window")
        writes += int(old != clamp)
        snapshot[stream] = amount, clamp
    amounts, sizes = zip(*snapshot.values())
    if min(amounts) != least or sum(amounts) != total or min(sizes) != group_target:
        raise ValueError("individual windows disagree with opening totals")
    return snapshot, writes, max(sizes)


def overlap_stats(trials, legs, samples):
    # Only full MiB boundaries can trigger a pause. Reconstruct each decision
    # from measured WAN payload and membership, including upload-only cases.
    result = {}
    for idx, (mode, direction, _, _) in trials.items():
        if mode not in OVERLAP:
            continue
        if direction not in ("both", "up", "down8"):
            raise ValueError("invalid overlap direction")
        ms = OVERLAP[mode]
        waits = []
        for stream in stream_ids(direction):
            sent, retry, _ = legs[idx, stream][1]
            limit = min(4, (sent - retry) // (1 << 20)) if ms else 0
            if not limit:
                continue
            records = samples.pop((idx, stream), [])
            previous = 0
            for n, (mib, count, age, delay, elapsed) in enumerate(records, 1):
                expected = ms * 1000 if count >= 8 and age < 250000 else 0
                if (mib != n or n > limit or not 0 <= count <= (8 if direction == "both" else 0)
                        or age < previous or delay != expected or not delay <= elapsed < delay + 25000):
                    raise ValueError("invalid upload overlap sample")
                previous = age + elapsed
                if delay or age >= 250000:
                    if n != len(records):
                        raise ValueError("upload continued checking after decision")
                    if delay:
                        waits.append(elapsed)
                    break
            else:
                if len(records) != limit:
                    raise ValueError("missing upload overlap sample")
        result[idx] = ms, len(waits), max(waits, default=0)
    if samples:
        raise ValueError("unexpected upload overlap sample")
    return result


def group_flight(margin, current, reference, us, total, rtt, prior):
    if not margin or us >= 240000:
        return reference
    if current < 1536:
        return min(reference, 1536)
    if not prior or not 1000 <= rtt <= 200000:
        return max(reference, current)
    elapsed = us - prior[2]
    share = (total - prior[4]) * rtt // (8 * elapsed)
    target = 16 * ((share * (100 + margin) // 100 + 16383) // 16384)
    floor = 2432 - 128 * ((240000 - us + 9999) // 10000)
    return min(2432, max(current, floor, min(current + 128, target)))


def opening_stats(trials, windows, early, traces, checks, start_drops, per_flow, min_steps, active_flags,
                  coast_flags, opening_floors, smooth_steps, bends, leads):
    credit_steps = {}
    expected = {i for i, (m, d, *_) in trials.items()
                if m in OPENING and not (d == "up" and (m in OVERLAP or m in UNSENT))}
    if traces.keys() != expected:
        raise ValueError("missing or unexpected opening trace")
    observed = any(t[0] in PER_FLOW for t in trials.values())
    if per_flow.keys() != (expected if observed else set()):
        raise ValueError("missing or unexpected per-flow trace")
    distribution = {}
    flight = {}
    cadence = {}
    minflow = {}
    result = {}
    for idx in expected:
        mode, direction, _, _ = trials[idx]
        if direction not in ("both", "down8"):
            raise ValueError("opening trial requires eight downloads")
        initial = OPENING[mode]
        duplex_initial = opening_floors.get(idx, ENTRY.get(mode, 896))
        clients = uploads = None
        if mode in UPLOAD_CHECK:
            if idx not in checks:
                raise ValueError("missing opening upload check")
            requested, clients, uploads, chosen = checks.pop(idx)
            concurrent = RANK.get(mode, 1408 if mode in RISE else 2432)
            if mode in CREDIT:
                concurrent = duplex_initial
            if (requested != initial or not 8 <= clients <= len(stream_ids(direction))
                    or not 0 <= uploads <= clients - 8
                    or chosen != (concurrent if uploads else requested)):
                raise ValueError("incorrect opening upload check")
            initial = chosen
        if mode in RAMP8 and initial != (1536 if direction == "down8" else duplex_initial):
            raise ValueError("unexpected upload detection for download ramp")
        current = initial
        streams = range(8, 16)
        totals = [windows[idx][i, "client"][1] * 65536 for i in streams]
        if observed and len(per_flow[idx]) != len(traces[idx]):
            raise ValueError("missing or extra per-flow tick")
        previous = {i: (65536, initial) for i in streams}
        spread = 0
        earliest = 0 if initial == 2432 else None
        prev_us = prev_min = prev_total = writes = 0
        duplex_credit = initial == duplex_initial
        target = SETTLE.get(mode, 2432) if duplex_credit else 2432
        period = CADENCE.get(mode, 10)
        gaps = []
        peak_increase = 0
        full_us = 0 if initial == 2432 else None
        different_ticks = 0
        min_rtt = window_150 = None
        peak_extra = 0
        target_us = None
        finish = active_flags.get(idx) == 12 and duplex_credit
        if idx in smooth_steps:
            expected_target = 2176 if coast_flags.get(idx) == 8 else 2240
            if not duplex_credit or target != expected_target or TAKEOFF.get(mode) != (32, 256) or period != 2:
                raise ValueError("unexpected opening credit curve")
            deferred = peak_step = last_step = 0
        timed = coast_flags.get(idx) == 4
        if timed and (not duplex_credit or target != 2240):
            raise ValueError("timed opening requires concurrent uploads")
        slope = coast_flags.get(idx) == 6
        if slope and (not duplex_credit or target != 2240 or TAKEOFF.get(mode) != (32, 256)):
            raise ValueError("unexpected duplex startup slope")
        gate_us = None
        for n, record in enumerate(traces[idx], 1):
            start, seq, us, least, total, actual, updates, *extra_fields = record
            if len(extra_fields) != (2 if mode in FLOCK else 0):
                raise ValueError("missing or unexpected group RTT")
            if (start != initial or seq != n or us < prev_us + period * 1000
                    or (prev_us >= 240000 and (not finish or current == target))
                    or not max(65536, prev_min) <= least <= min(totals) + 1
                    or not max(prev_total, least * 8) <= total <= sum(totals) + 8):
                raise ValueError("invalid opening sample")
            next_window = initial
            if initial in RANK.values():
                next_window = 2432 if us >= 120000 else initial
            elif timed:
                if gate_us is None and total >= 4 << 20:
                    gate_us = us
                if us >= 240000:
                    next_window = target
                elif gate_us is not None:
                    progress = (us - gate_us) * (target - initial) // 128000
                    next_window = min(target, initial + progress)
            elif duplex_credit:
                next_window = credit_window(mode, total, us, target)
                if leads.get(idx):
                    progress = total if leads[idx] == 1 else 8 * least
                    if progress > 64 << 20:
                        next_window = max(next_window, min(target, 1792 + (progress - (64 << 20)) * 6 // (1 << 20)))
                if bends.get(idx) and us < 240000:
                    if bends[idx] == 1 and total < 16 << 20:
                        next_window = 896 + total // (64 << 10)
                    elif 24 << 20 <= total < 40 << 20:
                        next_window = 1408 + 9 * (total - (24 << 20)) // (512 << 10)
                if opening_floors.get(idx) == 640 and total < 8 << 20 and us < 240000:
                    next_window = initial + total // (32 << 10)
                if slope and us < 240000:
                    # The standard curve is the tighter bound from 64 MiB onward.
                    earned = max(0, total - (8 << 20)) // (64 << 10)
                    next_window = min(next_window, initial + earned)
                if idx in smooth_steps:
                    step = smooth_steps[idx]
                    if us < 240000:
                        if step and next_window > current + step:
                            deferred += 1
                            next_window = current + step
                        peak_step = max(peak_step, next_window - current)
                    else:
                        last_step = next_window - current
                if finish and us >= 240000:
                    next_window = min(current + 32, target)
                if idx in min_steps:
                    step = min_steps[idx]
                    if step:
                        earned = max(0, least - (4 << 20)) // (step << 10)
                        extra = min(earned, 128, target - next_window)
                        peak_extra = max(peak_extra, extra)
                        next_window += extra
                    if target_us is None and next_window == target:
                        target_us = us
                if ENTRY.get(mode) == 640 and us < 240000 and total < 32 << 20:
                    # Recover the 256 KiB difference between 8 and 32 MiB.
                    remaining = (32 << 20) - max(total, 8 << 20)
                    stride = 96 << 10
                    next_window -= (remaining + stride - 1) // stride
                span = RESCUE.get(mode, 0) * 1000
                if 0 < 240000 - us < span:
                    remaining = (target - next_window) * (240000 - us)
                    next_window = target - (remaining + span - 1) // span
            elif initial == 1408:
                next_window = current
                if us >= 240000:
                    next_window = 2432
                elif least >= 2 << 20:
                    next_window = min(2432, current + RISE[mode])
            elif RAMP8.get(mode):
                earned = max(total - (16 << 20), 0) // (RAMP8[mode] << 10)
                next_window = 2432 if us >= 240000 else min(1536 + earned, 2432)
            elif us >= 240000 or least >= 12 * 2**20:
                next_window = 2432
            elif least >= 4 * 2**20:
                next_window = max(initial, 2112)
            if mode in FLOCK:
                margin, rtt = extra_fields
                if margin != FLOCK[mode] or not 0 <= rtt < 2**32:
                    raise ValueError("incorrect group margin or RTT")
                min_rtt = rtt if min_rtt is None else min(rtt, min_rtt)
                prior = traces[idx][n - 3] if n >= 3 else None
                reference = next_window
                next_window = group_flight(margin, current, reference, us, total, rtt, prior)
                different_ticks += next_window != reference
                if us >= 150000 and window_150 is None:
                    window_150 = next_window
            if observed:
                previous, changed, largest = check_flow_windows(
                    per_flow[idx][n - 1], idx, mode, n, us, least, total, next_window, previous, totals, initial)
                writes += changed
                spread = max(spread, largest - next_window)
                if largest == 2432 and earliest is None:
                    earliest = us
            elif current != next_window:
                writes += 4 if initial in RANK.values() else 8
            if mode in CADENCE:
                gaps.append(us - prev_us)
                peak_increase = max(peak_increase, 8 * (next_window - current))
            current = next_window
            if actual != current or updates != writes:
                raise ValueError("incorrect opening window transition")
            if full_us is None and current == 2432:
                full_us = us
            prev_us, prev_min, prev_total = us, least, total
        if not 240000 <= prev_us < 500000 or current != target:
            raise ValueError("incomplete opening trace")
        if idx in smooth_steps:
            credit_steps[idx] = smooth_steps[idx], deferred, peak_step, last_step
        if idx in min_steps:
            if not duplex_credit or target != 2240 or target_us is None:
                raise ValueError("missing duplex handover target")
            minflow[idx] = min_steps[idx], peak_extra, target_us
        if mode in CADENCE:
            cadence[idx] = period, len(gaps), statistics.median(gaps), peak_increase
        if mode in FLOCK:
            flight[idx] = FLOCK[mode], min_rtt, window_150, different_ticks
        if observed:
            distribution[idx] = int(mode in PER_FLOW), spread, full_us - earliest
        # The end client verifies each 64 KiB block. Even IDs use the IPv4 tunnel.
        metrics = []
        for parity in (0, 1):
            bits = [early[idx, i, "client"][1] * 524288 for i in streams if i % 2 == parity]
            metrics.extend((round(sum(bits) * 1e-9, 4), sum(b < 500000000 for b in bits)))
        result[idx] = initial, full_us, writes, *metrics, clients, uploads, *start_drops.get(idx, (None, None))
    if checks:
        raise ValueError("unexpected opening upload check")
    return result, distribution, flight, cadence, minflow, credit_steps


def rank_stats(trials, samples, opening, accepted, received):
    if not samples and not any(mode in RANK for mode, *_ in trials.values()):
        return {}
    expected = {i for i, (mode, *_) in trials.items() if mode in RANK or mode == "group3840bothfq2432quietfine"}
    if samples.keys() != expected:
        raise ValueError("missing or unexpected download ranks")
    result = {}
    for idx in expected:
        mode, _, duration, _ = trials[idx]
        initial = opening[idx][0]
        group = samples[idx]
        if group.keys() != set(range(8, 16)) or {p for p, _ in group.values()} != set(range(1, 9)):
            raise ValueError("invalid download ranks")
        for position, clamp in group.values():
            if clamp != (2432 if initial in RANK.values() and position > 4 else initial):
                raise ValueError("wrong ranked clamp")
        first = {i for i, (p, _) in group.items() if p <= 4}
        other = group.keys() - first
        earlier = sorted(group, key=lambda i: (accepted[idx, i], i))[:4]
        rates = (None,) * 3
        if duration == "timed10":
            speed = {i: received[idx, i] * 524288 / 7e9 for i in group}
            rates = (round(sum(speed[i] for i in first), 4), round(sum(speed[i] for i in other), 4),
                     sum(speed[i] < 0.8 for i in other))
        result[idx] = RANK.get(mode, 0), len(first.intersection(earlier)), *rates
    return result


def growth_stats(trials, downloads, samples):
    active = any(t[0] in RISE or t[0] in ACK_TIMING for t in trials.values())
    fixed = any(t[0] in CREDIT for t in trials.values())
    if samples.keys() != (downloads.keys() if active else set()):
        raise ValueError("wrong set of early congestion window samples")
    result = {}
    for idx, (mode, direction, mib, _) in trials.items():
        if not active or direction == "up":
            continue
        initial, retries, windows, times = [], [], [], []
        for i in stream_ids(direction):
            key = idx, i
            if key not in samples:
                continue
            us, cwnd, mss, sent, resent = samples[key]
            if mode in STAMPS and mss != (1440 if i % 2 else 1420) - 12 * STAMPS[mode]:
                raise ValueError("data MSS changed after handshake")
            if mib not in DURATIONS:
                if any(samples[key]):
                    raise ValueError("unexpected fixed-size congestion sample")
                continue
            full, lost, _, _ = downloads[key]
            if not (500000 <= us < 1000000 and cwnd > 0 and 0 < mss <= 1500
                    and 0 <= resent <= lost and 0 < sent - resent <= full - lost):
                raise ValueError("invalid congestion window sample")
            if fixed and us > 525000:
                raise ValueError("late synchronized growth sample")
            initial.append(sent)
            retries.append(resent)
            windows.append(cwnd * mss)
            times.append(us)
        if times:
            result[idx] = (RISE.get(mode, 0), max(times), sum(initial), sum(retries),
                           round(100 * sum(retries) / sum(initial), 6), min(windows), sum(windows))
    return result


def lan_rx_stats(trials, legs, sockets):
    result = {}
    for idx, (mode, direction, _, _) in trials.items():
        if mode not in LAN_RX:
            continue
        sizes = {"up": [], "down": []}
        for stream in stream_ids(direction):
            if (idx, stream) not in sockets:
                raise ValueError("missing LAN socket")
            kib, size, received = sockets.pop((idx, stream))
            if (kib != LAN_RX[mode] or not 0 < size <= 32 << 20 or
                    (kib and size != kib << 10)):
                raise ValueError("incorrect LAN receive buffer")
            sent, retry, _ = legs[idx, stream][1]
            payload = sent - retry
            if received not in (payload, payload + 1):
                raise ValueError("LAN receive bytes differ from WAN payload")
            sizes["up" if payload else "down"].append(size)
        result[idx] = (LAN_RX[mode], *(round(statistics.mean(v), 3) if v else None for v in sizes.values()))
    if sockets:
        raise ValueError("unexpected LAN socket")
    return result


def single_startup(mode, stream, info, start, decisions, payload):
    """Replay the relay's byte-driven window without access to the VM peer's send limit."""
    sender, *trace = start
    times = (*START_MS, 250, 500)
    if int(sender) != stream or len(trace) != len(times):
        raise ValueError("incomplete single-stream startup trace")
    first_loss = None
    sent = resent = acked = 0
    for expected, record in zip(times, trace):
        ms, us, cwnd, rtt, total, lost, done = map(int, record.split(":"))
        if not (expected == ms and ms * 1000 <= us <= ms * 1000 + 25000 and cwnd > 0 and rtt > 0
                and sent <= total <= info[0] and resent <= lost <= info[1] and acked <= done <= total - lost):
            raise ValueError("invalid single-stream sender sample")
        if first_loss is None and lost:
            first_loss = ms
        sent, resent, acked = total, lost, done
    snapshot = (first_loss, cwnd, acked, resent)
    if mode not in SINGLE_AUTO:
        return (*snapshot, None, None, None, None, None, None)
    divisor, *samples = decisions
    divisor = int(divisor)
    if divisor != SINGLE_AUTO[mode] or not samples:
        raise ValueError("missing or wrong single-stream divisor")
    first = None
    previous = received = updates = 0
    target = 1536
    for record in samples:
        us, count, kib = map(int, record.split(":"))
        if not (previous + 8000 <= us < 10000000 and received <= count <= payload and target < 32768):
            raise ValueError("invalid WAN sample order or receive count")
        if divisor in (16, 32) and count >= 12 << 20:
            goal = 4608 + 256 * ((count - (12 << 20)) // (divisor * 256 * 1024))
        else:
            per_step = 1 << 20 if divisor in (16, 32) else divisor * 256 * 1024
            goal = 1536 + 256 * (count // per_step)
        if kib != (32768 if goal >= 24576 or us >= 2000000 else goal):
            raise ValueError("incorrect WAN clamp for received bytes")
        if kib != target:
            updates += 1
            if first is None:
                first = us
        previous, received, target = us, count, kib
    if target != 32768:
        raise ValueError("WAN window did not reach full size")
    return (*snapshot, divisor, updates, first, previous, received, int(previous >= 2000000))


def single_path(stream, path, startup, payload, retransmitted):
    sender, *samples = path
    if int(sender) != stream or len(samples) != len(PATH_MS):
        raise ValueError("missing sender path samples")
    first, _, acked, resent = startup[:4]
    result = []
    for expected, record in zip(PATH_MS, samples):
        ms, us, cwnd, window, lost, done = map(int, record.split(":"))
        if not (ms == expected and ms * 1000 <= us <= ms * 1000 + 25000 and cwnd > 0
                and window >= 0 and resent <= lost <= retransmitted and acked <= done <= payload):
            raise ValueError("invalid sender path sample")
        if first is None and lost:
            first = ms
        if ms in (1000, 2000, 9000):
            result.extend((lost, done, window))
        acked, resent = done, lost
    return (first, *result)


def single_bdp(mode, decisions, payload, observed_us, finish_us):
    """Replay every window decision from the relay's WAN TCP_INFO trace."""
    margin, *samples = decisions
    pct = SINGLE_PEAK.get(mode)
    expected = SINGLE_BDP[mode]
    if margin != (f"{expected}/{pct}" if pct else str(expected)) or not samples:
        raise ValueError("missing or wrong WAN window margin")
    margin = expected
    previous = received = updates = low = intervals = peak = 0
    wait = 8000
    kib = 1536
    fin = 0
    for number, record in enumerate(samples, 1):
        us, count, rtt, target = map(int, record.split(":"))
        # Linux counts FIN in tcpi_bytes_received. Replay the raw counter, but
        # separate that sequence number from the endpoint payload. Only the
        # last sample can include FIN, after the sender finished writing.
        if count == payload + 1 and number == len(samples) and finish_us[0] <= us <= finish_us[1]:
            fin = 1
        if not (previous + wait <= us <= previous + wait + 25000 and received <= count - fin <= payload and
                0 <= rtt < 2**32 and kib < 32768):
            raise ValueError("invalid WAN feedback timing or counter")
        flight = (count - received) * rtt // (us - previous)
        peak = max(peak, flight)
        if not 1000 <= rtt <= 200000:
            goal = 32768
        elif kib < 12288:
            # Until 12 MiB of window, reproduce the previous two-stage profile.
            credit = min(count, 12 << 20) // 4 + max(count - (12 << 20), 0) // 16
            goal = 32768 if us >= 2000000 or credit >= 90 * 262144 else min(12288, 1536 + 256 * (credit // 262144))
        else:
            intervals += 1
            low = low + 1 if flight * 10 < kib * 1024 * 6 else 0
            want = 64 * ((flight * (100 + margin) // 100 + 65535) // 65536)
            if pct:
                want = min(want, 64 * (peak * pct // 100 // 65536))
            goal = 32768 if low >= 3 else max(kib, min(want, kib + 512, 32768))
        if target != goal:
            raise ValueError("incorrect feedback clamp")
        updates += target != kib
        previous, received, kib = us, count, target
        if kib >= 12288:
            wait = 6 * rtt
    # A capped trace should run through the transfer, within one poll plus
    # the same 25 ms scheduling tolerance as the server's timing samples.
    if kib != 32768 and previous + wait + 25000 < observed_us:
        raise ValueError("truncated WAN feedback")
    return margin, intervals, updates, kib, previous, received - fin, pct, peak if pct else None, fin


def single_stats(trials, lines, windows, downloads, accept_times):
    """Separate the VM server's TCP send ceiling from the relay's receive ceiling."""
    expected = {i for i, (mode, *_) in trials.items() if mode.startswith("single")}
    default = None
    current = None
    values = {}
    for line in lines:
        if line.startswith("CASE "):
            current = line.split()[1]
        if not line.startswith("SINGLE_"):
            continue
        key, *fields = line.split()
        if key == "SINGLE_DEFAULT":
            if default or current or not expected:
                raise ValueError("unexpected server defaults")
            default = tuple(map(int, fields))
            if len(default) != 3 or not 0 < default[0] <= default[1] <= default[2] < 96 << 20:
                raise ValueError("invalid server defaults")
            continue
        # The Go relay writes its own final log inside the current case.
        if key in ("SINGLE_RAMP", "SINGLE_AUTO", "SINGLE_BDP"):
            i = current
        else:
            i, *fields = fields
        if (not default or i != current or i not in expected or key not in
                ("SINGLE_TX", "SINGLE_INFO", "SINGLE_RX", "SINGLE_RAMP", "SINGLE_AUTO", "SINGLE_START",
                 "SINGLE_BDP", "SINGLE_PATH")
                or (i, key) in values):
            raise ValueError("unexpected single-stream measurement")
        values[i, key] = fields
    needed = {(i, k) for i in expected for k in ("SINGLE_TX", "SINGLE_INFO", "SINGLE_RX")}
    needed.update((i, "SINGLE_RAMP") for i in expected if trials[i][0] in SINGLE_STEP)
    adaptive = {i for i in expected if trials[i][0] in SINGLE_AUTO}
    guided = {i for i in expected if trials[i][0] in SINGLE_BDP}
    if guided:
        needed.update((i, "SINGLE_BDP") for i in guided)
        needed.update((i, "SINGLE_PATH") for i in expected)
    if adaptive or guided:
        needed.update((i, "SINGLE_AUTO") for i in adaptive)
        needed.update((i, "SINGLE_START") for i in expected)
    if values.keys() != needed:
        raise ValueError("missing or unexpected single-stream measurement")
    stats = {}
    for i in expected:
        mode, direction, size, flows = trials[i]
        if mode not in SINGLE or direction not in ("solo4", "solo6") or size != "timed10":
            raise ValueError("invalid single-stream schedule")
        tx = tuple(map(int, values[i, "SINGLE_TX"]))
        if tx != ((*default[:2], 96 << 20) if mode.endswith("peer") else default):
            raise ValueError("incorrect server send ceiling")
        stream, buf, limited, mss, cwnd, rtt = map(int, values[i, "SINGLE_INFO"])
        receiver, role, blocks = values[i, "SINGLE_RX"]
        if stream != stream_ids(direction)[0] or int(receiver) != stream or role != "client":
            raise ValueError("incorrect single-stream endpoints")
        _, _, busy, stalled = downloads[i, stream]
        blocks = int(blocks)
        if not (tx[1] <= buf <= tx[2] and 0 < busy and 0 <= limited <= busy - stalled and
                0 < mss <= 1460 and cwnd > 0 and rtt > 0 and
                0 < blocks <= windows[i][stream, role][1]):
            raise ValueError("invalid single-stream statistics")
        step = final = elapsed = None
        if mode in SINGLE_STEP:
            step, count, final, elapsed = map(int, values[i, "SINGLE_RAMP"])
            if step != SINGLE_STEP[mode] or final != 32 << 20:
                raise ValueError("wrong single-stream WAN settings")
            if step == 0:
                if count or elapsed:
                    raise ValueError("unexpected delay in full-window control")
            elif 1536 + step * count != 24 * 1024 or not (count + 1) * 16000 <= elapsed < 10000000:
                raise ValueError("invalid single-stream WAN ramp")
        startup = (None,) * len(AUTO_FIELDS)
        if adaptive or guided:
            startup = single_startup(mode, stream, downloads[i, stream], values[i, "SINGLE_START"],
                                     values.get((i, "SINGLE_AUTO")), windows[i][stream, role][1] * 65536)
        feedback = (None,) * len(BDP_FIELDS)
        if guided:
            payload = windows[i][stream, role][1] * 65536
            path = single_path(stream, values[i, "SINGLE_PATH"], startup, payload, downloads[i, stream][1])
            policy = (None,) * 9
            if i in guided:
                if (i, stream) not in accept_times or (stream, role) not in flows or (stream, "server") not in flows:
                    raise ValueError("missing feedback timing")
                _, start, finish = flows[stream, role]
                observed_us = (finish - accept_times[i, stream]) * 1e6
                finish_us = ((flows[stream, "server"][2] - start) * 1e6, (finish - start) * 1e6)
                policy = single_bdp(mode, values[i, "SINGLE_BDP"], payload, observed_us, finish_us)
            feedback = (*path, *policy)
        stats[i] = (SINGLE[mode], tx[2], buf, limited, round(100 * limited / busy, 6),
                    mss, cwnd, rtt, round(blocks * 65536 * 8e-9 / 7, 4), step, final, elapsed, *startup, *feedback)
    return stats


def delay_stats(kernel, trials, margins, burst_flags, records, *, phase="up"):
    """Validate the kernel switch and per-round decisions for each BBR phase."""
    allowed = {"up": DELAY_KERNELS, "cruise": (QUEUE_KERNEL,),
               "startup": STARTUP_KERNELS, "rounds": (ROUNDS_KERNEL,),
               "rttdip": DIP_KERNELS, "earlyup": (EARLYUP_KERNEL,), "buffer20": (BUFFER20_KERNEL,),
               "rampback": (RAMPBACK_KERNEL,), "softdown": (SOFTDOWN_KERNEL,)}[phase]
    if kernel not in allowed:
        if records:
            raise ValueError("unexpected delay guard records")
        return {}
    if (len(records) != 3 * (len(trials) - 1) or not burst_flags or burst_flags.keys() != margins.keys()
            or set(burst_flags.values()) != {1}):
        raise ValueError("incomplete delay guard comparison")
    previous = (0,) * (6 if phase == "rampback" else 3)
    result = {}
    for n in range(2, len(trials) + 1):
        idx = str(n)
        start = 3 * (n - 2)
        before, after, reset = records[start:start + 3]
        enabled = before[2]
        if kernel in (QUEUE_KERNEL, *EXTRA_KERNELS) and phase == "up" and enabled != "1":
            raise ValueError("additional delay comparisons require the UP guard")
        switch = "Y" if enabled == "1" else "N"
        if (enabled not in ("0", "1") or margins[idx][0] != 1
                or before[:4] != [idx, "before", enabled, switch]
                or after[:4] != [idx, "after", enabled, switch]
                or reset[:4] != [idx, "reset", enabled, "N"]
                or reset[4:] != after[4:] or tuple(map(int, before[4:])) != previous):
            raise ValueError("incorrect delay guard switch, order or reset")
        end = tuple(map(int, after[4:]))
        if len(end) != len(previous):
            raise ValueError("incorrect number of guard counters")
        total, delayed, held, *counts = (b - a for a, b in zip(previous, end))
        if not (total > 0 and 0 <= delayed <= total and held == int(enabled) * delayed):
            raise ValueError("incorrect delay guard decisions")
        if phase == "startup" and kernel == LAUNCH_KERNEL and held > 8:
            raise ValueError("more early startup exits than upload sockets")
        result[idx] = int(enabled), total, delayed, held
        if phase == "rampback":
            # The new window can bind only in the first two stages.
            full, taper, taper_eligible = counts
            normal = total - full - taper
            if not (0 <= taper_eligible <= taper and 0 <= delayed - taper_eligible <= full and normal > 0):
                raise ValueError("inconsistent headroom release counters")
            result[idx] += full, taper, taper_eligible, normal
        previous = end
    return result


def probe_up_stats(kernel, trials, margins, records):
    if kernel != PROBE_KERNEL:
        if records:
            raise ValueError("unexpected ProbeBW UP samples")
        return {}
    if len(records) != 3 * (len(trials) - 1):
        raise ValueError("missing ProbeBW UP samples")
    previous, result = (0, 0), {}
    for i in range(2, len(trials) + 1):
        idx = str(i)
        pos = (i - 2) * 3
        before, after, reset = records[pos:pos + 3]
        gain = before[2]
        switch = "Y" if gain == "288" else "N"
        if (gain not in ("288", "320") or margins[idx][0] != 1
                or before[:4] != [idx, "before", gain, switch]
                or after[:4] != [idx, "after", gain, switch]
                or reset[:4] != [idx, "reset", gain, "N"]
                or reset[4:] != after[4:] or tuple(map(int, before[4:])) != previous):
            raise ValueError("incorrect ProbeBW UP setting, order or reset")
        end = tuple(map(int, after[4:]))
        active = int(switch == "Y")
        count = end[active] - previous[active]
        if (end[1 - active] != previous[1 - active] or count < 0
                or (count == 0) != (trials[idx][1] == "down8")):
            raise ValueError("wrong ProbeBW UP gain selections")
        result[idx] = int(gain) / 256, count
        previous = end
    return result


def margin_stats(kernel, trials, records, coast_flags):
    if kernel != WIRE_KERNEL and any(t[0] == WIRE_FIT for t in trials.values()):
        raise ValueError("wire growth threshold on ordinary kernel")
    if kernel not in MARGIN_KERNELS:
        if records:
            raise ValueError("unexpected WAN margin records")
        return {}
    if (len(trials) < 2 or trials["1"][:3] != ("base", "down", "1")
            or len(records) != 2 * (len(trials) - 1)):
        raise ValueError("incomplete WAN margin comparison")
    previous = [0, 0, 0]
    result = {}
    for n in range(2, len(trials) + 1):
        idx = str(n)
        mode, direction, length, _ = trials[idx]
        if ((mode == WIDE_START and kernel != WIRE_KERNEL) or GUARD8.get(mode) != 0
                or direction not in ("both", "up", "down8") or length != "timed10"):
            raise ValueError("incorrect WAN margin trial")
        before, after = records[2 * (n - 2):2 * (n - 1)]
        if (before[:2] != [idx, "before"] or after[:2] != [idx, "after"]
                or before[2] != after[2]):
            raise ValueError("incorrect WAN margin sequence")
        margin = int(before[2])
        if mode == WIRE_FIT and (direction != "both" or margin != 1):
            raise ValueError("unexpected wire growth setting")
        if kernel == WIRE_KERNEL and not (
                (direction == "down8" and margin == 1)
                or (direction == "both" and mode != WIDE_START and margin in (1, 2))
                or (direction == "both" and mode == WIDE_START and margin == 1 and coast_flags.get(idx) == 1)):
            raise ValueError("incorrect wire trial")
        if list(map(int, before[3:])) != previous:
            raise ValueError("discontinuous ProbeBW counters")
        end = list(map(int, after[3:]))
        count = end[margin] - previous[margin]
        # Download-only sockets may never leave STARTUP on their WAN sender.
        if (count < 0 or (not count and direction != "down8")
                or any(end[j] != previous[j] for j in range(3) if j != margin)):
            raise ValueError("incorrect ProbeBW counters")
        result[idx] = margin, count
        previous = end
    return result


def ack_gap_stats(kernel, trials, records):
    if kernel != "6.12.112-relayacklab":
        if records:
            raise ValueError("unexpected WAN ACK records")
        if kernel != WIRE_KERNEL and any(t[0] == WIDE_START for t in trials.values()):
            if (kernel != "6.12.112-relay3lab" or trials["1"][:3] != ("base", "down", "1")
                    or any(GUARD8.get(m) != 0 or d != "down8" or length != "timed10"
                           for i, (m, d, length, _) in trials.items() if i != "1")):
                raise ValueError("incorrect download-only comparison")
        return {}
    if (len(trials) < 2 or trials["1"][:3] != ("base", "down", "1")
            or len(records) != (len(trials) - 1) * 3):
        raise ValueError("incomplete WAN ACK comparison")
    result = {}
    previous = [0] * 9
    for n in range(2, len(trials) + 1):
        i = str(n)
        mode, direction, duration, _ = trials[i]
        if GUARD8.get(mode) != 0 or direction not in ("up", "both", "down8") or duration != "timed10":
            raise ValueError("incorrect WAN ACK trial")
        start = (n - 2) * 3
        before, after, reset = records[start:start + 3]
        if reset != (i, ["ACK_RESET", i, "0"]):
            raise ValueError("missing WAN ACK reset")
        for phase, (current, fields) in zip(("before", "after"), (before, after)):
            if (current != i or len(fields) != 14 or fields[:3] != ["ACK_GAP", i, phase]
                    or fields[3:5] not in (["0", "1"], ["20", "20"], ["40", "40"])
                    or fields[3:5] != before[1][3:5]):
                raise ValueError("incorrect WAN ACK setting")
        gap = int(before[1][3])
        if mode == WIDE_START and (direction != "down8" or gap == 40):
            raise ValueError("incorrect initial window comparison")
        if list(map(int, before[1][5:])) != previous:
            raise ValueError("discontinuous WAN ACK counters")
        end = list(map(int, after[1][5:]))
        delta = [b - a for a, b in zip(previous, end)]
        previous = end
        mape, native, scheduled, saturated, wait, sent, incoming, outgoing, late = delta
        if (min(delta) < 0 or mape + native != sent or max(incoming, outgoing, late, scheduled) > sent
                or saturated > scheduled or wait > scheduled * gap * 8000 or wait < scheduled
                or (direction != "up" and (not min(mape, native) or (gap and not scheduled)))):
            raise ValueError("inconsistent WAN ACK counters")
        result[i] = (gap, *delta, round(100 * outgoing / sent, 6) if sent else None)
    return result


def read_trials(filename):
    trials = {}
    kernel = None
    rate = None
    qdisc_rates = []
    windows = {}
    buffers = {}
    server_totals = {}
    endpoint_cc = {}
    accept_times = {}
    dial_gaps = {}
    dial_trace = {}
    ramp_max = False
    ramps = {}
    groups = {}
    masks = {}
    snapshots = {}
    legs = {}
    pauses = {}
    overlap_samples = {}
    ranks = {}
    decisions = {}
    uploads = {}
    egress = {}
    wan_options = {}
    wan_qdiscs = []
    tunnel = set()
    downloads = {}
    has_download_stats = False
    has_ack_stats = False
    ack_options = {}
    ack_samples = {}
    window_samples = {}
    clamps = {}
    stages = {}
    lift_checks = {}
    lift_ends = {}
    lan_sockets = {}
    wan_buffers = {}
    opening_traces = {}
    credit_ratios = {}
    takeoff = {}
    intervals = {}
    targets = {}
    thresholds = {}
    download_ratios = {}
    flight_flags, flight_links, flight_buffers = {}, {}, {}
    rebound_flags = {}
    guard_flags, arrivals = {}, {}
    inlet_flags, inlet_changes, inlet_queues = {}, {}, {}
    spacings = {}
    resizes = {}
    biases, rankings, shares = {}, {}, {}
    blends, ramp_ends = {}, {}
    enabled_buffers, buffer_sizes, sender_pauses = {}, {}, {}
    rejoin_flags, wakes, trim_flags, idle_flags = {}, {}, {}, {}
    cpu_samples = {}
    cpu_masks, cpu_placements = {}, {}
    peers, order_begin, order_end = {}, {}, {}
    bodies = {}
    headroom = {}
    unsent = {}
    choices = {}
    gaps, slots, traces = {}, {}, {}
    tx_plans, tx_samples = {}, {}
    tables, events, timers, prefixes = {}, {}, {}, {}
    front_samples = {}
    opening_loads = {}
    per_flow = {}
    growth_samples = {}
    early = {}
    queues = {}
    verified = set()
    gains = []
    ack_records = []
    margin_records, probe_records, ceilings, damp_flags = [], [], {}, {}
    damp_limit = None
    coast_flags = {}
    cross_ticks, cross_links = {}, {}
    timer_records, limit_records, recovery_samples = [], [], {}
    batch_flags, down_stamps, down_gaps = {}, {}, {}
    burst_flags, burst_links = {}, {}
    crest_links, crest_iw = {}, {}
    gro_flags, gro_after, gro_samples, sender_retrans = {}, set(), {}, {}
    wan_rps, gro_list, family_iw, leads = {}, {}, {}, {}
    shift_records = []
    fd_tables, fd_checks = {}, {}
    even_flags, even_holds = {}, {}
    smooth_steps = {}
    duplex_gaps = {}
    picks = {}
    front_slots, front_timers, fixed_timers = {}, {}, set()
    bends = {}
    phase_flags, phase_updates = {}, {}
    opening_floors = {}
    guard_records = {"DELAY8": [], "QUEUE8": [], "LAUNCH": [], "ROUNDS": [], "RTTDIP": [], "EARLYUP": [],
                     "BUFFER20": [], "RAMPBACK": [], "SOFTDOWN": []}
    min_steps = {}
    active_loads, active_flags, active_phases, active_stops = {}, {}, {}, {}
    active_samples, active_ends, active_offsets = {}, {}, {}
    paced, senders = {}, {}
    family_dials = {}
    family_start, family_blocks = False, {}
    client_start = False
    client_blocks = {}
    memory = []
    counters = {"TCPMemoryPressures": [], "TCPRcvQDrop": []}
    passed = False
    lines = Path(filename).read_text(encoding="utf-8").splitlines()
    for line in lines:
        fields = line.split()
        if not fields:
            continue
        if fields[0] == "guest":
            if kernel is not None or fields[1:3] != ["25.12.6", "x86/64"]:
                raise ValueError("unexpected guest")
            kernel = fields[3]
        if fields[0] == "GAP8":
            idx = str(len(trials))
            if (len(fields) != 3 or fields[1] != idx or idx in duplex_gaps or idx in fd_tables
                    or fields[2] not in ("0", "1000", "1250")):
                raise ValueError("invalid duplex dial spacing")
            duplex_gaps[idx] = int(fields[2])
        if fields[0] == "PACE_SHIFT":
            idx = str(len(trials))
            if (len(fields) not in (9, 16) or fields[1] != idx or idx not in gro_flags
                    or (fields[2] == "before") != (idx not in duplex_gaps)
                    or (fields[2] != "before") != (idx in gro_after)):
                raise ValueError("misplaced WAN pacing shift")
            shift_records.append(fields[1:])
        if fields[0] == "WAN_IW":
            _, idx, v4, v6 = fields
            pair = int(v4), int(v6)
            if (idx != str(len(trials) + 1) or idx in family_iw or idx in ack_options
                    or pair not in ((10, 10), (12, 8), (8, 12))):
                raise ValueError("invalid per-family WAN congestion windows")
            family_iw[idx] = pair
        if fields[0] == "WAN_LIST":
            _, idx, active = fields
            if (idx != str(len(trials)) or idx in gro_flags or idx in gro_list or active not in ("on", "off")):
                raise ValueError("invalid WAN fraglist setting")
            gro_list[idx] = active
        if fields[0] == "WAN_RPS_END":
            _, idx, mask = fields
            if (idx != str(len(trials)) or idx in wan_rps or idx not in gro_after
                    or mask not in ("0", "ff") or masks.get((idx, "wan")) != mask):
                raise ValueError("invalid final WAN steering mask")
            wan_rps[idx] = mask
        if fields[0] == "WAN_GRO":
            _, idx, phase, active, fraglist = fields
            if (idx != str(len(trials)) or active not in ("off", "on") or fraglist != gro_list.get(idx, "off")
                    or phase not in ("before", "after")):
                raise ValueError("invalid WAN GRO readback")
            enabled = int(active == "on")
            if phase == "before":
                if idx in gro_flags or idx in duplex_gaps:
                    raise ValueError("misplaced WAN GRO setting")
                gro_flags[idx] = enabled
            else:
                if idx in gro_after or idx not in duplex_gaps or gro_flags.get(idx) != enabled:
                    raise ValueError("WAN GRO changed during transfer")
                gro_after.add(idx)
        if fields[0] == "CREST_IW":
            idx = str(len(trials))
            if (len(fields) != 3 or fields[1] != idx or idx in crest_iw or idx in fd_tables
                    or duplex_gaps.get(idx) != 1000 or fields[2] not in ("10", "14")):
                raise ValueError("invalid startup congestion window")
            crest_iw[idx] = int(fields[2])
        if fields[0] == "DIAL_TIMER":
            idx = str(len(trials))
            if (len(fields) not in (3, 4) or fields[1] != idx or fields[3:] not in ([], ["fixed"])
                    or idx in front_timers or idx not in duplex_gaps
                    or idx in picks or fields[2] not in ("0", "1")):
                raise ValueError("invalid WAN dispatch timer")
            front_timers[idx] = int(fields[2])
            if fields[3:]:
                fixed_timers.add(idx)
        if fields[0] == "FRONT8":
            idx = str(len(trials))
            if len(fields) != (7 if idx in front_timers else 5) or len(picks.get(idx, ())) != 16:
                raise ValueError("misplaced initial WAN reservation")
            front_slots.setdefault(idx, []).append(tuple(map(int, fields[1:])))
        if fields[0] == "WINDOW_LEAD":
            idx = str(len(trials))
            if (fields[1:] not in (["0"], ["1"], ["2"]) or idx not in duplex_gaps or idx not in gro_after
                    or idx in leads or idx in picks or idx in opening_loads):
                raise ValueError("invalid duplex window lead")
            leads[idx] = int(fields[1])
        if fields[0] == "BEND8":
            idx = str(len(trials))
            if (fields[1:] not in (["0"], ["1"], ["2"]) or idx not in duplex_gaps
                    or idx in bends or idx in picks or idx in opening_loads):
                raise ValueError("invalid opening interpolation")
            bends[idx] = int(fields[1])
        if fields[0] == "PHASE8":
            idx = str(len(trials))
            if fields[1:] not in (["0"], ["1000", "2"], ["2000"]) or idx in phase_flags or idx in picks:
                raise ValueError("invalid early socket write policy")
            phase_flags[idx] = int(fields[1])
        if fields[0] == "PHASE_STEP":
            idx = str(len(trials))
            if len(fields) != 11 or idx not in phase_flags or idx not in picks:
                raise ValueError("unexpected early socket write batch")
            phase_updates.setdefault(idx, []).append(tuple(map(int, fields[1:])))
        if fields[0] == "PICK8":
            idx = str(len(trials))
            if len(fields) != 8 or idx not in duplex_gaps or idx not in fd_checks:
                raise ValueError("misplaced dial queue sample")
            picks.setdefault(idx, []).append(tuple(map(int, fields[1:])))
        if fields[0] == "SMOOTH8":
            idx = str(len(trials))
            if (idx not in fd_checks or fd_checks[idx][0] != 1 or idx in smooth_steps or idx in opening_loads
                    or fields[1:] not in (["0"], ["32"], ["48"], ["64"])):
                raise ValueError("invalid opening credit step")
            smooth_steps[idx] = int(fields[1])
        if fields[0] == "EVEN8":
            idx = str(len(trials))
            if (idx not in fd_checks or fd_checks[idx][0] != 1 or idx in even_flags or idx in arrivals
                    or fields[1:] not in (["0"], ["1"])):
                raise ValueError("invalid balanced window setting")
            even_flags[idx] = int(fields[1])
            even_holds[idx] = set()
        if fields[0] == "EVEN_HOLD":
            idx = str(len(trials))
            seq = len(lift_checks.get(idx, ())) + 1
            if (idx not in even_flags or idx in lift_ends or seq in even_holds[idx]
                    or fields[1:] != [str(seq), str(even_flags[idx])]
                    or len(arrivals.get(idx, ())) != seq + 1):
                raise ValueError("misplaced extra hold decision")
            even_holds[idx].add(seq)
        if fields[0] == "FD_TABLE":
            idx = str(len(trials))
            if (len(fields) != 5 or fields[1] != idx or idx in fd_tables or idx in burst_flags
                    or fields[2:] not in (["0", "64", "128"], ["1", "128", "128"])):
                raise ValueError("invalid descriptor table sizes")
            fd_tables[idx] = tuple(map(int, fields[2:]))
        if fields[0] == "FDWARM":
            idx = str(len(trials))
            if (len(fields) != 4 or idx not in fd_tables or idx in fd_checks
                    or burst_flags.get(idx) != 1 or idx in timers):
                raise ValueError("misplaced descriptor table warmup")
            enabled, fd, elapsed = map(int, fields[1:])
            if enabled != fd_tables[idx][0] or fd != 128 * enabled - 1 or elapsed < 0:
                raise ValueError("invalid descriptor table warmup")
            fd_checks[idx] = fd_tables[idx] + (elapsed,)
        if fields[0] == "OPENUP":
            idx = str(len(trials))
            if (len(fields) != 3 or fields[1] != idx or idx in opening_floors
                    or fields[2] not in ("896", "640")):
                raise ValueError("invalid duplex opening floor")
            opening_floors[idx] = int(fields[2])
        if fields[0] in guard_records:
            expected = 11 if fields[0] == "RAMPBACK" else 8
            if len(fields) != expected or fields[1] != str(len(trials)):
                raise ValueError("misplaced delay guard sample")
            guard_records[fields[0]].append(fields[1:])
        if fields[0] == "PROBE_UP":
            if len(fields) != 7 or fields[1] != str(len(trials)):
                raise ValueError("misplaced ProbeBW UP sample")
            probe_records.append(fields[1:])
        if fields[0] == "WAN_MARGIN":
            if (len(fields) != 7 or fields[1] != str(len(trials)) or fields[3] not in ("0", "1", "2")
                    or fields[2] not in ("before", "after")):
                raise ValueError("invalid WAN margin sample")
            margin_records.append(fields[1:])
        if fields[0] in ("ACK_GAP", "ACK_RESET"):
            ack_records.append((str(len(trials)), fields))
        if fields[0] == "BBR_GAIN":
            gains.append(fields[1:])
        if fields[0] == "verified" and fields[2:4] == ["127.0.0.1", "BBRv3"]:
            verified.add(fields[1])
        if fields[0] == "ISP_MBIT":
            if rate is not None or fields[1] not in ("8200", "10000"):
                raise ValueError("unexpected ISP rate")
            rate = int(fields[1])
        if fields[0] == "qdisc" and fields[1] in ("fq", "fq_codel"):
            wan_qdiscs.append(fields[1])
        if fields[:2] == ["qdisc", "tbf"]:
            value = fields[fields.index("rate") + 1]
            if value.endswith("Gbit"):
                qdisc_rates.append(float(value[:-4]) * 1000)
            elif value.endswith("Mbit"):
                qdisc_rates.append(float(value[:-4]))
            else:
                raise ValueError(f"unexpected TBF rate {value}")
        if len(fields) == 3 and all(part.isdecimal() for part in fields):
            memory.append(tuple(map(int, fields)))
        if fields[0] in counters:
            counters[fields[0]].append(int(fields[1]))
        if fields[0] == "WAN_OPTIONS":
            _, index, queue, lowat = fields
            if index in wan_options:
                raise ValueError("duplicate WAN settings")
            wan_options[index] = queue, int(lowat)
        if fields[0] == "TUNNEL":
            _, index, key, near, far = fields
            if (index, key) in tunnel or near != "0" or far != "0":
                raise ValueError(f"invalid tunnel snapshot {line}")
            tunnel.add((index, key))
        if fields[0] == "RECEIVE_BUFFER":
            _, index, initial, maximum = fields
            if index in buffers:
                raise ValueError("duplicate buffer snapshot")
            buffers[index] = int(initial), int(maximum)
        if fields[0] == "SERVER_RETRANS_TOTAL":
            _, index, total = fields
            if index in server_totals:
                raise ValueError("duplicate server counter")
            server_totals[index] = int(total)
        if fields[0] == "ENDPOINT_CC":
            _, index, stream, role, cc = fields
            key = index, int(stream), role
            if key in endpoint_cc:
                raise ValueError("duplicate endpoint CC")
            endpoint_cc[key] = cc
        if fields[0] == "ACCEPT":
            _, index, stream, when = fields
            key = index, int(stream)
            if key in accept_times:
                raise ValueError("duplicate accept timestamp")
            accept_times[key] = float(when)
        if fields[0] == "DOWNLOAD_STATS":
            if has_download_stats or fields != ["DOWNLOAD_STATS", "1"]:
                raise ValueError("invalid TCP_INFO version")
            has_download_stats = True
        if fields[0] == "DOWNLOAD_INFO":
            _, index, stream, sent, resent, busy, stalled, segments, window = fields
            key = index, int(stream)
            if key in downloads:
                raise ValueError("duplicate download statistics")
            sent, resent, busy, stalled = map(int, (sent, resent, busy, stalled))
            if not (0 <= resent < sent and 0 <= stalled <= busy and int(segments) >= 0 and int(window) >= 0):
                raise ValueError("invalid download statistics")
            downloads[key] = sent, resent, busy, stalled
            if index in gro_flags:
                sender_retrans[key] = int(segments)
        if fields[0] == "ACK_STATS":
            if has_ack_stats or trials or fields != ["ACK_STATS", "1"]:
                raise ValueError("invalid ACK statistics version")
            has_ack_stats = True
        if fields[0] == "ACK_OPTIONS":
            _, index, quick, defer = fields
            if index in ack_options:
                raise ValueError("duplicate ACK options")
            ack_options[index] = int(quick), int(defer)
        if fields[0] == "ACK_SAMPLE":
            _, index, stream, segments, count, total, peak = fields
            key = index, int(stream)
            segments, count, total, peak = map(int, (segments, count, total, peak))
            if key in ack_samples or min(segments, count, peak) <= 0 or not peak <= total <= peak * count:
                raise ValueError("inconsistent ACK sample")
            ack_samples[key] = segments, count, total, peak
        if fields[0] == "STARTFLOW":
            _, index, stream, *values = fields
            key = index, int(stream)
            if index != str(len(trials)) or key not in ack_samples or key in growth_samples:
                raise ValueError("misplaced startup trace")
            traces.setdefault(key, []).append(tuple(map(int, values)))
        if fields[0] == "GRO_FLOW":
            _, index, stream, ms, us, retrans, dsack, reorder = fields
            key = index, int(stream)
            if (index != str(len(trials)) or index not in gro_flags or key not in sender_retrans
                    or key not in traces or key in growth_samples):
                raise ValueError("misplaced WAN GRO sender trace")
            gro_samples.setdefault(key, []).append(tuple(map(int, (ms, us, retrans, dsack, reorder))))
        if fields[0] == "GROWTH":
            _, index, stream, us, cwnd, mss, sent, resent = fields
            key = index, int(stream)
            if key in growth_samples or index != str(len(trials)) or key not in ack_samples:
                raise ValueError("misplaced or duplicate growth sample")
            growth_samples[key] = tuple(map(int, (us, cwnd, mss, sent, resent)))
        if fields[0] == "WINDOW_SAMPLE":
            _, index, stream, count, total, peak = fields
            key = index, int(stream)
            count, total, peak = map(int, (count, total, peak))
            if (key in window_samples or key not in ack_samples or count != ack_samples[key][1] or
                    not 0 <= peak <= total <= peak * count):
                raise ValueError("inconsistent send window sample")
            window_samples[key] = count, total, peak
        if fields[0] == "CLAMP":
            _, value = fields
            index = str(len(trials))
            if not trials or index in clamps:
                raise ValueError("misplaced or duplicate clamp")
            clamps[index] = int(value)
        if fields[0] == "PATH_QUEUE":
            _, index, device, phase, kind, handle, sent, packets, dropped = fields
            key = index, device, phase
            values = tuple(map(int, (sent, packets, dropped)))
            if (index != str(len(trials)) or key in queues or min(values) < 0 or
                    not re.fullmatch(r"[0-9a-f]+:", handle)):
                raise ValueError("invalid or duplicate path queue counters")
            queues[key] = kind, handle, *values
        if fields[0] == "HEADROOM":
            index = str(len(trials))
            _, soft_flag, early_flag = fields
            if index not in credit_ratios or index in headroom or index in clamps:
                raise ValueError("misplaced or duplicate headroom settings")
            headroom[index] = soft_flag, early_flag
        if fields[0] == "CADENCE":
            index = str(len(trials))
            _, interval = fields
            if index not in headroom or index in intervals or index in clamps:
                raise ValueError("misplaced or duplicate opening timer")
            intervals[index] = int(interval)
        if fields[0] == "SETTLE":
            index = str(len(trials))
            _, kib = fields
            if index not in intervals or index in targets or index in clamps:
                raise ValueError("misplaced or duplicate duplex target")
            targets[index] = int(kib)
        if fields[0] == "STAGGER":
            index = str(len(trials))
            _, gap = fields
            if index not in thresholds or index in spacings or index in clamps:
                raise ValueError("misplaced or duplicate window spacing")
            spacings[index] = int(gap)
        if fields[0] == "CAPACITY":
            index = str(len(trials))
            _, flag = fields
            if index not in spacings or index in enabled_buffers or index in clamps:
                raise ValueError("misplaced or duplicate buffer policy")
            enabled_buffers[index] = int(flag)
        if fields[0] == "REJOIN":
            index = str(len(trials))
            _, flag = fields
            if index not in enabled_buffers or index in rejoin_flags or index in clamps:
                raise ValueError("misplaced or duplicate rejoin policy")
            rejoin_flags[index] = int(flag)
        if fields[0] == "IDLE_STEP":
            index = str(len(trials))
            _, flag = fields
            if index not in rejoin_flags or index in idle_flags or index in clamps:
                raise ValueError("misplaced or duplicate idle recovery policy")
            idle_flags[index] = int(flag)
        if fields[0] == "TRIM":
            index = str(len(trials))
            _, flag = fields
            if index not in rejoin_flags or index in trim_flags or index in clamps:
                raise ValueError("misplaced or duplicate window reduction policy")
            trim_flags[index] = int(flag)
        if fields[0] == "WAKE":
            index = str(len(trials))
            if (len(fields) != 13 or index not in rejoin_flags or index in lift_ends
                    or int(fields[2]) != len(lift_checks.get(index, ()))
                    or (index, int(fields[2]) + 1) in buffer_sizes):
                raise ValueError("misplaced download resumption")
            wakes.setdefault(index, []).append(tuple(map(int, fields[1:])))
        if fields[0] == "RCVMEM":
            index = str(len(trials))
            _, tick, epoch, begin, end, size = fields
            key = index, int(tick)
            if (index not in enabled_buffers or key in buffer_sizes or key in resizes
                    or key[1] != len(lift_checks.get(index, ())) + 1):
                raise ValueError("misplaced or duplicate receive buffer update")
            buffer_sizes[key] = tuple(map(int, (epoch, begin, end, size)))
        if fields[0] == "PAUSE_PAIR":
            _, stream, epoch, begin, end, sent = fields
            key = str(len(trials)), int(stream)
            if key in sender_pauses:
                raise ValueError("duplicate download pause")
            sender_pauses[key] = float(epoch), float(begin), float(end), int(sent)
        if fields[0] == "RESCUE":
            index = str(len(trials))
            _, span = fields
            if index not in spacings or index in blends or index in clamps:
                raise ValueError("misplaced or duplicate opening blend")
            blends[index] = int(span)
        if fields[0] == "RAMP_END":
            index = str(len(trials))
            _, tick, epoch, begin, end = fields
            if (index not in blends or index not in opening_loads or index in ramp_ends
                    or int(tick) != len(opening_traces.get(index, ())) + 1):
                raise ValueError("misplaced or duplicate ramp completion")
            ramp_ends[index] = tuple(map(int, (tick, epoch, begin, end)))
        if fields[0] == "BIAS":
            index = str(len(trials))
            _, bias = fields
            if index not in spacings or index in biases or index in clamps:
                raise ValueError("misplaced or duplicate opening bias")
            biases[index] = int(bias)
        if fields[0] in ("RANKING", "SHARES"):
            index = str(len(trials))
            tick = int(fields[1])
            if (index not in biases or index not in opening_loads or index in lift_checks
                    or tick != 1 + len(opening_traces.get(index, ()))):
                raise ValueError("misplaced opening allocation")
            if fields[0] == "RANKING":
                if index in rankings:
                    raise ValueError("duplicate opening order")
                rankings[index] = tuple(map(int, fields[1:]))
            else:
                if index not in rankings or (index, tick) in shares:
                    raise ValueError("unranked or duplicate opening allocation")
                shares[index, tick] = tuple(map(int, fields[2:]))
        if fields[0] == "RESIZE_ABORT":
            raise ValueError("group changed during window update")
        if fields[0] == "RESIZE":
            index = str(len(trials))
            key = index, int(fields[1])
            if (index not in spacings or index not in clamps or index in lift_ends or key in resizes
                    or key[1] != len(lift_checks.get(index, ())) + 1):
                raise ValueError("misplaced or duplicate window update")
            resizes[key] = tuple(map(int, fields[2:]))
        if fields[0] == "CRUISE":
            index = str(len(trials))
            _, threshold = fields
            if index not in takeoff or index in thresholds or index in clamps:
                raise ValueError("misplaced or duplicate growth threshold")
            thresholds[index] = int(threshold)
        if fields[0] == "DOWNLOAD_RATIO":
            index = str(len(trials))
            _, ratio = fields
            if index not in thresholds or index in download_ratios or index in clamps:
                raise ValueError("misplaced or duplicate download growth ratio")
            download_ratios[index] = int(ratio)
        if fields[0] == "FLIGHT8":
            index = str(len(trials))
            _, flag = fields
            if index not in download_ratios or index in flight_flags or index in clamps:
                raise ValueError("misplaced or duplicate balanced growth policy")
            flight_flags[index] = int(flag)
        if fields[0] == "REBOUND":
            index = str(len(trials))
            _, flag = fields
            if index not in flight_flags or index in rebound_flags or index in clamps:
                raise ValueError("misplaced or duplicate rebound policy")
            rebound_flags[index] = int(flag)
        if fields[0] == "FAMILY_START":
            if family_start or kernel is not None or fields[1:] != list(map(str, FAMILY_MS)):
                raise ValueError("invalid family receiver schedule")
            family_start = True
        if fields[0] == "FAMILY_RX":
            _, idx, stream, role, *values = fields
            key = idx, int(stream), role
            if (not family_start or idx != str(len(trials)) or key in family_blocks
                    or key not in early or len(values) != len(FAMILY_MS)):
                raise ValueError("missing, duplicate or misplaced family receiver sample")
            counts = tuple(map(int, values))
            if counts[0] < 0 or counts != tuple(sorted(counts)) or counts[-1] > early[key][0]:
                raise ValueError("inconsistent family receiver totals")
            family_blocks[key] = counts
        if fields[0] == "CLIENT_START":
            if client_start or kernel is not None or fields[1:] != list(map(str, CLIENT_MS)):
                raise ValueError("invalid client startup schedule")
            client_start = True
        if fields[0] == "CLIENT_RX":
            _, idx, stream, *values = fields
            key = idx, int(stream), "client"
            if (not client_start or idx != str(len(trials)) or key in client_blocks
                    or key not in early or len(values) != len(CLIENT_MS)):
                raise ValueError("missing, duplicate or misplaced client startup sample")
            counts = tuple(map(int, values))
            if not 0 <= counts[0] or counts != tuple(sorted(counts)) or counts[-1] > early[key][0]:
                raise ValueError("inconsistent client startup totals")
            client_blocks[key] = counts
        if fields[0] == "ACTIVE_LOAD":
            _, idx, quiet = fields
            if idx != str(len(trials)) or idx in active_loads or quiet not in ("0", "4", "6"):
                raise ValueError("invalid download workload")
            active_loads[idx] = int(quiet)
        if fields[0] == "SHARE_LOAD":
            _, idx, number = fields
            if (idx != str(len(trials)) or idx in paced or active_loads.get(idx) != 0
                    or number not in ("0", "4")):
                raise ValueError("invalid number of paced downloads")
            paced[idx] = int(number)
        if fields[0] == "SHARE_PACE":
            _, stream, epoch, begin, end, sent, blocks, drained = fields
            key = str(len(trials)), int(stream)
            if key[0] not in paced or key in senders:
                raise ValueError("misplaced or duplicate paced server")
            senders[key] = float(epoch), float(begin), float(end), int(sent), int(blocks), float(drained)
        if fields[0] == "FAMILY_DIAL":
            idx = str(len(trials))
            if len(fields) != 7 or active_flags.get(idx) not in (0, 5, 6):
                raise ValueError("unexpected family dial")
            family_dials.setdefault(idx, []).append(tuple(map(int, fields[1:])))
        if fields[0] == "ACTIVE8":
            idx = str(len(trials))
            if (coast_flags.get(idx) != 1 or idx not in active_loads or idx in guard_flags
                    or idx in active_flags or len(fields) != 2 or fields[1] not in (*"0123456789", "10", "11", "12", "13")):
                raise ValueError("invalid active window policy")
            active_flags[idx] = int(fields[1])
        if fields[0] in ("ACTIVE_PHASE", "ACTIVE_PAUSE"):
            idx = str(len(trials))
            if idx not in active_loads:
                raise ValueError("missing active window workload")
            if fields[0] == "ACTIVE_PHASE":
                _, run, stream, *parts = fields
                key = idx, int(stream)
                if run != idx or key in active_phases:
                    raise ValueError("duplicate or misplaced download phase")
                active_phases[key] = tuple(map(int, parts))
            else:
                _, stream, epoch, begin, end, blocks = fields
                key = idx, int(stream)
                if key in active_stops:
                    raise ValueError("duplicate active download pause")
                active_stops[key] = float(epoch), float(begin), float(end), int(blocks)
        if fields[0] in ("ACTIVE_RX", "ACTIVE_END", "ACTIVE_OFFSET"):
            idx = str(len(trials))
            key = idx, int(fields[1])
            count = len(lift_checks.get(idx, ()))
            if idx not in active_flags or idx in lift_ends:
                raise ValueError("misplaced active window sample")
            if fields[0] == "ACTIVE_OFFSET":
                if (active_flags[idx] not in (4, 7, 8, 9, 10, 11, 13) or key in active_offsets or key[1] != count + 1
                        or key in active_samples or len(fields) != 10):
                    raise ValueError("incorrect download offset sample")
                active_offsets[key] = dict(tuple(map(int, item.split(":"))) for item in fields[2:])
            elif fields[0] == "ACTIVE_RX":
                if key in active_samples or key[1] != count + 1 or len(fields) != 12:
                    raise ValueError("incorrect active window sequence")
                counts = dict(tuple(map(int, pair.split(":"))) for pair in fields[4:])
                active_samples[key] = int(fields[2]), int(fields[3]), counts
            else:
                if key in active_ends or key[1] != count or count == 0 or len(fields) != 7:
                    raise ValueError("incorrect active window restore")
                active_ends[key] = tuple(map(int, fields[2:]))
        if fields[0] == "MINFLOW":
            index = str(len(trials))
            if (coast_flags.get(index) != 1 or index in guard_flags or index in min_steps
                    or fields[1:] not in (["0"], ["64"])):
                raise ValueError("invalid minimum download credit")
            min_steps[index] = int(fields[1])
        if fields[0] == "DOWN_TS":
            idx = str(len(trials))
            if (len(fields) != 3 or fields[1] != idx or idx in down_stamps or fields[2] not in ("0", "1")):
                raise ValueError("invalid download timestamp selection")
            down_stamps[idx] = int(fields[2])
        if fields[0] == "DOWN_GAP":
            idx = str(len(trials))
            if (len(fields) != 3 or fields[1] != idx or idx in down_gaps or fields[2] not in ("625", "1250", "1875")):
                raise ValueError("invalid download spacing")
            down_gaps[idx] = int(fields[2])
        if fields[0] == "SACK_TIMER":
            if len(fields) != 10 or fields[1] != str(len(trials)):
                raise ValueError("invalid SACK timer record")
            timer_records.append(fields[1:])
        if fields[0] == "SACK_LIMIT":
            if len(fields) != 12 or fields[1] != str(len(trials)):
                raise ValueError("invalid SACK count record")
            limit_records.append(fields[1:])
        if fields[0] == "RECOVERY":
            if len(fields) != 10 or fields[1] != str(len(trials)):
                raise ValueError("invalid recovery record")
            key = fields[1], int(fields[2])
            if key not in traces or key in growth_samples:
                raise ValueError("misplaced recovery trace")
            recovery_samples.setdefault(key, []).append(tuple(map(int, fields[3:])))
        if fields[0] == "BATCH8":
            idx = str(len(trials))
            if (len(fields) != 3 or fields[1] != idx or idx in batch_flags or fields[2] not in ("65535", "24")):
                raise ValueError("invalid WAN GSO segment count")
            batch_flags[idx] = int(fields[2])
        if fields[0] == "BURST8":
            idx = str(len(trials))
            if (coast_flags.get(idx) not in (1, 8) or idx in burst_flags or fields[1:] not in (["bbr_m1"], ["bbr_m2"])):
                raise ValueError("invalid WAN burst setting")
            burst_flags[idx] = int(fields[1][-1])
        if fields[0] in ("BURST_LINK", "CREST_LINK"):
            _, idx, dev, ms, begin, end, sent, lost, backlog = fields
            if idx != str(len(trials)) or dev not in ("u", "d"):
                raise ValueError("misplaced duplex counter")
            samples = crest_links if fields[0] == "CREST_LINK" else burst_links
            samples.setdefault((idx, dev), []).append((int(ms), float(begin), float(end), int(sent),
                                                       int(lost), int(backlog)))
        if fields[0] == "CROSS_LINK":
            _, idx, ms, epoch, begin, end, sent, lost = fields
            if idx != str(len(trials)):
                raise ValueError("misplaced downlink crossing counter")
            cross_links.setdefault(idx, []).append((int(ms), float(epoch), float(begin), float(end),
                                                    int(sent), int(lost)))
        if fields[0] == "CROSS_TICK":
            _, seq, begin, end = fields
            idx = str(len(trials))
            n = len(cross_ticks.get(idx, ()))
            if (idx not in coast_flags or idx in lift_ends or int(seq) != n
                    or n != len(lift_checks.get(idx, ())) or len(arrivals.get(idx, ())) != n + 1):
                raise ValueError("misplaced crossing timestamp")
            cross_ticks.setdefault(idx, []).append((int(begin), int(end)))
        if fields[0] == "COAST8":
            index = str(len(trials))
            if (index not in rebound_flags or index in guard_flags or index in coast_flags
                    or fields[1:] not in (["0"], ["1"], ["2"], ["3"], ["4"], ["5"], ["6"], ["7"], ["8"])):
                raise ValueError("invalid, duplicate or misplaced duplex hold policy")
            coast_flags[index] = int(fields[1])
        if fields[0] in ("DAMP8", "DAMPSTART"):
            index = str(len(trials))
            limit = 6 if fields[0] == "DAMPSTART" else None
            if damp_flags and limit != damp_limit:
                raise ValueError("mixed duplex disorder schedules")
            damp_limit = limit
            if (index not in inlet_flags or index in damp_flags or index in clamps
                    or fields[1:] not in (["0"], ["2048"])):
                raise ValueError("invalid, duplicate or misplaced duplex disorder threshold")
            damp_flags[index] = int(fields[1])
        if fields[0] == "STRETCH":
            index = str(len(trials))
            if (index not in inlet_flags or index in ceilings or index in clamps
                    or fields[1:] not in (["3200"], ["4096"])):
                raise ValueError("invalid, duplicate or misplaced duplex ceiling")
            ceilings[index] = int(fields[1])
        if fields[0] == "GUARD8":
            index = str(len(trials))
            _, flag = fields
            if index not in rebound_flags or index in guard_flags or index in inlet_flags or index in clamps:
                raise ValueError("misplaced or duplicate duplex guard policy")
            guard_flags[index] = int(flag)
        if fields[0] == "ARRIVAL":
            index = str(len(trials))
            seq = int(fields[1])
            if (index not in guard_flags or index not in clamps or index in lift_ends
                    or seq != len(arrivals.get(index, ())) or (seq and seq != len(lift_checks.get(index, ())) + 1)):
                raise ValueError("misplaced or duplicate arrival counters")
            ports = range(5108 + 16 * int(index), 5116 + 16 * int(index))
            by_port = dict(tuple(map(int, pair.split(":"))) for pair in fields[2:])
            if len(fields) != 10 or by_port.keys() != set(ports):
                raise ValueError("incorrect arrival ports")
            values = tuple(by_port[port] for port in ports)
            previous = arrivals[index][-1] if seq else (0,) * 8
            if any(not a <= b <= 0xffffffff for a, b in zip(previous, values)):
                raise ValueError("invalid arrival counter")
            arrivals.setdefault(index, []).append(values)
        if fields[0] == "INLET":
            index = str(len(trials))
            if len(fields) == 3 and fields[2] == "64":
                start = 64
            elif len(fields) == 2:
                start = 1024
            else:
                raise ValueError("invalid LAN upload threshold")
            if index not in rebound_flags or index in inlet_flags or index in clamps:
                raise ValueError("misplaced or duplicate LAN upload policy")
            inlet_flags[index] = int(fields[1]), start
        if fields[0] == "INLET_SET":
            index = str(len(trials))
            _, port, amount, kib = fields
            key = index, int(port) - 5100 - 16 * int(index)
            if (index not in inlet_flags or key in inlet_changes or key in legs
                    or (key in slots) != (inlet_flags[index][1] == 1024)):
                raise ValueError("misplaced or duplicate LAN upload trigger")
            inlet_changes[key] = int(amount), int(kib)
        if fields[0] == "INLET_Q":
            index = str(len(trials))
            _, port, ms, at, size, window, waiting = fields
            key = index, int(port) - 5100 - 16 * int(index), int(ms)
            if index not in inlet_flags or key in inlet_queues or key not in unsent or key[:2] in legs:
                raise ValueError("misplaced or duplicate LAN queue sample")
            inlet_queues[key] = tuple(map(int, (at, size, window, waiting)))
        if fields[0] == "FLIGHT_BUF":
            index = str(len(trials))
            _, seq, window, size = fields
            key = index, int(seq)
            if (index not in flight_flags or key in flight_buffers or index in lift_ends
                    or key[1] != len(lift_checks.get(index, ())) + 1):
                raise ValueError("misplaced or duplicate recovery buffer")
            flight_buffers[key] = int(window), int(size)
        if fields[0] == "FLIGHT_LINK":
            _, index, epoch, start, end, before, reverse, after, restored = fields
            if index != str(len(trials)) or index in flight_links or index in flight_flags:
                raise ValueError("misplaced or duplicate delay sample")
            # Keep half-microsecond ties exact until the elapsed time is rounded.
            try:
                times = tuple(map(Decimal, (epoch, start, end)))
            except InvalidOperation as exc:
                raise ValueError("invalid delay sample time") from exc
            if not all(t.is_finite() for t in times):
                raise ValueError("invalid delay sample time")
            flight_links[index] = (*times, int(before), int(reverse), int(after), int(restored))
        if fields[0] == "TAKEOFF":
            index = str(len(trials))
            _, pivot, late = fields
            if index not in headroom or index in takeoff or index in clamps:
                raise ValueError("misplaced or duplicate two-stage credit settings")
            takeoff[index] = int(pivot), int(late)
        if fields[0] == "CREDIT":
            index = str(len(trials))
            _, ratio = fields
            if not trials or index in credit_ratios or index in clamps:
                raise ValueError("misplaced or duplicate startup credit ratio")
            credit_ratios[index] = int(ratio)
        if fields[0] == "OPENLOAD":
            index = str(len(trials))
            if index not in clamps or index in opening_loads or index in opening_traces:
                raise ValueError("misplaced or duplicate opening upload check")
            opening_loads[index] = tuple(map(int, fields[1:]))
        if fields[0] == "RANK":
            index = str(len(trials))
            port, position, clamp = map(int, fields[1:])
            stream = port - 5100 - 16 * int(index)
            group = ranks.setdefault(index, {})
            if index not in opening_loads or index in opening_traces or stream in group:
                raise ValueError("misplaced or duplicate download rank")
            group[stream] = position, clamp
        if fields[0] == "PERFLOW":
            index = str(len(trials))
            series = per_flow.setdefault(index, [])
            if index not in opening_loads or len(series) != len(opening_traces.get(index, [])):
                raise ValueError("misplaced per-flow sample")
            series.append(tuple(map(int, fields[1:])))
        if fields[0] == "BOOST":
            index = str(len(trials))
            if index not in opening_traces or index in decisions or index in lift_checks or index in lift_ends:
                raise ValueError("misplaced or duplicate early lift")
            decisions[index] = tuple(map(int, fields[1:]))
        if fields[0] == "OPENING":
            index = str(len(trials))
            if index not in clamps or index in lift_checks or index in lift_ends or index in decisions:
                raise ValueError("misplaced opening trace")
            opening_traces.setdefault(index, []).append(tuple(map(int, fields[1:])))
        if fields[0] == "FRONT":
            index = str(len(trials))
            if index not in lift_checks or index in lift_ends or len(lift_checks[index]) != len(front_samples.get(index, ())) + 1:
                raise ValueError("misplaced fastest-stream measurement")
            front_samples.setdefault(index, []).append(tuple(map(int, fields[1:])))
        if fields[0] in ("LIFT", "LIFT_END"):
            index = str(len(trials))
            if index not in clamps or index in lift_ends:
                raise ValueError("misplaced adaptive window measurement")
            values = tuple(map(int, fields[1:]))
            if fields[0] == "LIFT":
                lift_checks.setdefault(index, []).append(values)
            else:
                lift_ends[index] = values
        if fields[0] == "STAGE":
            index = str(len(trials))
            if index not in clamps or index in stages:
                raise ValueError("misplaced or duplicate window transition")
            stages[index] = tuple(map(int, fields[1:]))
        if fields[0] == "EARLY":
            _, index, stream, role, half, first = fields
            key = index, int(stream), role
            if index != str(len(trials)) or key in early:
                raise ValueError("misplaced or duplicate startup sample")
            early[key] = int(half), int(first)
        if fields[0] == "RAMP_MAX":
            if trials or ramp_max or fields != ["RAMP_MAX", "16777216"]:
                raise ValueError("unexpected VM socket buffer limit")
            ramp_max = True
        if fields[0] == "RAMP":
            index = str(len(trials))
            if index not in dial_gaps or index in ramps:
                raise ValueError("misplaced or duplicate receive ramp")
            ramps[index] = tuple(map(int, fields[1:]))
        if fields[0] == "DIAL":
            index = str(len(trials))
            seq, wait, step = map(int, fields[1:])
            if (index not in groups or trials[index][0] != MIXED_GAP
                    or seq != dial_trace.get(index, 0) + 1 or not 0 <= wait <= 30000
                    or (seq == 1 and wait != 0) or step != (1250 if wait >= 12000 else 1875)):
                raise ValueError("invalid mixed dial reservation")
            dial_trace[index] = seq
        if fields[0] == "GROUP":
            index = str(len(trials))
            if index not in dial_gaps or index in groups:
                raise ValueError("misplaced or duplicate download group")
            groups[index] = tuple(map(int, fields[1:]))
        if fields[0] == "EGRESS":
            _, index, phase, ipip, bulk4, tcp, bulk6 = fields
            snapshot = tuple(map(int, (ipip, bulk4, tcp, bulk6)))
            if (index != str(len(trials)) or (index, phase) in egress or
                    not 0 <= snapshot[1] <= snapshot[0] or not 0 <= snapshot[3] <= snapshot[2]):
                raise ValueError("invalid WAN packet counters")
            egress[index, phase] = snapshot
        if fields[0] == "UPLOAD":
            _, port, policy, lowat, priority = fields
            key = str(len(trials)), int(port) - 5100 - 16 * len(trials)
            if key in uploads:
                raise ValueError("duplicate upload socket")
            uploads[key] = policy, int(lowat), int(priority)
        if fields[0] == "WANSPACE":
            index = str(len(trials))
            if index not in lift_checks or index in lift_ends or index in wan_buffers:
                raise ValueError("misplaced or duplicate WAN buffer measurement")
            wan_buffers[index] = tuple(map(int, fields[1:]))
        if fields[0] == "LANSOCK":
            _, port, kib, size, received = fields
            key = str(len(trials)), int(port) - 5100 - 16 * len(trials)
            if key in lan_sockets:
                raise ValueError("duplicate LAN socket")
            lan_sockets[key] = int(kib), int(size), int(received)
        if fields[0] == "OVERLAP":
            port, mib, count, age, target, elapsed = map(int, fields[1:])
            key = str(len(trials)), port - 5100 - 16 * len(trials)
            overlap_samples.setdefault(key, []).append((mib, count, age, target, elapsed))
        if fields[0] == "LEAD":
            port, amount, active, target, elapsed = map(int, fields[1:])
            index = str(len(trials))
            key = index, port - 5100 - 16 * int(index)
            if not trials or key in pauses:
                raise ValueError("misplaced or duplicate upload pause")
            pauses[key] = amount, active, target, elapsed
        if fields[0] == "SPREAD":
            _, gap = fields
            index = str(len(trials))
            if not trials or index in gaps or index in headroom:
                raise ValueError("misplaced or duplicate upload restart setting")
            gaps[index] = int(gap)
        if fields[0] == "SLOT":
            index = str(len(trials))
            _, port, *values = fields
            stream = int(port) - 5100 - 16 * int(index)
            key = index, stream
            if index not in gaps or key in slots or key in legs or (index, stream, 500) in unsent:
                raise ValueError("misplaced or duplicate bulk restart")
            slots[key] = tuple(map(int, values))
        if fields[0] == "TXPLAN":
            index = str(len(trials))
            _, budget = fields
            if index not in targets or index in tx_plans or index in clamps:
                raise ValueError("misplaced or duplicate send memory setting")
            tx_plans[index] = int(budget)
        if fields[0] == "TXBUF":
            index = str(len(trials))
            _, port, *values = fields
            key = index, int(port) - 5100 - 16 * int(index)
            if index not in tx_plans or key not in slots or key in tx_samples or key in legs:
                raise ValueError("misplaced or duplicate send buffer trace")
            tx_samples[key] = tuple(map(int, values))
        if fields[0] == "RESTORE":
            raise ValueError("unexpected late download in synchronized trial")
        if fields[0] == "SOLO":
            _, port, policy, start, at, fresh, active, mark = fields
            index = str(len(trials))
            stream = int(port) - 5100 - 16 * int(index)
            key = index, stream
            if index not in headroom or key in choices or key in legs or (index, stream, 500) in unsent:
                raise ValueError("misplaced or duplicate solo decision")
            choices[key] = policy, *map(int, (start, at, fresh, active, mark))
        if fields[0] == "UNSENT":
            _, port, epoch, ms, at, mark, queued, tx, lost = fields
            index = str(len(trials))
            stream = int(port) - 5100 - 16 * int(index)
            key = index, stream, int(ms)
            if index not in headroom or key in unsent or (index, stream) in legs:
                raise ValueError("misplaced or duplicate WAN sample")
            unsent[key] = tuple(map(int, (epoch, at, mark, queued, tx, lost)))
        if fields[0] == "LEGS":
            _, port, lan, tx, retry, segs, wan, sent, resent, segments = fields
            index = str(len(trials))
            stream = int(port) - 5100 - 16 * int(index)
            if not trials or (index, stream) in legs:
                raise ValueError("misplaced or duplicate relay leg")
            mode = trials[index][0]
            expected_wan = "cubic" if mode == WAN_CUBIC else WAN_GAIN.get(mode, "bbr")
            # The untimed first transfer always uses the stock algorithm.
            if kernel in MARGIN_KERNELS and index != "1":
                if not margin_records or margin_records[-1][0] != index:
                    raise ValueError("missing WAN margin setting")
                expected_wan = "bbr_m" + margin_records[-1][2]
            if wan != expected_wan or lan != ("cubic" if mode in LAN_CUBIC else "bbr"):
                raise ValueError("unexpected congestion control on relay socket")
            legs[index, stream] = (int(tx), int(retry), int(segs)), (int(sent), int(resent), int(segments))
        if fields[0] == "PREFIX":
            _, port, kib, count, writes, largest = fields
            index = str(len(trials))
            key = index, int(port) - 5100 - 16 * int(index)
            if key not in slots or key in prefixes or key in legs:
                raise ValueError("misplaced or duplicate upload prefix")
            prefixes[key] = int(kib), int(count), int(writes), int(largest)
        if fields[0] == "ORDER_PC":
            _, index, phase, threshold, mask, *counts = fields
            if index != str(len(trials)) or index not in trials or index in timers or len(counts) != 6:
                raise ValueError("misplaced or malformed PC counters")
            peers.setdefault(index, []).append((phase, int(threshold), mask, *map(int, counts)))
        if fields[0] in ("REORDER_BEGIN", "REORDER_END"):
            _, port, *values = fields
            index = str(len(trials))
            key = index, int(port) - 5100 - 16 * int(index)
            start = fields[0] == "REORDER_BEGIN"
            if (not trials or key in legs or key in order_end or start == (key in order_begin)
                    or len(peers.get(index, [])) != 2):
                raise ValueError("misplaced or duplicate socket reordering sample")
            records = order_begin if start else order_end
            records[key] = tuple(map(int, values))
        if fields[0] == "DOWN_COPY":
            _, port, kib, n, writes, peak = fields
            index = str(len(trials))
            key = index, int(port) - 5100 - 16 * int(index)
            if not trials or key in bodies or key in legs:
                raise ValueError("misplaced or duplicate download copy")
            bodies[key] = int(kib), int(n), int(writes), int(peak)
        if fields[0] == "CPUSET8":
            index = str(len(trials))
            if (len(fields) != 3 or fields[1] != index or fields[2] not in ("255", "192")
                    or index in cpu_masks or index in cpu_samples or (index, "before", "lan") not in tables):
                raise ValueError("invalid or duplicate relay CPU mask")
            cpu_masks[index] = int(fields[2])
        if fields[0] == "CPUSET_SAMPLE":
            index = str(len(trials))
            if (len(fields) != 6 + 8 * 3 or fields[1] != index or index not in cpu_masks
                    or len(cpu_placements.get(index, ())) != len(cpu_samples.get(index, ()))):
                raise ValueError("invalid relay CPU placement sample")
            cpu_placements.setdefault(index, []).append(tuple(map(int, fields[2:])))
        if fields[0] == "RELAY_CPU":
            _, index, pid, mark, epoch, start, end, cpu, busy, idle, soft, steal = fields
            if index != str(len(trials)) or (index, "before", "lan") not in tables or index in timers:
                raise ValueError("misplaced CPU sample")
            cpu_samples.setdefault(index, []).append((
                int(pid), int(mark), float(epoch), float(start), float(end),
                int(cpu), int(busy), int(idle), int(soft), int(steal)))
        if fields[0] == "WORKERS":
            index = str(len(trials))
            if index in timers or (index, "after", "lan") not in tables:
                raise ValueError("misplaced or duplicate Go timer record")
            timers[index] = tuple(map(int, fields[1:]))
        if fields[0] == "RFS":
            _, index, phase, dev, size = fields
            key = index, phase, dev
            if (index != str(len(trials)) or key in tables or (index, "lan") not in masks
                    or (phase == "after") != (len(events.get(index, [])) == len(HYSTART_MS))):
                raise ValueError("misplaced or duplicate RFS readback")
            tables[key] = int(size)
        if fields[0] == "HYSTART":
            _, index, ms, origin, start, end, train, tcwnd, delay, dcwnd = fields
            if (index != str(len(trials)) or (index, "before", "lan") not in tables
                    or (index, "after", "global") in tables):
                raise ValueError("misplaced HyStart sample")
            events.setdefault(index, []).append((int(ms), float(origin), float(start), float(end),
                                                 int(train), int(tcwnd), int(delay), int(dcwnd)))
        if fields[0] == "RPS_MASK":
            _, index, dev, value = fields
            if index != str(len(trials)) or (index, dev) in masks:
                raise ValueError("misplaced or duplicate receive CPU mask")
            masks[index, dev] = value
        if fields[0] == "SOFTNET":
            _, index, phase, cpu, processed, dropped, squeeze, rps = fields
            if any(len(v) != 8 or set(v) - set("0123456789abcdef") for v in fields[3:]):
                raise ValueError("invalid softnet fields")
            key = index, phase, int(cpu, 16)
            if index != str(len(trials)) or key in snapshots:
                raise ValueError("misplaced or duplicate CPU snapshot")
            snapshots[key] = tuple(int(v, 16) for v in (processed, dropped, squeeze, rps))
        if fields[-1].startswith("lab-start-us="):
            index = str(len(trials))
            if index in dial_gaps:
                raise ValueError("duplicate relay start interval")
            dial_gaps[index] = int(fields[-1].split("=")[1])
        if fields[0] == "CASE":
            _, index, mode, direction, mib = fields
            if index != str(len(trials) + 1) or direction not in ("up", "down", "down8", "both", "solo4", "solo6"):
                raise ValueError(f"invalid trial {line}")
            if mib in DURATIONS:
                if rate is None:
                    raise ValueError("missing ISP rate for timed test")
                windows[index] = {}
            elif not 1 <= int(mib) <= 512:
                raise ValueError("invalid transfer size")
            trials[index] = (mode, direction, mib, {})
        if fields[0] == "WINDOW":
            _, index, stream, role, epoch, count, sample = fields
            key = int(stream), role
            records = windows[index]
            if (key not in trials[index][3] or key in records or
                    not 0 <= int(sample) <= int(count) or int(count) <= 0):
                raise ValueError(f"inconsistent window {line}")
            records[key] = float(epoch), int(count), int(sample)
        if fields[0] == "FLOW":
            _, index, stream, role, direction, start, end = fields
            mode, expected, mib, flows = trials[index]
            stream = int(stream)
            if stream not in stream_ids(expected):
                raise ValueError(f"unexpected stream {line}")
            if expected == "both":
                expected = "up" if stream < 8 else "down"
            elif expected in ("down8", "solo4", "solo6"):
                expected = "down"
            start, end = float(start), float(end)
            if (role not in ("client", "server") or
                    (stream, role) in flows or direction != expected or
                    not 0 <= start < end or not math.isfinite(end)):
                raise ValueError(f"inconsistent flow {line}")
            flows[stream, role] = (direction, start, end)
        if fields[0] == "RETRANS":
            _, index, retrans = fields
            flows = trials[index][3]
            if "retrans" in flows:
                raise ValueError(f"duplicate retransmission counter {index}")
            flows["retrans"] = int(retrans)
        if "RELAY-FAILED" in line or "Kernel panic" in line:
            raise ValueError("VM failure")
        if line == "RELAY-PASS":
            passed = True
    if not passed or not trials:
        raise ValueError("incomplete VM run")
    # Check timed endpoints before any per-stream counter is indexed.
    for index, records in windows.items():
        streams = stream_ids(trials[index][1])
        if len(records) != 2 * len(streams) or len({r[0] for r in records.values()}) != 1:
            raise ValueError("incomplete or unsynchronised windows")
    if has_download_stats and rate is None:
        raise ValueError("missing simulated ISP rate")
    if rate and qdisc_rates != [rate] * (2 * (len(trials) + 1)):
        raise ValueError("simulated ISP rate does not match both traffic controls")
    gain_run = any(case[0] in WAN_GAIN for case in trials.values())
    if gain_run != (kernel == "6.12.112-relaygainlab"):
        raise ValueError("wrong kernel for WAN gain comparison")
    expected_gains = [["bbr", "710", "512"], ["bbr_g200", "512", "512"], ["bbr_g150", "384", "512"]]
    if gains != (expected_gains if gain_run else []):
        raise ValueError("unexpected BBRv3 startup gains")
    margins = margin_stats(kernel, trials, margin_records, coast_flags)
    probes = probe_up_stats(kernel, trials, margins, probe_records)
    delay_checks = delay_stats(kernel, trials, margins, burst_flags, guard_records["DELAY8"])
    queue_checks = delay_stats(kernel, trials, margins, burst_flags, guard_records["QUEUE8"], phase="cruise")
    extra_checks = delay_stats(kernel, trials, margins, burst_flags, guard_records["LAUNCH"], phase="startup")
    extra_checks.update(delay_stats(kernel, trials, margins, burst_flags, guard_records["ROUNDS"], phase="rounds"))
    extra_checks.update(delay_stats(kernel, trials, margins, burst_flags, guard_records["RTTDIP"], phase="rttdip"))
    early_checks = delay_stats(kernel, trials, margins, burst_flags, guard_records["EARLYUP"], phase="earlyup")
    buffer_checks = delay_stats(kernel, trials, margins, burst_flags, guard_records["BUFFER20"], phase="buffer20")
    ramp_checks = delay_stats(kernel, trials, margins, burst_flags, guard_records["RAMPBACK"], phase="rampback")
    down_checks = delay_stats(kernel, trials, margins, burst_flags, guard_records["SOFTDOWN"], phase="softdown")
    if any(extra_checks[idx][0] != 1 for idx in down_checks):
        raise ValueError("DOWN pacing comparison requires short ProbeRTT")
    if any(extra_checks[idx][0] != 1 for idx in (buffer_checks or ramp_checks)):
        raise ValueError("inflight headroom comparison requires short ProbeRTT")
    for idx, (_, total, band, _) in early_checks.items():
        if extra_checks[idx][0] != 1:
            raise ValueError("early UP comparison requires short ProbeRTT")
        # The original guard counts >=750 us. The new band must be disjoint.
        if total != delay_checks[idx][1] or band + delay_checks[idx][2] > total:
            raise ValueError("inconsistent UP delay counters")
    if sum(map(bool, (ceilings, damp_flags, coast_flags))) > 1:
        raise ValueError("mixed duplex receiver experiments")
    # A quiet control may have no signals and therefore no distinguishing
    # window writes. Verify the assigned pair even when the policy was idle.
    wide_duplex = any(trials[i][0] == WIDE_START for i in coast_flags)
    if cpu_masks and (wide_duplex or active_flags or min_steps or cpu_masks.keys() != coast_flags.keys()
                      or set(coast_flags.values()) != {1} or set(cpu_masks.values()) != {192, 255}):
        raise ValueError("unexpected relay CPU comparison")
    if down_gaps and set(down_gaps.values()) not in ({1250, 625}, {1250, 1875}):
        raise ValueError("download spacing requires one alternative to the baseline")
    if down_gaps and (down_gaps.keys() != down_stamps.keys() or any(down_stamps.values())):
        raise ValueError("download spacing requires all timestamps off on the router")
    growth = any(t[0] == DOWN_STEP for t in trials.values())
    if growth and (not down_stamps or down_gaps or any(down_stamps.values())):
        raise ValueError("download growth requires fixed spacing and timestamps off")
    if down_stamps:
        values = list((down_gaps or down_stamps).values())
        if growth:
            values = [trials[i][0] for i in down_stamps]
        if (kernel != WIRE_KERNEL or down_stamps.keys() != margins.keys() or len(values) % 2
                or any(a == b for a, b in zip(values[::2], values[1::2]))
                or any(trials[i][1:3] != ("down8", "timed10")
                       or trials[i][0] not in ((STAMP_OFF_WIDE, DOWN_STEP) if growth else
                                               (WIDE_START if stamp else STAMP_OFF_WIDE,))
                       for i, stamp in down_stamps.items())):
            raise ValueError("unmatched download timestamp or spacing comparison")
    wide_no_stamp = not down_stamps and any(t[0] == STAMP_OFF_WIDE for t in trials.values())
    stamp_duplex = wide_no_stamp or any(t[0] == STAMP_OFF for t in trials.values())
    sack_timers = sack_timer_stats(trials, timer_records)
    if sack_timers and (kernel != DELAY_KERNEL or batch_flags or sack_timers.keys() != coast_flags.keys()
                        or any(trials[i][:3] != (STAMP_OFF, "both", "timed10") for i in sack_timers)):
        raise ValueError("SACK timing requires standard GSO and duplex traffic with timestamps off")
    if batch_flags and (batch_flags.keys() != coast_flags.keys()
                        or any(trials[i][0] != STAMP_OFF for i in batch_flags)):
        raise ValueError("GSO comparison requires matching duplex settings with timestamps off")
    sack_limits = sack_timer_stats(trials, limit_records, limits=True)
    if sack_limits and (kernel != RTTDIP_KERNEL or opening_floors or sack_limits.keys() != extra_checks.keys()
                        or any(row[0] != 1 for row in extra_checks.values())):
        raise ValueError("SACK count comparison requires short ProbeRTT in both arms")
    handoff = any(t[0] == HANDOFF for t in trials.values())
    probing = 8 in coast_flags.values()
    probe_wide = any(t[0] == HANDOFF_WIDE for t in trials.values())
    probe_step = probing and bool(smooth_steps)
    if bends:
        if (not client_start or phase_flags or front_timers or bends.keys() != picks.keys()
                or any(records[0][1] != 2 for records in picks.values())):
            raise ValueError("opening interpolation requires small request priority and client timing")
        if front_slots:
            if (front_slots.keys() != bends.keys()
                    or {(flag, front_slots[i][0][0]) for i, flag in bends.items()} != {(0, 1000), (2, 500)}):
                raise ValueError("incorrect pairing of interpolation and early dial intervals")
        elif set(bends.values()) != {0, 1}:
            raise ValueError("opening interpolation requires both standard and interpolated windows")
    if fixed_timers and fixed_timers != front_timers.keys():
        raise ValueError("inconsistent fixed dial interval comparison")
    if front_timers and (front_timers.keys() != front_slots.keys() or set(front_timers.values()) != {0, 1}
                         or (not fixed_timers and any(timer != int(front_slots[i][0][0] == 500)
                                                     for i, timer in front_timers.items()))):
        raise ValueError("dispatch timers do not match WAN reservation intervals")
    front_gaps = {records[0][0] for records in front_slots.values()}
    if crest_iw and (crest_iw.keys() != front_slots.keys() or set(crest_iw.values()) != {10, 14}):
        raise ValueError("missing startup congestion window comparison")
    if wan_rps and (wan_rps.keys() != gro_flags.keys() or set(wan_rps.values()) != {"0", "ff"}):
        raise ValueError("incomplete WAN steering comparison")
    if gro_list and (gro_list.keys() != gro_flags.keys() or set(gro_list.values()) != {"off", "on"} or wan_rps):
        raise ValueError("incomplete WAN fraglist comparison")
    if leads and (leads.keys() != gro_flags.keys() or wan_rps or gro_list or family_iw
                  or set(leads.values()) not in ({0, 1}, {0, 2})):
        raise ValueError("incomplete duplex window lead comparison")
    if family_iw and (family_iw.keys() != gro_flags.keys() or wan_rps or gro_list
                      or set(family_iw.values()) not in ({(10, 10), (12, 8)}, {(10, 10), (8, 12)})):
        raise ValueError("incomplete per-family WAN comparison")
    shifts = pacing_shift_stats(kernel, trials, shift_records)
    shift_values = {idx: data[0] if data[1] is None else data[1] for idx, data in shifts.items()}
    if shifts and (shifts.keys() != gro_flags.keys() or wan_rps or gro_list or family_iw or leads
                   or set(shift_values.values()) not in ({10, 9}, {10, 12}, {10, 13}, {0, 2}, {0, 16})):
        raise ValueError("incomplete WAN pacing shift comparison")
    if gro_flags and (gro_flags.keys() != front_slots.keys() or gro_after != gro_flags.keys()
                      or set(gro_flags.values()) != ({0} if wan_rps or gro_list or family_iw or leads or shifts else {0, 1})
                      or crest_iw):
        raise ValueError("WAN GRO requires matched before/after samples and standard congestion windows")
    with_crest = bool(crest_iw or gro_flags) or 750 in front_gaps
    if with_crest and (front_timers or bends):
        raise ValueError("startup link comparison requires standard timers and receive windows")
    expected_gaps = {750, 1000} if with_crest else {500, 1000}
    if fixed_timers or crest_iw or gro_flags:
        expected_gaps = {1000}
    if front_slots and (not client_start or phase_flags or front_slots.keys() != picks.keys()
                        or front_gaps != expected_gaps
                        or any(records[0][1] != 2 for records in picks.values())):
        raise ValueError("initial WAN spacing requires small request priority and client timing")
    if phase_flags and (phase_flags.keys() != picks.keys()
                        or set(phase_flags.values()) not in ({0, 1000}, {1000, 2000}, {0, 2000})
                        or any(records[0][1] != 2 for records in picks.values())):
        raise ValueError("write spacing comparison requires matching small request priority")
    if picks:
        if (picks.keys() != coast_flags.keys() or picks.keys() != duplex_gaps.keys() or not burst_flags
                or smooth_steps or any(trials[i][0] != HANDOFF_WIDE or coast_flags[i] != 8
                                       or duplex_gaps[i] != 1000 for i in picks)):
            raise ValueError("dial selection requires the same wide probe in both arms")
    elif probe_wide:
        arms = {(trials[i][0], gap, coast_flags.get(i)) for i, gap in duplex_gaps.items()}
        if (arms != {(HANDOFF, 1000, 8), (HANDOFF_WIDE, 1000, 8)} or smooth_steps
                or duplex_gaps.keys() != coast_flags.keys() or not burst_flags):
            raise ValueError("wide opening requires the same balanced probe in both arms")
    elif probe_step:
        arms = {(trials[i][0], gap, coast_flags.get(i), smooth_steps.get(i)) for i, gap in duplex_gaps.items()}
        test = (HANDOFF, 1000, 8, 64)
        if (arms != {test, (HANDOFF, 1000, 8, 0)}
                or not duplex_gaps.keys() == coast_flags.keys() == smooth_steps.keys() or not burst_flags):
            raise ValueError("stepped probe requires the unmodified probe")
    elif probing:
        arms = {(trials[i][0], gap, coast_flags.get(i)) for i, gap in duplex_gaps.items()}
        test = (HANDOFF, 1000, 8)
        if (arms not in ({test, (HANDOFF, 1000, 1)}, {test, (STAMP_OFF, 1250, 1)})
                or duplex_gaps.keys() != coast_flags.keys() or not burst_flags):
            raise ValueError("balanced probe requires one fixed handoff or original control")
    elif handoff:
        arms = {(trials[i][0], gap) for i, gap in duplex_gaps.items()}
        if (arms not in ({(STAMP_OFF, 1000), (HANDOFF, 1000)}, {(STAMP_OFF, 1250), (HANDOFF, 1000)})
                or any(i not in duplex_gaps for i, t in trials.items() if t[0] == HANDOFF)):
            raise ValueError("handoff requires fixed 1 ms spacing or the 1.25 ms reference")
    if duplex_gaps and (duplex_gaps.keys() != fd_checks.keys() or (smooth_steps and not probe_step) or even_flags
                        or (not handoff and not picks and set(duplex_gaps.values()) not in ({0, 1250}, {1000, 1250}))
                        or any(v[0] != 1 for v in fd_checks.values())):
        raise ValueError("incomplete duplex dial comparison")
    if smooth_steps and not probe_step and (smooth_steps.keys() != fd_checks.keys() or client_start or even_flags
                         or set(smooth_steps.values()) not in ({0, 32}, {0, 48})):
        raise ValueError("incomplete opening credit comparison")
    if even_flags and (even_flags.keys() != fd_checks.keys() or client_start):
        raise ValueError("incomplete balanced window comparison")
    if fd_tables and (kernel not in (RTTDIP_KERNEL, SHIFT_KERNEL) or opening_floors or sack_limits
                      or not fd_checks.keys() == fd_tables.keys() == extra_checks.keys() == burst_flags.keys()
                      or any(row[0] != 1 for row in extra_checks.values())):
        raise ValueError("descriptor comparison requires short ProbeRTT and the standard duplex floor")
    if opening_floors and (kernel != RTTDIP_KERNEL or opening_floors.keys() != extra_checks.keys()
                           or any(row[0] != 1 for row in extra_checks.values())):
        raise ValueError("duplex floor comparison requires short ProbeRTT in both arms")
    if extra_checks and (batch_flags or any(trials[i][0] not in (STAMP_OFF, HANDOFF, HANDOFF_WIDE) for i in extra_checks)):
        raise ValueError("additional BBR comparisons require standard GSO with timestamps off")
    if stamp_duplex and (kernel not in (DELAY_KERNEL, *EXTRA_KERNELS) or not coast_flags or not burst_flags
                         or any(row[0] != 1 for row in delay_checks.values())):
        raise ValueError("timestamp comparison requires the UP guard and standard duplex hold")
    if damp_flags or coast_flags:
        if burst_flags:
            if (wide_duplex or active_flags or min_steps or cpu_masks or burst_flags.keys() != coast_flags.keys()
                    or (not probing and set(coast_flags.values()) != {1}) or (not delay_checks and set(burst_flags.values()) != {1, 2})):
                raise ValueError("invalid WAN comparison with standard duplex hold")
            if gro_flags:
                policy = wan_rps or gro_list or family_iw or leads or shift_values or gro_flags
                values = [policy[i] for i in coast_flags]
            elif crest_iw:
                values = [crest_iw[i] for i in coast_flags]
            elif bends:
                values = [bends[i] for i in coast_flags]
            elif fixed_timers:
                values = [front_timers[i] for i in coast_flags]
            elif front_slots:
                values = [front_slots[i][0][0] for i in coast_flags]
            elif phase_flags:
                values = [phase_flags[i] for i in coast_flags]
            elif picks:
                values = [picks[i][0][1] for i in coast_flags]
                if set(values) not in ({0, 1}, {0, 2}):
                    raise ValueError("expected FIFO and one WAN dial priority")
            elif probe_wide:
                values = [SYN_WINDOW[trials[i][0]] for i in coast_flags]
            elif probe_step:
                values = list(smooth_steps.values())
            elif probing:
                values = list(coast_flags.values())
            elif handoff:
                values = [SETTLE[trials[i][0]] for i in coast_flags]
            elif duplex_gaps:
                values = list(duplex_gaps.values())
            elif smooth_steps:
                values = list(smooth_steps.values())
            elif even_flags:
                values = list(even_flags.values())
            elif fd_checks:
                values = [row[0] for row in fd_checks.values()]
            elif opening_floors:
                values = list(opening_floors.values())
            elif sack_limits:
                values = [row[1] for row in sack_limits.values()]
            elif early_checks or buffer_checks or ramp_checks or down_checks:
                values = [row[0] for row in (early_checks or buffer_checks or ramp_checks or down_checks).values()]
            elif extra_checks:
                values = [row[0] for row in extra_checks.values()]
            elif sack_timers:
                values = [row[0] for row in sack_timers.values()]
            elif batch_flags:
                values = list(batch_flags.values())
            elif wide_no_stamp:
                if {trials[i][0] for i in coast_flags} != {STAMP_OFF, STAMP_OFF_WIDE}:
                    raise ValueError("initial window comparison requires both sizes with timestamps off")
                values = [SYN_WINDOW[trials[i][0]] for i in coast_flags]
            elif stamp_duplex:
                values = [STAMPS[trials[i][0]] for i in coast_flags]
            elif delay_checks:
                values = [row[0] for row in (queue_checks or delay_checks).values()]
            else:
                values = list(burst_flags.values())
        elif cpu_masks:
            values = list(cpu_masks.values())
        elif active_flags and not wide_duplex:
            if min_steps or active_flags.keys() != coast_flags.keys():
                raise ValueError("inconsistent active window comparison")
            values = list(active_flags.values())
            if set(values) not in ({0, 1}, {0, 2}, {0, 3}, {0, 4}, {0, 5}, {5, 6}, {0, 7}, {0, 8}, {8, 9}, {0, 10}, {10, 11}, {0, 12}, {0, 13}):
                raise ValueError("inconsistent active window policies")
            loads = [active_loads[i] for i in active_flags]
            if set(values) & {7, 8, 9, 10, 11}:
                loads = [paced.get(i) for i in active_flags]
            if 6 in values and not family_start:
                raise ValueError("family spacing requires receiver timing")
            if set(values) & {4, 5, 6, 12, 13} and any(loads):
                raise ValueError("offsets, redistribution, dial spacing and gradual handover require continuous downloads")
            if any(a != b for a, b in zip(loads[::2], loads[1::2])):
                raise ValueError("mismatched download workloads")
        elif min_steps:
            if wide_duplex or min_steps.keys() != coast_flags.keys():
                raise ValueError("inconsistent minimum download comparison")
            values = list(min_steps.values())
        elif wide_duplex:
            if active_flags:
                # Keep one baseline throughout the boot. The wider window
                # always runs with separate IPv4 and IPv6 reservations.
                control = {v for i, v in active_flags.items() if trials[i][0] != WIDE_START}
                if (not family_start or client_start or any(active_loads.values())
                        or active_flags.keys() != coast_flags.keys() or control not in ({0}, {5})
                        or any(v != 5 for i, v in active_flags.items() if trials[i][0] == WIDE_START)):
                    raise ValueError("inconsistent initial window and family dial comparison")
            if set(coast_flags.values()) != {1}:
                raise ValueError("initial window comparison requires identical receive policies")
            values = [trials[i][0] for i in coast_flags]
        else:
            values = list((damp_flags or coast_flags).values())
            if coast_flags and set(values) not in ({0, 1}, {1, 2}, {1, 3}, {1, 4}, {1, 5}, {1, 6}, {1, 7}):
                raise ValueError("expected the standard duplex hold in each comparison")
        if len(values) % 2 or any(a == b for a, b in zip(values[::2], values[1::2])):
            raise ValueError("incomplete or unmatched duplex receiver pair")
    client_bytes = {}
    if client_start:
        ids = range(8, 16)
        if (not (wide_duplex or wide_no_stamp or fd_checks)
                or client_blocks.keys() != {(i, j, "client") for i in coast_flags for j in ids}):
            raise ValueError("incomplete client startup comparison")
        for i in coast_flags:
            samples = zip(*(client_blocks[i, j, "client"] for j in ids))
            client_bytes[i] = tuple(sum(blocks) * 65536 for blocks in samples)
    receiver_flags = ceilings or damp_flags or coast_flags
    if receiver_flags:
        if (kernel not in (WIRE_KERNEL, *DELAY_KERNELS) or receiver_flags.keys() != margins.keys()
                or any(margins[i][0] != burst_flags.get(i, 1) or trials[i][1] != "both"
                       or trials[i][0] == WIRE_FIT or (trials[i][0] == WIDE_START and not wide_duplex)
                       for i in receiver_flags)):
            raise ValueError("unexpected or incomplete duplex receiver comparison")
    ack_gaps = ack_gap_stats(kernel, trials, ack_records)
    if kernel in ("6.12.112-relay3lab", "6.12.112-relaygainlab", "6.12.112-relayacklab",
                  *MARGIN_KERNELS):
        if verified != {"listen", "connect"}:
            raise ValueError("missing BBRv3 socket verification")
    elif kernel != "6.12.112-relaylab" or verified:
        raise ValueError("unexpected kernel")
    # The guest prints an initial snapshot and one more after each case.
    if len(set(memory)) != 1 or len(memory) != len(trials) + 1:
        raise ValueError("missing or inconsistent tcp_mem thresholds")
    for name, values in counters.items():
        if len(values) != len(memory) or values != sorted(values):
            raise ValueError(f"missing or decreasing {name}")
    staggered = any(case[0] in START_GAPS for case in trials.values())
    needs_ack = any(mode.startswith(("ack", "group")) or mode in SINGLE_ACK or direction == "down8"
                    for mode, direction, _, _ in trials.values())
    if has_ack_stats != needs_ack or (not has_ack_stats and (ack_options or ack_samples)):
        raise ValueError("unexpected or missing ACK diagnostics")
    if has_ack_stats:
        if not has_download_stats or ack_samples.keys() != downloads.keys():
            raise ValueError("ACK samples do not match download sockets")
        if any(m.startswith("ack") and m not in ACK_OPTIONS for m, _, _, _ in trials.values()):
            raise ValueError("invalid ACK policy")
        if ack_options != {i: ACK_OPTIONS.get(case[0], (0, 1)) for i, case in trials.items()}:
            raise ValueError("unexpected ACK options")
    expected_ramps = {}
    expected_groups = {}
    for index, (mode, direction, mib, _) in trials.items():
        if mode.startswith("group"):
            if mode not in GROUP_KIB or mib not in DURATIONS:
                raise ValueError("invalid download group case")
            count = 0 if direction == "up" else 8 if direction == "both" else len(stream_ids(direction))
            shrunk, widened = (count, 7) if count >= 8 else (0, 0)
            expected_groups[index] = (GROUP_KIB[mode], count, shrunk, widened, 0)
        if mode.startswith("ramp"):
            if mode not in RAMPS or mib not in DURATIONS or not has_download_stats or direction == "down8":
                raise ValueError("invalid receive ramp case")
            count = 0 if direction in ("solo4", "solo6") else 16
            expected_ramps[index] = (*RAMPS[mode], count, count, 0)
    if groups != expected_groups:
        raise ValueError("WAN buffer changes did not match overlapping downloads")
    measure_clamp = any(case[0] in CLAMPS and CLAMPS[case[0]] != 2880 for case in trials.values())
    links, link_samples, wire_costs = {}, [], {}
    if kernel in WIRE_KERNELS and (rate != 10000 or not measure_clamp):
        raise ValueError("wire trials require both simulated 10G links")
    if kernel not in WIRE_KERNELS and any(line.startswith("WIRE_TOTAL ") for line in lines):
        raise ValueError("wire counters on ordinary kernel")
    if measure_clamp:
        if clamps != {i: CLAMPS.get(trials[i][0]) for i in groups} or window_samples.keys() != downloads.keys():
            raise ValueError("window diagnostics do not match trial settings")
        links, link_samples, wire_costs = link_deltas(lines, trials, kernel in WIRE_KERNELS)
    elif clamps or window_samples:
        raise ValueError("unexpected window diagnostics")
    measure_stage = any(case[0] in STAGES for case in trials.values())
    measure_early = measure_stage or any(case[0] in PATH_FQ for case in trials.values())
    expected_stages = {i for i, (m, d, _, _) in trials.items() if m in STAGES and d != "up"}
    if stages.keys() != expected_stages:
        raise ValueError("unexpected or missing window transitions")
    for index, (ms, steps, updates, final, elapsed) in stages.items():
        mode, direction, mib, _ = trials[index]
        if (direction not in ("both", "down8") or ms != STAGES[mode] or (steps, updates, final) != (4, 32, 2432)
                or not (64 + 4 * ms) * 1000 <= elapsed < DURATIONS[mib] * 1e6):
            raise ValueError("wrong window steps, sockets, final window or timing")
    if len(early) != sum(len(stream_ids(d)) for _, d, mib, _ in trials.values() if measure_early and mib in DURATIONS):
        raise ValueError("unexpected startup sample count")
    steering = steering_stats(trials, masks, snapshots, wan_rps)
    if ramps != expected_ramps or ramp_max != bool(expected_ramps or expected_groups):
        raise ValueError("WAN receive ramp did not match the requested sockets")
    if (downloads or any(case[0] in RX_MIB or case[0] in SINGLE for case in trials.values())) and not has_download_stats:
        raise ValueError("missing TCP_INFO version")
    measure_queues = any(case[0] in WAN_QUEUE for case in trials.values())
    # Older VMs checked the tunnel at shutdown without logging each counter.
    if (tunnel or wan_options or has_download_stats or
            any(case[0] in ("start1250", "fqwan1250") for case in trials.values())):
        if tunnel != {(i, key) for i in [*trials, "end"] for key in TUNNEL_COUNTERS}:
            raise ValueError("incomplete tunnel counters")
        if wan_options.keys() != trials.keys():
            raise ValueError("missing WAN settings")
        for index, (mode, _, _, _) in trials.items():
            queue = "fq" if mode in ("fq", "smallfq", "fqwan1250") else "fq_codel"
            lowat = 262144 if mode in ("wan", "fqwan1250") else 0
            if wan_options[index] != WAN_QUEUE.get(mode, (queue, lowat)):
                raise ValueError("unexpected WAN settings")
        if measure_queues and wan_qdiscs != [wan_options[i][0] for i in trials]:
            raise ValueError("WAN qdisc readback does not match trial settings")
    if dial_gaps or staggered or duplex_gaps:
        expected_gaps = {i: 1875 if active_flags.get(i) == 6 else START_GAPS.get(case[0], 0)
                         for i, case in trials.items()}
        expected_gaps.update(down_gaps)
        expected_gaps.update(duplex_gaps)
        if dial_gaps != expected_gaps:
            raise ValueError("relay start interval does not match trial")
    if dial_trace != {i: len(stream_ids(d)) for i, (m, d, *_) in trials.items() if m == MIXED_GAP}:
        raise ValueError("incomplete mixed dial schedule")
    if accept_times or staggered or has_download_stats or picks:
        expected_accepts = {(i, stream) for i, case in trials.items() for stream in stream_ids(case[1])}
        if accept_times.keys() != expected_accepts:
            raise ValueError("unexpected set of accepted sockets")
    fronts = {i: front_dial_stats(i, slots, accept_times, windows, front_timers.get(i))
              for i, slots in front_slots.items()}
    dial_choices = {i: pick_stats(i, records, accept_times) for i, records in picks.items()}
    measure_legs = measure_queues or any(case[0] in LAN_CUBIC for case in trials.values())
    if legs.keys() != (accept_times.keys() if measure_legs else set()):
        raise ValueError("missing or extra relay leg measurements")
    overlap = overlap_stats(trials, legs, overlap_samples)
    if any(case[0] == LEAD for case in trials.values()):
        for key, (_, (sent, retry, _)) in legs.items():
            mode, direction, _, _ = trials[key[0]]
            if mode in OVERLAP or mode not in UPLOAD_CHECK or sent - retry < 65536:
                continue
            if key not in pauses:
                raise ValueError("missing upload pause measurement")
            amount, active, target, elapsed = pauses.pop(key)
            expected = 120000 if mode == LEAD and active >= 8 else 0
            if (amount != 65536 or not 1 <= active <= len(stream_ids(direction))
                    or target != expected or not expected <= elapsed < expected + 25000):
                raise ValueError("invalid upload pause measurement")
    if pauses:
        raise ValueError("unexpected upload pause measurement")
    upload = upload_stats(trials, legs, uploads, egress, wan_options)
    paths = path_stats(trials, legs, queues)
    if intervals != {i: CADENCE[m] for i, (m, *_) in trials.items() if m in CADENCE}:
        raise ValueError("missing or incorrect opening timer")
    if targets != {i: SETTLE[m] for i, (m, *_) in trials.items() if m in SETTLE}:
        raise ValueError("missing or incorrect duplex target")
    if thresholds != {i: CRUISE[m] for i, (m, *_) in trials.items() if m in CRUISE}:
        raise ValueError("missing or incorrect growth threshold")
    if download_ratios != {i: RAMP8[m] for i, (m, *_) in trials.items() if m in RAMP8}:
        raise ValueError("missing or incorrect download growth ratio")
    if takeoff != {i: TAKEOFF[m] for i, (m, *_) in trials.items() if m in TAKEOFF}:
        raise ValueError("missing or incorrect two-stage credit settings")
    if credit_ratios != {i: CREDIT[m] for i, (m, *_) in trials.items() if m in CREDIT}:
        raise ValueError("incorrect startup credit configuration")
    if headroom != {i: tuple(str(b).lower() for b in HEADROOM[m])
                    for i, (m, *_) in trials.items() if m in HEADROOM}:
        raise ValueError("incorrect headroom settings")
    inlet = inlet_stats(trials, inlet_flags, inlet_changes, inlet_queues, slots, unsent)
    pending, policies = unsent_stats(trials, windows, legs, unsent, choices)
    first_windows = syn_window_stats(trials, lines, downloads)
    stamps = stamp_stats(trials, lines)
    ack_times, sack = ack_timing_stats(trials, lines, downloads, windows)
    recovery = recovery_stats(sack_limits or buffer_checks or ramp_checks or down_checks or fd_checks, recovery_samples,
                              traces, downloads, windows)
    sack_timers.update(sack_limits)
    sack.update({i: row[1:] for i, row in sack_timers.items()})
    steady, start_drops, received, start_losses = steady_stats(trials, lines, windows, early, link_samples, wan_options)
    growth = growth_stats(trials, downloads, growth_samples)
    prefix = prefix_stats(trials, slots, prefixes)
    tx_stats = send_buffer_stats(trials, slots, tx_plans, tx_samples, lines)
    gro = gro_stats(gro_flags, gro_samples, traces, sender_retrans, wan_rps, gro_list, family_iw, leads, shifts)
    spread = spread_stats(trials, windows, legs, growth_samples, gaps, slots, traces.copy() if biases else traces)
    affinity = affinity_stats(trials, windows, tables, events.copy())
    workers = worker_stats(trials, timers, events)
    usage = cpu_stats(trials, timers, cpu_samples)
    placement = cpuset_stats(cpu_masks, cpu_placements, cpu_samples)
    order_info = reorder_stats(trials, legs, peers, order_begin, order_end)
    copies = body_stats(trials, windows, bodies)
    batch = batch_stats(trials, lines, ack_samples, batch_flags, crest_iw, family_iw)
    opening, distribution, flight, cadence, minflow, credit_steps = opening_stats(
        trials, windows, early, opening_traces, opening_loads, start_drops, per_flow, min_steps, active_flags,
        coast_flags, opening_floors, smooth_steps, bends, leads)
    for idx, (mode, direction, *_) in trials.items():
        # The untuned control also has link counters in a timed comparison.
        if (mode in UNSENT and direction == "up") or (mode in ("base", "basepc") and opening and idx in start_drops):
            opening[idx] = (None,) * 9 + start_drops.get(idx, (None, None))
    boost = boost_stats(trials, opening, opening_traces, decisions)
    rejoin, resets = rejoin_stats(trials, windows, lift_checks, rejoin_flags, wakes, sender_pauses, buffer_sizes)
    for idx, seq in active_ends:
        if active_flags.get(idx) == 3:
            resets.setdefault(idx, {})[seq] = 2304
    lift, diagnostics, trims, idle, balanced_steps, rebounds, guards, stretches, damping, coasting = lift_stats(
        trials, windows, lift_checks, lift_ends, boost, opening, resets, trim_flags, idle_flags, guard_flags,
        arrivals, ceilings, damp_flags, damp_limit, coast_flags, opening_floors, even_flags, even_holds)
    even_checks = {i: (flag, len(even_holds[i]), flag * len(even_holds[i])) for i, flag in even_flags.items()}
    cross = cross_stats(coasting, lift_checks, cross_ticks, cross_links, lines, link_samples, burst_flags)
    phases = {i: phase_stats(i, spacing, phase_updates.get(i, ()), cross_ticks[i], lift_checks[i])
              for i, spacing in phase_flags.items()}
    crests = crest_stats(front_slots if with_crest else {}, crest_links, lines)
    burst = burst_stats(burst_flags, burst_links, cross_links, lines, link_samples)
    for idx in down_checks:
        down_checks[idx] += drain_intervals(burst_links[idx, "u"], burst_links[idx, "d"], windows[idx][0, "client"][0])
    if not flight_flags.keys() == flight_links.keys() == balanced_steps.keys():
        raise ValueError("incomplete delay comparison")
    reservations = family_stats(active_flags, family_dials, dial_gaps)
    family_bytes = {}
    if family_start:
        if not reservations:
            raise ValueError("receiver timing requires family dials")
        for idx in reservations:
            totals = []
            for role, streams in (("server", range(8)), ("client", range(8, 16))):
                samples = [family_blocks.pop((idx, j, role), None) for j in streams]
                if None in samples:
                    raise ValueError("incomplete family receiver group")
                totals.extend(sum(group) * 65536 for group in zip(*samples))
            family_bytes[idx] = tuple(totals)
        if family_blocks:
            raise ValueError("extra family receiver samples")
    active_windows, share_windows, loans = active_stats(
        trials, windows, received, lift_checks, active_flags, active_loads,
        active_phases, active_stops, active_samples, active_ends, active_offsets, paced, senders)
    rebound, early_rx = rebound_stats(trials, lift_checks, rebound_flags, rebounds)
    flight8 = {}
    for idx, steps in balanced_steps.items():
        mode, direction, duration, _ = trials[idx]
        flag, ms = FLIGHT8[mode]
        epoch, begin, end, before, reverse, after, restored = flight_links[idx]
        if (duration != "timed10" or (direction == "up" and ms != 15)
                or flag != flight_flags[idx] or (before, reverse, restored) != (7500, 7500, 7500)
                or after + reverse != ms * 1000
                or not Decimal("2.1") <= begin - epoch <= end - epoch <= Decimal("2.2")
                or {r[0] for r in windows[idx].values()} != {float(epoch)}):
            raise ValueError("incorrect balanced growth policy or delay change")
        current = SETTLE[mode] if direction == "both" else 2432
        peak = 3840
        for _, seq, _, _, _, _, target, _ in lift_checks.get(idx, ()):
            if active_flags.get(idx) == 3:
                current = resets.get(idx, {}).get(seq - 1, current)
            if current == target:
                continue
            current = target
            size = target * 2 if flag == 2 and target > 2432 else 3840
            if flight_buffers.pop((idx, seq), None) != (target, size):
                raise ValueError("missing or incorrect recovery buffer")
            peak = max(peak, size)
        flight8[idx] = flag, ms, round((end - epoch) * 1_000_000), steps, peak if direction != "up" else None
    if flight_buffers:
        raise ValueError("unexpected recovery buffer")
    if spacings != {i: STAGGER[m] for i, (m, *_) in trials.items() if m in STAGGER}:
        raise ValueError("missing or incorrect window spacing")
    capacity = capacity_stats(trials, windows, enabled_buffers, buffer_sizes, sender_pauses, resizes)
    stagger = stagger_stats(trials, lift_checks, resizes, resets)
    balances = balance_stats(trials, windows, opening_traces, biases, rankings, shares, traces, growth_samples)
    rescue = rescue_stats(trials, windows, opening_traces, blends, ramp_ends)
    front = front_stats(trials, windows, lift_checks, opening, front_samples)
    ranked = rank_stats(trials, ranks, opening, accept_times, received)
    lan_rx = lan_rx_stats(trials, legs, lan_sockets)
    wan_rx = {}
    for idx, (mode, direction, _, _) in trials.items():
        if mode in WAN_RX:
            limit = WAN_RX[mode]
            final = lift[idx][-1]
            if direction not in ("down8", "both") or final is None:
                raise ValueError("WAN buffer trial requires eight downloads")
            size = limit if final >= 2944 else 3840
            if wan_buffers.pop(idx, None) != (limit, final, size << 10, 8):
                raise ValueError("incorrect WAN buffer readback")
            wan_rx[idx] = limit, size
    if wan_buffers:
        raise ValueError("unexpected WAN buffer measurement")
    if lines.count("LIFT_TESTS PASS") != int(bool(lift)):
        raise ValueError("incorrect number of VM test confirmations")
    if endpoint_cc or staggered or has_download_stats or any(case[0] == "peerbbr" for case in trials.values()):
        expected_cc = {(index, stream, role): "bbr" if role == "server" and mode == "peerbbr" else "cubic"
                       for index, (mode, direction, _, _) in trials.items()
                       for stream in stream_ids(direction) for role in ("client", "server")}
        if endpoint_cc != expected_cc:
            raise ValueError("unexpected endpoint congestion control")
    if (buffers or server_totals or staggered or has_download_stats or
            any(case[0] in ("rx4", "peerbbr") for case in trials.values())):
        if buffers.keys() != trials.keys() or server_totals.keys() != trials.keys():
            raise ValueError("missing buffer or server diagnostics")
    if has_download_stats:
        expected = {(i, stream) for i, (_, direction, _, _) in trials.items()
                    for stream in stream_ids(direction)
                    if direction != "up" and (direction != "both" or stream >= 8)}
        if downloads.keys() != expected:
            raise ValueError("missing or extra download statistics")
    single = single_stats(trials, lines, windows, downloads, accept_times)
    previous = 0
    for index, (mode, direction, mib, flows) in trials.items():
        streams = stream_ids(direction)
        if len(flows) != 2 * len(streams) + 1:
            raise ValueError("expected both endpoints of every stream plus retransmissions")
        max_accept_ms = None
        if accept_times:
            delays = []
            for stream in streams:
                started = flows[stream, "client"][1]
                accepted = accept_times[index, stream]
                if not started <= accepted <= flows[stream, "server"][2]:
                    raise ValueError("accept outside transfer")
                delays.append(accepted - started)
            max_accept_ms = round(max(delays) * 1000, 3)
        server_retrans = None
        if buffers:
            initial = 1048576 if mode in ("rmem", "buffers") else 131072
            maximum = (4 if mode == "rx4" else RX_MIB.get(mode, SINGLE.get(mode, 32))) * 2**20
            if buffers[index] != (initial, maximum):
                raise ValueError("unexpected receive buffer configuration")
            server_retrans = server_totals[index] - previous
            if server_retrans < 0:
                raise ValueError("decreasing server counter")
            previous = server_totals[index]
        records = windows.get(index)
        if mib in DURATIONS:
            epoch = records[streams[0], "client"][0]
            for i in streams:
                client = flows[i, "client"]
                if not 0 < epoch <= client[1] <= epoch + 0.05:
                    raise ValueError("client outside launch window")
                if records[i, "client"][1] != records[i, "server"][1]:
                    raise ValueError("sender/receiver byte count mismatch")
                sender = "client" if client[0] == "up" else "server"
                if records[i, sender][2] or flows[i, sender][2] < epoch + DURATIONS[mib] - 1e-6:
                    raise ValueError("invalid timed sender")
                if measure_queues:
                    receiver = "server" if sender == "client" else "client"
                    if flows[i, receiver][2] < flows[i, sender][2]:
                        raise ValueError("receiver observed EOF before its sender finished")
        speeds = []
        samples = []
        tails = {"up": None, "down": None}
        download_stats = (None,) * 6
        ack_stats = (None,) * 5
        mean_window = peak_window = payload_pct = None
        wire_pct = ideal_down = None
        startup = []
        for way in ("up", "down"):
            ids = [i for i in streams if flows[i, "client"][0] == way]
            if measure_early:
                if ids and records:
                    role = "client" if way == "down" else "server"
                    blocks = [0, 0]
                    for stream in ids:
                        half, first = early.get((index, stream, role), (-1, -1))
                        if not 0 <= half <= first <= records[stream, role][1]:
                            raise ValueError("invalid receiver startup count")
                        blocks[0] += half
                        blocks[1] += first
                    startup.extend(round(n * 65536 * 8e-9 / t, 4) for n, t in zip(blocks, (0.5, 1.0)))
                else:
                    startup.extend([None, None])
            if not ids:
                speeds.append("")
                samples.append("")
                continue
            start = min(flows[i, "client"][1] for i in ids)
            receiver = "server" if way == "up" else "client"
            end = max(flows[i, receiver][2] for i in ids)
            if not end > start:
                raise ValueError("invalid duration")
            if measure_queues and mib in DURATIONS:
                # Includes the sender's last record, data in flight, and FIN.
                tails[way] = round(max(end - (epoch + DURATIONS[mib]), 0) * 1000, 3)
            if way == "down" and downloads:
                for stream in ids:
                    sent, resent, _, _ = downloads[index, stream]
                    payload = records[stream, receiver][1] * 65536 if records else int(mib) * 2**20
                    if sent - resent != payload:
                        raise ValueError("download byte count differs from TCP_INFO")
                    if has_ack_stats and ack_samples[index, stream][1] != math.ceil(payload / (4 << 20)):
                        raise ValueError("RTT sample count does not match download size")
                # Weight by bytes and busy time, not by the number of sockets.
                sent, resent, busy, stalled = map(sum, zip(*(downloads[index, i] for i in ids)))
                download_stats = (sent, resent, busy, stalled, round(100 * resent / sent, 6),
                                  round(100 * stalled / busy, 6) if busy else None)
                if has_ack_stats:
                    inbound, n, total, peak = zip(*(ack_samples[index, i] for i in ids))
                    ack_stats = (sum(inbound), sum(n), round(sum(total) / sum(n), 3), max(peak),
                                 round(sum(inbound) * 2**20 / (sent - resent), 3))
                if measure_clamp:
                    n, total, peak = zip(*(window_samples[index, i] for i in ids))
                    mean_window, peak_window = round(sum(total) / sum(n), 3), max(peak)
                    if links[index][2] < sent - resent:
                        raise ValueError("payload exceeds simulated downlink bytes")
                    payload_pct = round(100 * (sent - resent) / links[index][2], 6)
            if records:
                size = sum(records[i, receiver][1] for i in ids) * 65536
                sampled = sum(records[i, receiver][2] for i in ids) * 65536
                samples.append(round(sampled * 8e-9 / 1.63, 4))
            else:
                size = int(mib) * len(ids) * 2**20
                samples.append("")
            if wire_costs and way == "down" and records:
                # Lower bound on bytes occupied by the payload and its headers.
                # Ignore ACKs for uploads, retransmissions and partial writes.
                minimum = size
                for stream in ids:
                    mss = stamps[index][2 + stream % 2]
                    data = records[stream, receiver][1] * 65536
                    minimum += ((data + mss - 1) // mss) * (1538 - mss)
                charged = wire_costs[index][4]
                if charged < minimum or min(wire_costs[index][6:]) <= 0:
                    raise ValueError("missing TCP segments on simulated downlink")
                wire_pct = round(100 * size / charged, 6)
                ideal_down = round(rate / 1000 * size / minimum, 6)
            speeds.append(round(size * 8e-9 / (end - start), 4))
        i = int(index)
        deltas = [values[i] - values[i - 1] for values in counters.values()]
        yield (Path(filename).stem, index, kernel, mode, direction, mib, memory[0][1],
               *speeds, flows["retrans"], *deltas, rate, *samples, server_retrans, max_accept_ms,
               *download_stats, *ack_stats, *steering.get(index, (None,) * 6),
               *leg_stats(legs, index, flows, streams, records, mib),
               *(wan_options[index] if measure_queues else (None, None)), tails["up"], tails["down"],
               *upload.get(index, (None,) * 7), clamps.get(index), mean_window, peak_window,
               *links.get(index, (None,) * 4), payload_pct, STAGES.get(mode, 0) if measure_stage else None,
               stages[index][-1] if index in stages else None, *(startup or [None] * 4),
               *paths.get(index, (None,) * 12), *steady.get(index, (None,) * 8),
               *lift.get(index, (None,) * 5), *lan_rx.get(index, (None,) * 3),
               *wan_rx.get(index, (None,) * 2), *opening.get(index, (None,) * 11),
               *batch.get(index, (None,) * 9), *growth.get(index, (None,) * 7),
               *distribution.get(index, (None,) * 3), *overlap.get(index, (None,) * 3),
               *ranked.get(index, (None,) * 5), *boost.get(index, (None,) * 6),
               *ack_times.get(index, (None,) * 4), *start_losses.get(index, (None,) * 4)[:4],
               *sack.get(index, (None,) * 2), *first_windows.get(index, (None,) * 4),
               *(start_losses.get(index, ())[4:] or (None,) * (2 * len(START_MS))),
               credit_ratios.get(index), *diagnostics.get(index, (None,) * 3),
               *pending.get(index, (None,) * 13), *policies.get(index, (None, None)),
               *spread.get(index, (None,) * (5 + len(START_MS))),
               *affinity.get(index, (None,) * len(AFFINITY_FIELDS)),
               *workers.get(index, (None,) * len(WORKER_FIELDS)),
               *usage.get(index, (None,) * len(CPU_FIELDS)),
               *order_info.get(index, (None,) * len(ORDER_FIELDS)),
               *cadence.get(index, (intervals.get(index), None, None, None)),
               *copies.get(index, (None,) * 3),
               *prefix.get(index, (None,) * 3),
               *front.get(index, (None,) * 4), *takeoff.get(index, (None, None)),
               *flight.get(index, (None,) * len(FLOCK_FIELDS)),
               *single.get(index, (None,) * (len(SINGLE_FIELDS) + len(AUTO_FIELDS) + len(BDP_FIELDS))),
               *tx_stats.get(index, (None,) * len(TXBUF_FIELDS)),
               *cruise_stats(*trials[index][:2], lift_checks.get(index), resets.get(index, {})),
               *stagger.get(index, (None,) * len(STAGGER_FIELDS)),
               *balances.get(index, (None,) * len(BALANCE_FIELDS)),
               *rescue.get(index, (None,) * len(RESCUE_FIELDS)),
               *capacity.get(index, (None,) * len(CAPACITY_FIELDS)),
               *rejoin.get(index, (None,) * len(REJOIN_FIELDS)),
               *trims.get(index, (None,) * len(TRIM_FIELDS)),
               *idle.get(index, (None,) * len(IDLE_FIELDS)),
               *stamps.get(index, (None,) * len(STAMP_FIELDS)),
               *flight8.get(index, (None,) * len(FLIGHT8_FIELDS)),
               *rebound.get(index, (None,) * len(REBOUND_FIELDS)),
               *inlet.get(index, (None,) * len(INLET_FIELDS)),
               *guards.get(index, (None,) * len(GUARD8_FIELDS)),
               *early_rx.get(index, (None,) * len(SNAP8_FIELDS)),
               *ack_gaps.get(index, (None,) * len(ACKGAP_FIELDS)),
               *margins.get(index, (None,) * len(MARGIN_FIELDS)),
               *wire_costs.get(index, (None,) * 8), wire_pct, ideal_down,
               *probes.get(index, (None,) * len(PROBE_FIELDS)),
               *stretches.get(index, (None,) * len(STRETCH_FIELDS)),
               *damping.get(index, (None,) * len(DAMP8_FIELDS)),
               *coasting.get(index, (None,) * (len(COAST8_FIELDS) + len(DRAIN8_FIELDS))),
               *minflow.get(index, (None,) * len(MINFLOW_FIELDS)),
               *client_bytes.get(index, (None,) * len(CLIENT_FIELDS)),
               *active_windows.get(index, (None,) * len(ACTIVE_FIELDS)),
               *reservations.get(index, (None,) * len(FAMILY_FIELDS)),
               *family_bytes.get(index, (None,) * len(FAMILY_RX_FIELDS)),
               *share_windows.get(index, (None,) * len(SHARE_FIELDS)),
               *loans.get(index, (None,) * len(LEND_FIELDS)),
               *placement.get(index, (None,) * len(CPUSET_FIELDS)),
               *cross.get(index, (None,) * len(CROSS8_FIELDS)),
               *burst.get(index, (None,) * len(BURST_FIELDS)),
               *delay_checks.get(index, (None,) * len(DELAY_FIELDS)),
               *queue_checks.get(index, (None,) * len(QUEUE_FIELDS)),
               *extra_checks.get(index, (None,) * len(LAUNCH_FIELDS)),
               sack_timers.get(index, (None,))[0], down_gaps.get(index),
               rttdip_rates(burst_links, index) if kernel in DIP_KERNELS and index in extra_checks else None,
               early_checks.get(index), buffer_checks.get(index), ramp_checks.get(index),
               down_checks.get(index), fd_checks.get(index), even_checks.get(index), credit_steps.get(index),
               duplex_gaps.get(index), recovery.get(index), dial_choices.get(index), phases.get(index),
               fronts.get(index), bends.get(index), crests.get(index), gro.get(index))


if __name__ == "__main__":
    rows = [row for file in sys.argv[1:] for row in read_trials(file)]
    if not rows:
        raise SystemExit("usage: python3 summarize.py run.log [other.log ...]")
    writer = csv.writer(sys.stdout, lineterminator="\n")
    headers = ["vm_run", "round", "kernel", "setting", "direction", "MiB_each",
               "pressure_threshold_pages", "up_Gbps", "down_Gbps",
               "router_retransmissions", "memory_pressure_events", "receive_queue_drops"]
    # Retain the CSV format of the original fixed-size logs.
    if any(row[12] for row in rows):
        headers.extend(["isp_Mbps", "window_up_Gbps", "window_down_Gbps"])
        if any(row[15] is not None for row in rows):
            headers.append("server_retransmissions")
            if any(row[16] is not None for row in rows):
                headers.append("max_accept_ms")
                if any(row[17] is not None or row[28] is not None for row in rows):
                    headers.extend(["download_sent_bytes", "download_retransmitted_bytes",
                                    "download_busy_us", "download_rwnd_limited_us",
                                    "download_retransmitted_pct", "download_rwnd_limited_pct"])
                    if any(row[23] is not None or row[28] is not None for row in rows):
                        headers.extend(["download_reverse_segments", "download_rtt_samples",
                                        "download_mean_srtt_us", "download_peak_srtt_us",
                                        "download_reverse_segments_per_MiB"])
    if any(row[28] is not None for row in rows):
        headers.extend(["vm_softnet_processed", "vm_softnet_dropped", "vm_time_squeeze",
                        "vm_received_rps", "vm_rps_cpu_count", "vm_peak_processed_pct"])
    if any(row[34] is not None for row in rows):
        for leg in ("lan", "wan"):
            headers.extend(f"relay_{leg}_{key}" for key in
                           ("sent_bytes", "retransmitted_bytes", "retransmitted_segments", "retransmitted_pct"))
    if any(row[42] is not None for row in rows):
        headers.extend(["wan_qdisc", "wan_notsent_lowat_bytes", "up_completion_tail_ms", "down_completion_tail_ms"])
    has_bulk = any(row[46] is not None for row in rows)
    if has_bulk:
        headers.extend(["upload_policy", "lowat_sockets", "bulk_priority_sockets", "wan_ipip_packets",
                        "wan_ipip_bulk_packets", "wan_tcp6_packets", "wan_tcp6_bulk_packets"])
    has_stage = any(row[61] is not None for row in rows)
    has_paths = any(row[67] is not None for row in rows)
    has_steady = any(row[79] is not None for row in rows)
    has_lift = any(row[87] is not None for row in rows)
    has_lan_rx = any(row[92] is not None for row in rows)
    has_wan_rx = any(row[95] is not None for row in rows)
    has_opening = any(row[97] is not None for row in rows)
    has_batch = any(row[108] is not None for row in rows)
    has_flight = any(row[116] is not None for row in rows)
    has_growth = any(row[117] is not None for row in rows)
    has_per_flow = any(row[124] is not None for row in rows)
    has_overlap = any(row[127] is not None for row in rows)
    has_rank = any(row[130] is not None for row in rows)
    has_boost = any(row[135] is not None for row in rows)
    (sack_delays, download_gaps, dip_rates, early_samples, buffer_samples,
     ramp_samples, down_samples, fd_samples, even_samples, credit_samples, duplex_gaps,
     recoveries, choices, phases, fronts, bends, crests, gro) = zip(*(row[-18:] for row in rows))
    rows = [row[:-18] for row in rows]
    # The extra kernel counters share a layout, but count different actions.
    launch_samples = [row[-len(LAUNCH_FIELDS):] if row[2] == LAUNCH_KERNEL else (None,) * len(LAUNCH_FIELDS)
                      for row in rows]
    ease_samples = [row[-len(EASE_FIELDS):] if row[2] == EASE_KERNEL else (None,) * len(EASE_FIELDS)
                    for row in rows]
    round_samples = [row[-len(ROUNDS_FIELDS):] if row[2] == ROUNDS_KERNEL else (None,) * len(ROUNDS_FIELDS)
                     for row in rows]
    dip_samples = [row[-len(RTTDIP_FIELDS):] + rates if rates is not None
                   else (None,) * (len(RTTDIP_FIELDS) + len(RTTDIP_RATES))
                   for row, rates in zip(rows, dip_rates)]
    rows = [row[:-len(LAUNCH_FIELDS)] for row in rows]
    queue_samples = [row[-len(QUEUE_FIELDS):] for row in rows]
    rows = [row[:-len(QUEUE_FIELDS)] for row in rows]
    delay_samples = [row[-len(DELAY_FIELDS):] for row in rows]
    rows = [row[:-len(DELAY_FIELDS)] for row in rows]
    burst = [row[-len(BURST_FIELDS):] for row in rows]
    rows = [row[:-len(BURST_FIELDS)] for row in rows]
    cross = [row[-len(CROSS8_FIELDS):] for row in rows]
    rows = [row[:-len(CROSS8_FIELDS)] for row in rows]
    placement = [row[-len(CPUSET_FIELDS):] for row in rows]
    rows = [row[:-len(CPUSET_FIELDS)] for row in rows]
    loans = [row[-len(LEND_FIELDS):] for row in rows]
    rows = [row[:-len(LEND_FIELDS)] for row in rows]
    shares = [row[-len(SHARE_FIELDS):] for row in rows]
    rows = [row[:-len(SHARE_FIELDS)] for row in rows]
    family_rx = [row[-len(FAMILY_RX_FIELDS):] for row in rows]
    rows = [row[:-len(FAMILY_RX_FIELDS)] for row in rows]
    reservations = [row[-len(FAMILY_FIELDS):] for row in rows]
    rows = [row[:-len(FAMILY_FIELDS)] for row in rows]
    active_windows = [row[-len(ACTIVE_FIELDS):] for row in rows]
    rows = [row[:-len(ACTIVE_FIELDS)] for row in rows]
    client_rx = [row[-len(CLIENT_FIELDS):] for row in rows]
    rows = [row[:-len(CLIENT_FIELDS)] for row in rows]
    minflow = [row[-len(MINFLOW_FIELDS):] for row in rows]
    rows = [row[:-len(MINFLOW_FIELDS)] for row in rows]
    coast_width = len(COAST8_FIELDS) + len(DRAIN8_FIELDS)
    coasting = [row[-coast_width:] for row in rows]
    rows = [row[:-coast_width] for row in rows]
    damping = [row[-len(DAMP8_FIELDS):] for row in rows]
    rows = [row[:-len(DAMP8_FIELDS)] for row in rows]
    stretches = [row[-len(STRETCH_FIELDS):] for row in rows]
    rows = [row[:-len(STRETCH_FIELDS)] for row in rows]
    probes = [row[-len(PROBE_FIELDS):] for row in rows]
    rows = [row[:-len(PROBE_FIELDS)] for row in rows]
    wires = [row[-len(WIRE_FIELDS):] for row in rows]
    rows = [row[:-len(WIRE_FIELDS)] for row in rows]
    margins = [row[-len(MARGIN_FIELDS):] for row in rows]
    rows = [row[:-len(MARGIN_FIELDS)] for row in rows]
    gaps = [row[-len(ACKGAP_FIELDS):] for row in rows]
    rows = [row[:-len(ACKGAP_FIELDS)] for row in rows]
    early_rx = [row[-len(SNAP8_FIELDS):] for row in rows]
    rows = [row[:-len(SNAP8_FIELDS)] for row in rows]
    guards = [row[-len(GUARD8_FIELDS):] for row in rows]
    rows = [row[:-len(GUARD8_FIELDS)] for row in rows]
    inlets = [row[-len(INLET_FIELDS):] for row in rows]
    rows = [row[:-len(INLET_FIELDS)] for row in rows]
    rebounds = [row[-len(REBOUND_FIELDS):] for row in rows]
    rows = [row[:-len(REBOUND_FIELDS)] for row in rows]
    flights = [row[-len(FLIGHT8_FIELDS):] for row in rows]
    rows = [row[:-len(FLIGHT8_FIELDS)] for row in rows]
    stamps = [row[-len(STAMP_FIELDS):] for row in rows]
    rows = [row[:-len(STAMP_FIELDS)] for row in rows]
    idle = [row[-len(IDLE_FIELDS):] for row in rows]
    rows = [row[:-len(IDLE_FIELDS)] for row in rows]
    trims = [row[-len(TRIM_FIELDS):] for row in rows]
    rows = [row[:-len(TRIM_FIELDS)] for row in rows]
    rejoin = [row[-len(REJOIN_FIELDS):] for row in rows]
    rows = [row[:-len(REJOIN_FIELDS)] for row in rows]
    capacity = [row[-len(CAPACITY_FIELDS):] for row in rows]
    rows = [row[:-len(CAPACITY_FIELDS)] for row in rows]
    rescue = [row[-len(RESCUE_FIELDS):] for row in rows]
    rows = [row[:-len(RESCUE_FIELDS)] for row in rows]
    balances = [row[-len(BALANCE_FIELDS):] for row in rows]
    rows = [row[:-len(BALANCE_FIELDS)] for row in rows]
    stagger = [row[-len(STAGGER_FIELDS):] for row in rows]
    rows = [row[:-len(STAGGER_FIELDS)] for row in rows]
    cruise = [row[-len(CRUISE_FIELDS):] for row in rows]
    rows = [row[:-len(CRUISE_FIELDS)] for row in rows]
    send_buffers = [row[-len(TXBUF_FIELDS):] for row in rows]
    rows = [row[:-len(TXBUF_FIELDS)] for row in rows]
    bdp = [row[-len(BDP_FIELDS):] for row in rows]
    rows = [row[:-len(BDP_FIELDS)] for row in rows]
    auto = [row[-len(AUTO_FIELDS):] for row in rows]
    rows = [row[:-len(AUTO_FIELDS)] for row in rows]
    single = [row[-len(SINGLE_FIELDS):] for row in rows]
    rows = [row[:-len(SINGLE_FIELDS)] for row in rows]
    flight = [row[-len(FLOCK_FIELDS):] for row in rows]
    rows = [row[:-len(FLOCK_FIELDS)] for row in rows]
    takeoff = [row[-2:] for row in rows]
    rows = [row[:-2] for row in rows]
    front = [row[-4:] for row in rows]
    rows = [row[:-4] for row in rows]
    prefix = [row[-3:] for row in rows]
    rows = [row[:-3] for row in rows]
    copies = [row[-3:] for row in rows]
    rows = [row[:-3] for row in rows]
    cadence = [row[-len(CADENCE_FIELDS):] for row in rows]
    rows = [row[:-len(CADENCE_FIELDS)] for row in rows]
    order_info = [row[-len(ORDER_FIELDS):] for row in rows]
    rows = [row[:-len(ORDER_FIELDS)] for row in rows]
    usage = [row[-len(CPU_FIELDS):] for row in rows]
    rows = [row[:-len(CPU_FIELDS)] for row in rows]
    workers = [row[-len(WORKER_FIELDS):] for row in rows]
    rows = [row[:-len(WORKER_FIELDS)] for row in rows]
    affinity = [row[-len(AFFINITY_FIELDS):] for row in rows]
    rows = [row[:-len(AFFINITY_FIELDS)] for row in rows]
    width = 5 + len(START_MS)
    spread = [row[-width:] for row in rows]
    rows = [row[:-width] for row in rows]
    timing = [row[141:-15] for row in rows]
    pending = [row[-15:-2] for row in rows]
    policies = [row[-2:] for row in rows]
    rows = [row[:141] for row in rows]
    if any(row[53] is not None for row in rows):
        if not has_bulk:
            # The bulk and clamp experiments extend the same WAN queue columns.
            rows = [row[:46] + row[53:] for row in rows]
        headers.extend(["group_clamp_KiB", "download_mean_snd_wnd_bytes", "download_peak_snd_wnd_bytes",
                        "sim_up_bytes", "sim_up_drops", "sim_down_bytes", "sim_down_drops", "down_payload_pct"])
    if has_stage:
        headers.extend(["stage_interval_ms", "stage_elapsed_us"])
    elif has_paths:
        pos = len(headers)
        rows = [row[:pos] + row[pos + 2:] for row in rows]
    if has_stage or has_paths:
        headers.extend(["up_first_500ms_Gbps", "up_first_1s_Gbps", "down_first_500ms_Gbps", "down_first_1s_Gbps"])
    if has_paths:
        for dev in ("lan", "mape"):
            headers.extend(f"{dev}_qdisc{suffix}" for suffix in ("", "_bytes", "_packets", "_drops"))
        headers.extend(f"relay_{leg}_ipv{v}_retransmitted_pct" for leg in ("lan", "wan") for v in (4, 6))
    if has_steady:
        headers.extend(["fq_timer_slack_us", "steady_up_Gbps", "steady_down_Gbps", "steady_sim_up_Gbps",
                        "steady_sim_up_drops", "steady_sim_down_Gbps", "steady_sim_down_drops", "meter_max_lag_us"])
    if has_lift:
        headers.extend(["lift_limit_KiB", "lift_checks", "lift_eligible", "lift_socket_updates", "lift_final_KiB"])
    if has_lan_rx:
        headers.extend(["lan_rx_target_KiB", "lan_rx_up_mean_bytes", "lan_rx_down_mean_bytes"])
    elif has_wan_rx or has_opening:
        pos = len(headers)
        rows = [row[:pos] + row[pos + 3:] for row in rows]
    if has_wan_rx:
        headers.extend(["wan_rx_limit_KiB", "wan_rx_final_KiB"])
    elif has_opening:
        pos = len(headers)
        rows = [row[:pos] + row[pos + 2:] for row in rows]
    if has_opening:
        headers.extend(["opening_initial_KiB", "opening_full_us", "opening_socket_updates"])
        for version in (4, 6):
            headers.extend([f"down_ipv{version}_first_1s_Gbps", f"down_ipv{version}_first_1s_under_500Mbps"])
        headers.extend(["opening_clients", "opening_uploads", "sim_up_first_2s_drops", "sim_down_first_2s_drops"])
    if has_batch:
        headers.extend(["gso_max_segs", "wan_tx_bytes", "wan_tx_packets", "mape_tx_bytes", "mape_tx_packets",
                        "down_first_1s_rtt_samples", "down_first_1s_mean_srtt_us", "down_first_1s_peak_srtt_us"])
    if has_flight:
        headers.append("wan_initial_cwnd_segments")
    if has_growth:
        unused = 0 if has_flight else 1 if has_batch else 9
        pos = len(headers)
        rows = [row[:pos] + row[pos + unused:] for row in rows]
        headers.extend(["rise_step_KiB", "growth_latest_us", "growth_sent_bytes", "growth_resent_bytes",
                        "growth_retransmitted_pct", "growth_min_cwnd_bytes", "growth_total_cwnd_bytes"])
    if has_per_flow:
        headers.extend(["per_flow_opening", "opening_max_spread_KiB", "opening_full_span_us"])
    if has_overlap:
        rows = [row[:len(headers)] + row[-14:] for row in rows]
        headers.extend(["overlap_policy_ms", "overlap_paused_uploads", "overlap_max_wait_us"])
    if has_rank:
        rows = [row[:len(headers)] + row[-11:] for row in rows]
        headers.extend(["rank_policy_KiB", "rank_first4_accept_matches", "rank_first4_steady_Gbps",
                        "rank_last4_steady_Gbps", "rank_last4_under_800Mbps"])
    if has_boost:
        rows = [row[:len(headers)] + row[-6:] for row in rows]
        headers.extend(["boost_threshold_Mbps", "boost_interval_us", "boost_received_bytes",
                        "boost_start_Gbps", "boost_eligible", "boost_applied"])
    has_pending = any(sample[0] is not None for sample in pending)
    if any(sample[0] is not None for sample in timing) or has_pending:
        has_sack = any(sample[8] is not None for sample in timing)
        rows = [row[:len(headers)] + (sample if has_sack else sample[:8] + sample[10:])
                for row, sample in zip(rows, timing)]
        headers.extend(f"down_median_ack_{n}_us" for n in ("64KiB", "1MiB", "4MiB", "16MiB"))
        headers.extend(f"sim_{way}_first_{ms}ms_drops" for way in ("up", "down") for ms in (250, 500))
        if has_sack:
            headers.extend(["tcp_comp_sack_nr", "relay_compressed_acks"])
        if any(sample[10] is not None for sample in timing):
            headers.extend(["initrwnd_ipv4", "initrwnd_ipv6", "initial_ipv4_bytes", "initial_ipv6_bytes"])
            headers.extend(f"sim_{way}_first_{ms}ms_drops" for way in ("up", "down") for ms in START_MS)
        if any(sample[-4] is not None for sample in timing):
            headers.append("startup_credit_ratio")
        if any(row[3] in HEADROOM for row in rows):
            headers.extend(["lift_small_steps", "lift_early_steps", "lift_falls_1Gbps"])
    if has_pending:
        rows = [row + sample for row, sample in zip(rows, pending)]
        headers.append("wan_sample_max_lag_us")
        for ms in UNSENT_MS:
            headers.extend([f"wan_unsent_{ms}ms_bytes", f"wan_interval_{ms}ms_sent_bytes",
                            f"wan_interval_{ms}ms_retry_bytes", f"wan_interval_{ms}ms_retry_pct"])
    if any(policy is not None for policy, _ in policies):
        rows = [row + sample for row, sample in zip(rows, policies)]
        headers.extend(["solo_policy", "solo_changed_sockets"])
    if any(sample[0] is not None for sample in spread):
        rows = [row + sample for row, sample in zip(rows, spread)]
        headers.extend(["restart_gap_ms", "deferred_uploads", "max_restart_wait_us"])
        headers.extend(f"download_acked_{ms}ms_bytes" for ms in (*START_MS, 250, 500))
    if any(sample[0] is not None for sample in affinity):
        rows = [row + sample for row, sample in zip(rows, affinity)]
        headers.extend(AFFINITY_FIELDS)
    if any(sample[0] is not None for sample in workers):
        rows = [row + sample for row, sample in zip(rows, workers)]
        headers.extend(WORKER_FIELDS)
    if any(sample[0] is not None for sample in usage):
        rows = [row + sample for row, sample in zip(rows, usage)]
        headers.extend(CPU_FIELDS)
    if any(sample[0] is not None for sample in order_info):
        rows = [row + sample for row, sample in zip(rows, order_info)]
        headers.extend(ORDER_FIELDS)
    if any(sample[0] is not None for sample in cadence):
        rows = [row + sample for row, sample in zip(rows, cadence)]
        headers.extend(CADENCE_FIELDS)
    if any(row[3] in SETTLE for row in rows):
        rows = [(*row, SETTLE.get(row[3])) for row in rows]
        headers.append("duplex_opening_target_KiB")
    if any(sample[0] is not None for sample in copies):
        rows = [row + sample for row, sample in zip(rows, copies)]
        headers.extend(["down_buffer_KiB", "down_buffer_writes", "down_largest_write"])
    if any(sample[0] is not None for sample in prefix):
        rows = [row + sample for row, sample in zip(rows, prefix)]
        headers.extend(["prefix_buffer_KiB", "prefix_buffer_writes", "prefix_largest_write"])
    if any(sample[0] is not None for sample in front):
        rows = [row + sample for row, sample in zip(rows, front)]
        headers.extend(["front_enabled", "front_first", "front_updates", "front_max_KiB"])
    if any(sample[0] is not None for sample in takeoff):
        rows = [row + sample for row, sample in zip(rows, takeoff)]
        headers.extend(["takeoff_after_MiB", "takeoff_late_ratio"])
    if any(sample[0] is not None for sample in flight):
        rows = [row + sample for row, sample in zip(rows, flight)]
        headers.extend(FLOCK_FIELDS)
    if any(sample[0] is not None for sample in single):
        rows = [row[:len(headers)] + sample for row, sample in zip(rows, single)]
        headers.extend(SINGLE_FIELDS)
    if any(sample[1] is not None for sample in auto):
        rows = [row + sample for row, sample in zip(rows, auto)]
        headers.extend(AUTO_FIELDS)
    if any(sample[1] is not None for sample in bdp):
        rows = [row + sample for row, sample in zip(rows, bdp)]
        headers.extend(BDP_FIELDS)
    if any(sample[0] is not None for sample in send_buffers):
        rows = [row + sample for row, sample in zip(rows, send_buffers)]
        headers.extend(TXBUF_FIELDS)
    if any(sample[0] is not None for sample in cruise):
        rows = [row + sample for row, sample in zip(rows, cruise)]
        headers.extend(CRUISE_FIELDS)
    if any(sample[0] is not None for sample in stagger):
        rows = [row + sample for row, sample in zip(rows, stagger)]
        headers.extend(STAGGER_FIELDS)
    if any(sample[0] is not None for sample in balances):
        rows = [row + sample for row, sample in zip(rows, balances)]
        headers.extend(BALANCE_FIELDS)
    if any(sample[0] is not None for sample in rescue):
        rows = [row + sample for row, sample in zip(rows, rescue)]
        headers.extend(RESCUE_FIELDS)
    if any(sample[0] is not None for sample in capacity):
        rows = [row + sample for row, sample in zip(rows, capacity)]
        headers.extend(CAPACITY_FIELDS)
    if any(sample[0] is not None for sample in rejoin):
        rows = [row + sample for row, sample in zip(rows, rejoin)]
        headers.extend(REJOIN_FIELDS)
    if any(sample[0] is not None for sample in trims):
        rows = [row + sample for row, sample in zip(rows, trims)]
        headers.extend(TRIM_FIELDS)
    if any(sample[0] is not None for sample in idle):
        # Preserve the original two-column schema for older idle comparisons.
        width = len(IDLE_FIELDS) if any(sample[2] for sample in idle) else 2
        rows = [row + sample[:width] for row, sample in zip(rows, idle)]
        headers.extend(IDLE_FIELDS[:width])
    if any(sample[0] is not None for sample in stamps):
        rows = [row + sample for row, sample in zip(rows, stamps)]
        headers.extend(STAMP_FIELDS)
    if any(row[3] in RAMP8 for row in rows):
        rows = [row + (RAMP8.get(row[3]),) for row in rows]
        headers.append("download_growth_ratio")
    if any(sample[0] is not None for sample in flights):
        rows = [row + sample for row, sample in zip(rows, flights)]
        headers.extend(FLIGHT8_FIELDS)
    if any(sample[0] is not None for sample in rebounds):
        rows = [row + sample for row, sample in zip(rows, rebounds)]
        headers.extend(REBOUND_FIELDS)
    if any(sample[0] is not None for sample in inlets):
        rows = [row + sample for row, sample in zip(rows, inlets)]
        headers.extend(INLET_FIELDS)
    if any(sample[0] is not None for sample in guards):
        rows = [row + sample for row, sample in zip(rows, guards)]
        headers.extend(GUARD8_FIELDS)
    if any(sample[1] is not None for sample in early_rx):
        rows = [row + sample for row, sample in zip(rows, early_rx)]
        headers.extend(SNAP8_FIELDS)
    with_gaps = any(sample[0] is not None for sample in gaps)
    if with_gaps:
        rows = [row + sample for row, sample in zip(rows, gaps)]
        headers.extend(ACKGAP_FIELDS)
    with_margins = any(sample[0] is not None for sample in margins)
    if with_margins:
        rows = [row + sample for row, sample in zip(rows, margins)]
        headers.extend(MARGIN_FIELDS)
    if any(sample[0] is not None for sample in wires):
        rows = [row + sample for row, sample in zip(rows, wires)]
        headers.extend(WIRE_FIELDS)
    with_probes = any(sample[0] is not None for sample in probes)
    if with_probes:
        rows = [row + sample for row, sample in zip(rows, probes)]
        headers.extend(PROBE_FIELDS)
    with_stretches = any(sample[1] is not None for sample in stretches)
    if with_stretches:
        rows = [row + sample for row, sample in zip(rows, stretches)]
        headers.extend(STRETCH_FIELDS)
    with_damping = any(sample[0] is not None for sample in damping)
    limited = any(sample[-1] is not None for sample in damping)
    if with_damping:
        fields = DAMP8_FIELDS if limited else DAMP8_FIELDS[:-1]
        rows = [row + sample[:len(fields)] for row, sample in zip(rows, damping)]
        headers.extend(fields)
    with_coast = any(sample[0] is not None for sample in coasting)
    if with_coast:
        fields = COAST8_FIELDS
        if any(sample[0] == 5 for sample in coasting):
            fields += DRAIN8_FIELDS
        rows = [row + sample[:len(fields)] for row, sample in zip(rows, coasting)]
        headers.extend(fields)
    with_minflow = any(sample[0] is not None for sample in minflow)
    if with_minflow:
        rows = [row + sample for row, sample in zip(rows, minflow)]
        headers.extend(MINFLOW_FIELDS)
    with_client_rx = any(sample[0] is not None for sample in client_rx)
    if with_client_rx:
        rows = [row + sample for row, sample in zip(rows, client_rx)]
        headers.extend(CLIENT_FIELDS)
    with_active = any(sample[0] is not None for sample in active_windows)
    if with_active:
        rows = [row + sample for row, sample in zip(rows, active_windows)]
        headers.extend(ACTIVE_FIELDS)
    if any(sample[0] is not None for sample in reservations):
        rows = [row + sample for row, sample in zip(rows, reservations)]
        headers.extend(FAMILY_FIELDS)
    if any(sample[0] is not None for sample in family_rx):
        rows = [row + sample for row, sample in zip(rows, family_rx)]
        headers.extend(FAMILY_RX_FIELDS)
    with_shares = any(sample[0] is not None for sample in shares)
    if with_shares:
        rows = [row + sample for row, sample in zip(rows, shares)]
        headers.extend(SHARE_FIELDS)
    if any(sample[0] is not None for sample in loans):
        rows = [row + sample for row, sample in zip(rows, loans)]
        headers.extend(LEND_FIELDS)
    with_placement = any(sample[0] is not None for sample in placement)
    if with_placement:
        rows = [row + sample for row, sample in zip(rows, placement)]
        headers.extend(CPUSET_FIELDS)
    if any(sample[0] is not None for sample in cross):
        rows = [row + sample for row, sample in zip(rows, cross)]
        headers.extend(CROSS8_FIELDS)
    if any(sample[0] is not None for sample in burst):
        rows = [row + sample for row, sample in zip(rows, burst)]
        headers.extend(BURST_FIELDS)
    with_delay = any(sample[0] is not None for sample in delay_samples)
    if with_delay:
        rows = [row + sample for row, sample in zip(rows, delay_samples)]
        headers.extend(DELAY_FIELDS)
    with_queue_guard = any(sample[0] is not None for sample in queue_samples)
    if with_queue_guard:
        rows = [row + sample for row, sample in zip(rows, queue_samples)]
        headers.extend(QUEUE_FIELDS)
    with_launch = any(sample[0] is not None for sample in launch_samples)
    if with_launch:
        rows = [row + sample for row, sample in zip(rows, launch_samples)]
        headers.extend(LAUNCH_FIELDS)
    with_ease = any(sample[0] is not None for sample in ease_samples)
    if with_ease:
        rows = [row + sample for row, sample in zip(rows, ease_samples)]
        headers.extend(EASE_FIELDS)
    with_rounds = any(sample[0] is not None for sample in round_samples)
    if with_rounds:
        rows = [row + sample for row, sample in zip(rows, round_samples)]
        headers.extend(ROUNDS_FIELDS)
    with_rttdip = any(sample[0] is not None for sample in dip_samples)
    if with_rttdip:
        rows = [row + sample for row, sample in zip(rows, dip_samples)]
        headers.extend(RTTDIP_FIELDS + RTTDIP_RATES)
    with_earlyup = any(sample is not None for sample in early_samples)
    if with_earlyup:
        rows = [row + (sample or (None,) * len(EARLYUP_FIELDS)) for row, sample in zip(rows, early_samples)]
        headers.extend(EARLYUP_FIELDS)
    with_buffer20 = any(sample is not None for sample in buffer_samples)
    if with_buffer20:
        rows = [row + (sample or (None,) * len(BUFFER20_FIELDS)) for row, sample in zip(rows, buffer_samples)]
        headers.extend(BUFFER20_FIELDS)
    with_rampback = any(sample is not None for sample in ramp_samples)
    if with_rampback:
        rows = [row + (sample or (None,) * len(RAMPBACK_FIELDS)) for row, sample in zip(rows, ramp_samples)]
        headers.extend(RAMPBACK_FIELDS)
    with_softdown = any(sample is not None for sample in down_samples)
    if with_softdown:
        rows = [row + (sample or (None,) * len(SOFTDOWN_FIELDS)) for row, sample in zip(rows, down_samples)]
        headers.extend(SOFTDOWN_FIELDS)
    with_fdwarm = any(sample is not None for sample in fd_samples)
    if with_fdwarm:
        rows = [row + (sample or (None,) * len(FDWARM_FIELDS)) for row, sample in zip(rows, fd_samples)]
        headers.extend(FDWARM_FIELDS)
    with_even8 = any(sample is not None for sample in even_samples)
    if with_even8:
        rows = [row + (sample or (None,) * len(EVEN8_FIELDS)) for row, sample in zip(rows, even_samples)]
        headers.extend(EVEN8_FIELDS)
    with_smooth8 = any(sample is not None for sample in credit_samples)
    if with_smooth8:
        rows = [row + (sample or (None,) * len(SMOOTH8_FIELDS)) for row, sample in zip(rows, credit_samples)]
        headers.extend(SMOOTH8_FIELDS)
    if any(sample is not None for sample in recoveries):
        rows = [row + (sample or (None,) * len(RECOVERY_FIELDS)) for row, sample in zip(rows, recoveries)]
        headers.extend(RECOVERY_FIELDS)
    with_sack_delay = any(x is not None for x in sack_delays)
    if with_sack_delay:
        rows = [row + (delay,) for row, delay in zip(rows, sack_delays)]
        headers.append("tcp_comp_sack_delay_ns")
    with_bends = any(v is not None for v in bends)
    if with_bends:
        rows = [row + (value,) for row, value in zip(rows, bends)]
        headers.append("bend8_enabled")
    with_gro = any(gro)
    if with_gro:
        optional = ("wan_rps_mask", "wan_gro_list", "wan_initial_cwnd_ipv4_segments", "wan_initial_cwnd_ipv6_segments",
                    "window_lead", "wan_pacing_shift", "wan_start_MiB")
        extras = {name: i for i, name in enumerate(optional, start=len(GRO_FIELDS))
                  if any(sample and sample[i] is not None for sample in gro)}
        headers.extend(GRO_FIELDS)
        headers.extend(extras)
        columns = list(extras.values())
        if "wan_pacing_shift" in extras:
            headers.extend(("wan_tso_sizing_calls", "wan_tso_segment_budget_sum"))
            columns.extend((-7, -6))
        if "wan_start_MiB" in extras:
            headers.extend(("wan_start_entered", "wan_start_restored", "wan_start_calls",
                            "wan_start_enter_bytes", "wan_start_exit_bytes"))
            columns.extend(range(-5, 0))
        rows = [row + (sample[:len(GRO_FIELDS)] + tuple(sample[i] for i in columns) if sample else
                       (None,) * (len(GRO_FIELDS) + len(columns))) for row, sample in zip(rows, gro)]
    if any(crests):
        rows = [row + (sample or (None,) * len(CREST_FIELDS)) for row, sample in zip(rows, crests)]
        headers.extend(CREST_FIELDS)
    with_fronts = any(v is not None for v in fronts)
    if with_fronts:
        with_timers = any(sample and sample[3] is not None for sample in fronts)
        fields = FRONT_DIAL_FIELDS if with_timers else FRONT_DIAL_FIELDS[:3]
        rows = [row + (sample[:len(fields)] if sample else (None,) * len(fields)) for row, sample in zip(rows, fronts)]
        headers.extend(fields)
    with_phases = any(v is not None for v in phases)
    if with_phases:
        rows = [row + (sample or (None,) * len(PHASE_FIELDS)) for row, sample in zip(rows, phases)]
        headers.extend(PHASE_FIELDS)
    with_picks = any(x is not None for x in choices)
    if with_picks:
        rows = [row + (sample or (None,) * len(PICK_FIELDS)) for row, sample in zip(rows, choices)]
        headers.extend(PICK_FIELDS)
    with_duplex_gap = any(x is not None for x in duplex_gaps)
    if with_duplex_gap:
        rows = [row + (gap,) for row, gap in zip(rows, duplex_gaps)]
        headers.append("duplex_start_gap_us")
    with_download_gap = any(x is not None for x in download_gaps)
    if with_download_gap:
        rows = [row + (gap,) for row, gap in zip(rows, download_gaps)]
        headers.append("download_start_gap_us")
    writer.writerow(headers)
    writer.writerows(row[:len(headers)] for row in rows)

    def summary_key(row):
        key = (*row[2:7], row[12] or 8200)
        if with_gaps:
            key += (row[headers.index("ack_gap_us")],)
        if with_margins:
            key += (row[headers.index("wan_probe_margin_pct")],)
        if with_probes:
            key += (row[headers.index("wan_probe_up_gain")],)
        if with_delay:
            key += (row[headers.index("delay8_enabled")],)
            if has_batch and row[headers.index("setting")] in (STAMP_OFF, HANDOFF, HANDOFF_WIDE):
                key += (row[headers.index("gso_max_segs")],)
        if with_queue_guard:
            key += (row[headers.index("queue8_enabled")],)
        if with_launch:
            key += (row[headers.index("launch_enabled")],)
        if with_ease:
            key += (row[headers.index("easeup_enabled")],)
        if with_rounds:
            key += (row[headers.index("rounds_enabled")],)
        if with_rttdip:
            key += (row[headers.index("rttdip_enabled")], row[headers.index("opening_initial_KiB")])
        if with_earlyup:
            key += (row[headers.index("earlyup_enabled")],)
        if with_buffer20:
            key += (row[headers.index("buffer20_enabled")],)
        if with_rampback:
            key += (row[headers.index("rampback_enabled")],)
        if with_softdown:
            key += (row[headers.index("softdown_enabled")],)
        if with_fdwarm:
            key += (row[headers.index("fdwarm_enabled")],)
        if with_even8:
            key += (row[headers.index("even8_enabled")],)
        if with_smooth8:
            key += (row[headers.index("smooth8_step_KiB")],)
        if with_sack_delay:
            key += (row[headers.index("tcp_comp_sack_delay_ns")], row[headers.index("tcp_comp_sack_nr")])
        if with_bends:
            key += (row[headers.index("bend8_enabled")],)
        if with_gro:
            enabled = row[headers.index("wan_gro")]
            key += (enabled if enabled is not None else -1,)
            key += tuple(str(row[headers.index(name)]) if row[headers.index(name)] is not None else ""
                         for name in extras)
        if with_fronts:
            key += (row[headers.index("front8_gap_us")],)
            if any(crests):
                key += (row[headers.index("wan_initial_cwnd_segments")] or -1,)
            if with_timers:
                key += (row[headers.index("front8_nanosleep")],)
        if with_phases:
            key += (row[headers.index("phase8_spacing_us")],)
        if with_picks:
            key += (row[headers.index("pick8_enabled")],)
        if with_duplex_gap:
            key += (row[headers.index("duplex_start_gap_us")],)
        if with_download_gap:
            key += (row[headers.index("download_start_gap_us")],)
        if with_stretches:
            key += (row[headers.index("lift_limit_KiB")],)
        if with_damping:
            threshold = row[headers.index("damp8_threshold")]
            key += (threshold if threshold is not None else -1,)
            if limited:
                key += (row[headers.index("damp8_sample_limit")] or 0,)
        if with_coast:
            policy = row[headers.index("coast8_policy")]
            key += (policy if policy is not None else -1,)
        if with_minflow:
            step = row[headers.index("minflow_step_KiB")]
            key += (step if step is not None else -1,)
        if with_client_rx:
            key += (row[headers.index("client_down_100ms_bytes")] is not None,)
        if with_active:
            for field in ("active8_paused", "active8_policy"):
                value = row[headers.index(field)]
                key += (value if value is not None else -1,)
        if with_placement:
            key += (row[headers.index("relay_cpu_mask")] or 0,)
        if with_shares:
            value = row[headers.index("share8_paced")]
            key += (value if value is not None else -1,)
        return key

    for key in sorted({summary_key(row) for row in rows}):
        cases = [row for row in rows if summary_key(row) == key]
        columns = list(zip(*cases))
        print(key, len(cases), [round(statistics.median(col), 4) if col[0] != "" else "-"
                               for col in columns[7:10] + columns[13:15]], file=sys.stderr)
