"""Match virtual downlink drops to the eight remote TCP senders on the guest clock."""
import csv
import math
import sys
from pathlib import Path

from summarize import BALANCE, CAPACITY, CRUISE, IDLE, REJOIN, RESCUE, STAGGER, TRIM, read_trials


TIMES = range(600, 9801, 200)
STREAMS = range(8, 16)


def capacity_samples(lines, tcp, mss, paused):
    # read_trials already matched every readback to its RESIZE and LIFT.
    sizes, updates, stopped = {}, [(0, 2240, 3840)], {}
    for line in lines:
        if line.startswith("RCVMEM "):
            _, seq, epoch, _, end, kib = line.split()
            sizes[seq] = int(end) - int(epoch), int(kib)
        elif line.startswith("RESIZE "):
            _, seq, target, *_ = line.split()
            at, size = sizes[seq]
            updates.append((at, int(target), size))
        elif line.startswith("WAKE "):
            _, _, _, _, _, _, epoch, _, _, end, _, target, writes = line.split()
            if int(writes):
                updates.append((int(end) - int(epoch), int(target), 3840))
        elif line.startswith("PAUSE_PAIR "):
            _, stream, _, _, _, count = line.split()
            stopped[int(stream)] = int(count) * 65536
    if not paused:
        if stopped:
            raise ValueError("unexpected paused sender in continuous transfer")
        for ms in TIMES[1:]:
            _, target, size = max(update for update in updates if update[0] <= ms * 1000)
            yield ms, (target, size)
        return
    for stream in (8, 9):
        # Allow the peer's TCP send queue to drain, then verify the entire
        # quiet interval and the resumption of delivery on both connections.
        if (any(tcp[ms, stream][-1] != stopped[stream] for ms in TIMES if 3000 <= ms <= 6800)
                or tcp[8000, stream][-1] <= stopped[stream]):
            raise ValueError("paused sender byte count mismatch")
    for ms in TIMES[1:]:
        _, target, size = max(update for update in updates if update[0] <= ms * 1000)
        pair_delta = sum(tcp[ms, i][-1] - tcp[ms - TIMES.step, i][-1] for i in (8, 9))
        windows = sum(tcp[ms, i][2] for i in range(10, 16))
        headroom = sum(tcp[ms, i][1] * mss[i] >= tcp[ms, i][2] for i in range(10, 16))
        yield ms, (target, size, pair_delta, windows, headroom)


def intervals(index, settings, lines, capacity_mode=None):
    links, tcp, mss, end, meters = {}, {}, {}, {}, {}
    epochs = set()
    for line in lines:
        if not line.startswith(("DIP_", "METER ", "SYN_WND ", "DOWNLOAD_INFO ", "WINDOW ")):
            continue
        tag, trial, *args = line.split()
        if trial != index:
            raise ValueError("misplaced trace data")
        if tag == "METER" and args[0] == "downlink":
            meters[int(args[1]) * 1000] = args[2:]
        elif tag == "DIP_LINK":
            ms = int(args[0])
            if ms not in TIMES or ms in links:
                raise ValueError("unexpected or duplicate link sample")
            links[ms] = args[1:]
        elif tag == "DIP_TCP":
            stream, ms, us, cwnd, window, resent, acked = map(int, args)
            if (stream not in STREAMS or ms not in TIMES or (ms, stream) in tcp
                    or not ms * 1000 <= us <= ms * 1000 + 25000 or min(cwnd, window) <= 0):
                raise ValueError("invalid or duplicate sender sample")
            tcp[ms, stream] = us, cwnd, window, resent, acked
        elif tag == "SYN_WND":
            mss[int(args[0])] = int(args[2])
        elif tag == "DOWNLOAD_INFO":
            sent, resent = map(int, args[1:3])
            end[int(args[0])] = sent - resent, resent
        elif tag == "WINDOW" and args[1] == "server":
            epochs.add(float(args[2]))
        elif tag.startswith("DIP_"):
            raise ValueError("unknown trace data")

    if len(epochs) != 1:
        raise ValueError("inconsistent transfer clock")
    epoch = epochs.pop()
    if len(links) != len(TIMES) or len(tcp) != len(TIMES) * len(STREAMS):
        raise ValueError("missing trace data")
    if any(links[ms] != meters[ms] for ms in (2000, 9000)):
        raise ValueError("link counters do not match the steady interval")
    samples = dict(capacity_samples(lines, tcp, mss, CAPACITY[capacity_mode][1])) if capacity_mode else {}
    reached = dipped = False
    for ms in TIMES:
        origin, start, stop, sent, drops = links[ms]
        due = epoch + ms / 1000
        if float(origin) != epoch or not due - 0.000001 <= float(start) <= float(stop) <= due + 0.025:
            raise ValueError("invalid link sample time")
        cwnd_bytes = window_bytes = retries = lost_flows = falling = 0
        rate = 0.0
        for stream in STREAMS:
            us, cwnd, window, resent, acked = tcp[ms, stream]
            if not 0 <= resent <= end[stream][1] or not 0 < acked <= end[stream][0]:
                raise ValueError("sender counters outside transfer")
            cwnd_bytes += cwnd * mss[stream]
            window_bytes += window
            if ms == TIMES.start:
                continue
            old_us, old_cwnd, _, old_resent, old_acked = tcp[ms - TIMES.step, stream]
            if resent < old_resent or acked < old_acked:
                raise ValueError("sender counters decreased")
            rate += (acked - old_acked) * 8 / (us - old_us) / 1000
            retries += resent - old_resent
            lost_flows += resent > old_resent
            falling += cwnd < old_cwnd
        if ms != TIMES.start:
            byte_delta = int(sent) - prev_sent
            drop_delta = int(drops) - prev_drops
            if min(byte_delta, drop_delta) < 0 or not math.isfinite(rate):
                raise ValueError("invalid link delta")
            first = reached and not dipped and rate < 8
            dipped |= first
            reached |= rate >= 9
            row = (index, settings, ms, round(rate, 6), int(first), drop_delta, byte_delta,
                   retries, lost_flows, falling, cwnd_bytes, window_bytes)
            if capacity_mode:
                row += (STAGGER[capacity_mode], CAPACITY[capacity_mode][0], *samples[ms])
            if capacity_mode in REJOIN:
                row += (REJOIN[capacity_mode],)
            if capacity_mode in TRIM:
                row += (TRIM[capacity_mode],)
            if capacity_mode in IDLE:
                row += (int(IDLE[capacity_mode] > 0),)
            yield row
        prev_sent, prev_drops = int(sent), int(drops)


def opening_drops(index, span, lines):
    # Bound the eight writes using whole counter reads on either side of them.
    # The straddling interval cannot be attributed to either side.
    samples = {}
    epoch = None
    for line in lines:
        if line.startswith("RAMP_END "):
            _, _, epoch, begin, end = line.split()
            epoch, begin, end = map(int, (epoch, begin, end))
        elif line.startswith("RAMP_LINK "):
            _, trial, offset, *values = line.split()
            ms = int(offset)
            if trial != index or ms not in range(255, 500, 5) or ms in samples:
                raise ValueError("misplaced or duplicate opening sample")
            samples[ms] = values
        elif line.startswith(f"START_LINK {index} downlink "):
            _, _, _, offset, *values = line.split()
            if int(offset) in (250, 500):
                samples[int(offset)] = values

    times = range(250, 501, 5)
    if epoch is None or samples.keys() != set(times):
        raise ValueError("incomplete opening trace")
    prev_stop = prev_sent = prev_drops = 0
    before = after = None
    drops = {}
    for ms in times:
        origin, start, stop, sent, lost = samples[ms]
        due = epoch + ms * 1000
        start, stop = float(start) * 1e6, float(stop) * 1e6
        sent, lost = int(sent), int(lost)
        if (float(origin) != epoch / 1e6 or not due - 1 <= start <= stop <= due + 5000
                or start < prev_stop or sent < prev_sent or lost < prev_drops):
            raise ValueError("invalid opening sample")
        if stop < begin:
            before = ms
        # monoUS truncates to microseconds. Exclude the entire final microsecond.
        if start >= end + 1 and after is None:
            after = ms
        drops[ms] = lost
        prev_stop, prev_sent, prev_drops = stop, sent, lost
    if before is None or after is None or before < 280 or after > 470:
        raise ValueError("insufficient samples around window update")
    return (index, span, begin - epoch, end - epoch, before, after,
            drops[before] - drops[before - 30], drops[after] - drops[before],
            drops[after + 30] - drops[after], drops[500] - drops[250])


def trace(path, opening=False):
    # Validate payload, stream identities, epochs, paths and window decisions first.
    trials = list(read_trials(path))
    cases = path.read_text().split("CASE ")
    if len(cases) != len(trials) + 1 or len(trials) < 2 or trials[0][3:6] != ("base", "down", "1"):
        raise ValueError("expected a warmup and duplex transfers")
    if any("DIP_" in case or "RAMP_LINK " in case for case in cases[:2]):
        raise ValueError("unexpected warmup trace")
    stagger = trials[1][3] in STAGGER
    balance = trials[1][3] in BALANCE
    rescue = trials[1][3] in RESCUE
    capacity = trials[1][3] in CAPACITY
    rejoin = trials[1][3] in REJOIN
    trim = trials[1][3] in TRIM
    idle = trials[1][3] in IDLE
    hold = any(IDLE.get(trial[3]) == 2 for trial in trials)
    if opening and not rescue:
        raise ValueError("opening trace requires a rescue run")
    for trial, case in zip(trials[1:], cases[2:]):
        if trial[3] not in CRUISE or trial[4:6] != ("both", "timed10"):
            raise ValueError("expected a ten-second duplex transfer")
        if (trial[3] in STAGGER) != stagger or (trial[3] in BALANCE) != balance:
            raise ValueError("mixed trace profiles")
        if (trial[3] in RESCUE) != rescue or ("RAMP_LINK " in case) != rescue:
            raise ValueError("mixed opening profiles")
        lines = case.splitlines()
        if rescue:
            summary = opening_drops(trial[1], RESCUE[trial[3]], lines)
        if (trial[3] in REJOIN) != rejoin:
            raise ValueError("mixed rejoin profiles")
        if (trial[3] in TRIM) != trim:
            raise ValueError("mixed continuous transfer profiles")
        if (trial[3] in IDLE) != idle:
            raise ValueError("mixed idle recovery profiles")
        if (trial[3] in CAPACITY) != capacity or (capacity and not trim and not CAPACITY[trial[3]][1]):
            raise ValueError("expected a separate paused-pair trace")
        for row in intervals(trial[1], CRUISE[trial[3]], lines, trial[3] if capacity else None):
            if stagger and not capacity:
                row += (STAGGER[trial[3]],)
            if balance:
                row += (BALANCE[trial[3]],)
            if rescue:
                row += (RESCUE[trial[3]], summary[3])
            if hold:
                row += (int(IDLE[trial[3]] == 2),)
            if not opening:
                yield row
        if opening:
            yield summary


if __name__ == "__main__":
    opening = sys.argv[1:-1] == ["--opening"]
    if len(sys.argv) != 2 + int(opening) or sys.argv[-1] == "--opening":
        raise SystemExit("usage: python3 loss_trace.py [--opening] trace.log")
    rows = list(trace(Path(sys.argv[-1]), opening))
    out = csv.writer(sys.stdout, delimiter="\t", lineterminator="\n")
    columns = ("round", "threshold_Mbps", "end_ms", "acked_Gbps", "first_below_8_after_9",
               "downlink_drops", "downlink_bytes", "resent_bytes", "resending_flows",
               "smaller_cwnd_flows", "cwnd_bytes", "advertised_window_bytes")
    if opening:
        columns = ("round", "opening_blend_ms", "update_start_us", "opening_target_us",
                   "before_ms", "after_ms", "drops_pre_30ms", "drops_across_update",
                   "drops_post_30ms", "drops_250_500ms")
    elif len(rows[0]) > len(columns):
        columns += ("resize_spacing_ms",)
        if len(rows[0]) - len(columns) == 5:
            columns += ("adaptive_buffer", "target_KiB", "buffer_KiB", "reset_on_resume", "trim_enabled")
        elif len(rows[0]) - len(columns) in (6, 7, 8, 9):
            columns += ("adaptive_buffer", "target_KiB", "buffer_KiB", "pair_acked_bytes",
                        "other_six_window_bytes", "other_six_cwnd_ge_window")
            if len(rows[0]) > len(columns):
                columns += ("reset_on_resume",)
            if len(rows[0]) > len(columns):
                columns += ("idle_step_enabled",)
            if len(rows[0]) > len(columns):
                columns += ("idle_hold_enabled",)
        elif len(rows[0]) == len(columns) + 2:
            columns += ("opening_blend_ms", "opening_target_us")
        elif len(rows[0]) == len(columns) + 1:
            columns += ("faster_half_bias_KiB",)
    out.writerow(columns)
    out.writerows(rows)
