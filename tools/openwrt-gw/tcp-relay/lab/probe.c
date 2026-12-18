/* VM only. All network namespaces share the same monotonic clock. */
#ifdef RELAY_CPUSET8
#define _GNU_SOURCE
#include <dirent.h>
#include <sched.h>
#endif
#include <arpa/inet.h>
#include <errno.h>
#include <linux/pkt_sched.h>
#include <linux/rtnetlink.h>
#include <linux/tcp.h>
#include <net/if.h>
#include <pthread.h>
#ifdef RELAY_SHARE8
#include <semaphore.h>
#endif
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <time.h>
#include <linux/errqueue.h>
#include <linux/net_tstamp.h>
#include <unistd.h>

/* Keep the lab relay's amd64 TCP_INFO decoder in sync with Linux UAPI. */
_Static_assert(offsetof(struct tcp_info, tcpi_rtt) == 68, "tcpi_rtt");
_Static_assert(offsetof(struct tcp_info, tcpi_reordering) == 88, "tcpi_reordering");
_Static_assert(offsetof(struct tcp_info, tcpi_dsack_dups) == 216, "tcpi_dsack_dups");
_Static_assert(offsetof(struct tcp_info, tcpi_reord_seen) == 220, "tcpi_reord_seen");
_Static_assert(offsetof(struct tcp_info, tcpi_rcv_ooopack) == 224, "tcpi_rcv_ooopack");
_Static_assert(offsetof(struct tcp_info, tcpi_snd_cwnd) == 80, "tcpi_snd_cwnd");
_Static_assert(offsetof(struct tcp_info, tcpi_total_retrans) == 100, "tcpi_total_retrans");
_Static_assert(offsetof(struct tcp_info, tcpi_bytes_received) == 128, "tcpi_bytes_received");
_Static_assert(offsetof(struct tcp_info, tcpi_notsent_bytes) == 144, "tcpi_notsent_bytes");
_Static_assert(offsetof(struct tcp_info, tcpi_bytes_sent) == 200, "tcpi_bytes_sent");
_Static_assert(offsetof(struct tcp_info, tcpi_bytes_retrans) == 208, "tcpi_bytes_retrans");

static void check(int ok, const char *msg)
{
    if (!ok) {
        perror(msg);
        exit(1);
    }
}

static double now(void)
{
    struct timespec ts;
    check(!clock_gettime(CLOCK_MONOTONIC, &ts), "clock");
    return ts.tv_sec + 1e-9 * ts.tv_nsec;
}

static void wait_until(double epoch)
{
    struct timespec when = {.tv_sec = (time_t)epoch,
                            .tv_nsec = (long)((epoch - (time_t)epoch) * 1e9)};
    check(!clock_nanosleep(CLOCK_MONOTONIC, TIMER_ABSTIME, &when, NULL), "sync");
}

#ifdef RELAY_CPUSET8
// Set affinity before the Go runtime creates any threads. Endpoints, RPS and
// the VM's own probes keep the original scheduler mask in both arms.
static void start_relay(char **args)
{
    check(!strcmp(args[0], "255") || !strcmp(args[0], "192"), "relay CPU mask");
    int mask = atoi(args[0]);
    cpu_set_t set;
    CPU_ZERO(&set);
    for (int cpu = 0; cpu < 8; cpu++)
        if (mask & (1 << cpu))
            CPU_SET(cpu, &set);
    check(!sched_setaffinity(0, sizeof(set), &set), "set relay affinity");
    args[0] = "/test/tcp-relay";
    execv(args[0], args);
    check(0, "start relay");
}

static void cpu_placement(FILE *f, int round, int pid, int second)
{
    char path[64], line[512];
    snprintf(path, sizeof(path), "/proc/%d/task", pid);
    DIR *dir = opendir(path);
    check(dir != NULL, "open relay tasks");
    int threads = 0, mask = 0, leader = 0;
    for (;;) {
        errno = 0;
        struct dirent *e = readdir(dir);
        if (!e) {
            check(!errno, "read relay tasks");
            break;
        }
        if (e->d_name[0] == '.')
            continue;
        int tid = atoi(e->d_name);
        cpu_set_t set;
        check(tid > 1, "relay TID");
        if (sched_getaffinity(tid, sizeof(set), &set)) {
            if (errno == ESRCH && tid != pid)
                continue; // A worker exited during enumeration.
            check(0, "read relay affinity");
        }
        int actual = 0;
        for (int cpu = 0; cpu < 8; cpu++)
            if (CPU_ISSET(cpu, &set))
                actual |= 1 << cpu;
        check((actual == 255 || actual == 192) && (!threads || actual == mask), "relay thread masks");
        mask = actual;
        leader |= tid == pid;
        threads++;
    }
    check(!closedir(dir) && leader && threads >= 2, "relay task count");

    // Use the same /proc/stat snapshot as RELAY_CPU. Include steal in
    // elapsed ticks, and retain softirq as a subset of busy ticks.
    check(fgets(line, sizeof(line), f) != NULL, "end aggregate CPU line");
    printf("CPUSET_SAMPLE %d %d %d %d %d", round, pid, second, mask, threads);
    for (int i = 0; i < 8; i++) {
        int cpu;
        unsigned long long user, nice, system, idle, io, irq, soft, steal;
        check(fgets(line, sizeof(line), f) &&
              sscanf(line, "cpu%d %llu %llu %llu %llu %llu %llu %llu %llu",
                     &cpu, &user, &nice, &system, &idle, &io, &irq, &soft, &steal) == 9 && cpu == i,
              "per-CPU time");
        printf(" %llu %llu %llu", user + nice + system + irq + soft, idle + io + steal, soft);
    }
    putchar('\n');
}
#endif

// Sample the live relay PID and all guest CPUs at the same deadlines as
// the receivers. The VM totals include the simulated endpoints and ISP.
static void relay_cpu(int round, int pid, double epoch, int long_run)
{
    clockid_t clock;
    check(round > 0 && pid > 1 && epoch > now(), "CPU probe arguments");
    check(!clock_getcpuclockid(pid, &clock), "relay process clock");
    static const int seconds[] = {0, 1, 2, 9};
    for (int n = 0; n < (long_run ? 4 : 3); ++n) {
        double due = epoch + seconds[n];
        wait_until(due + 0.000001);
        struct timespec usage;
        double start = now();
        check(!clock_gettime(clock, &usage), "relay CPU time");
        FILE *f = fopen("/proc/stat", "r");
        unsigned long long user, nice, system, idle, io, irq, soft, steal;
        check(f && fscanf(f, "cpu %llu %llu %llu %llu %llu %llu %llu %llu",
                          &user, &nice, &system, &idle, &io, &irq, &soft, &steal) == 8, "guest CPU time");
#ifdef RELAY_CPUSET8
        cpu_placement(f, round, pid, seconds[n]);
#endif
        check(!fclose(f), "close CPU stats");
        double end = now();
        check(start >= due && end <= due + 0.025, "CPU probe deadline");
        printf("RELAY_CPU %d %d %d %.6f %.6f %.6f %lld %llu %llu %llu %llu\n",
               round, pid, seconds[n], epoch, start, end,
               (long long)usage.tv_sec * 1000000000 + usage.tv_nsec,
               user + nice + system + irq + soft, idle + io, soft, steal);
    }
}

// The server namespace contains only the simulated peers. Read its two
// CUBIC HyStart event counters and the respective congestion window sums.
static void hystart(int round, double epoch, int final)
{
    const char *const fields[] = {"TCPHystartTrainDetect", "TCPHystartTrainCwnd",
                                   "TCPHystartDelayDetect", "TCPHystartDelayCwnd"};
    const int ms[] = {-100, 50, 75, 100, 125, 150, 175, 200, 225, 250, 500};
    unsigned count = final ? 1 : sizeof(ms) / sizeof(ms[0]);
    for (unsigned i = 0; i < count; i++) {
        double due = epoch + ms[i] / 1000.0;
        if (!final)
            wait_until(due + 0.000001);
        double start = now();
        FILE *file = fopen("/proc/net/netstat", "r");
        char header[16384], values[16384];
        check(file && fgets(header, sizeof(header), file) && fgets(values, sizeof(values), file)
              && !strncmp(header, "TcpExt: ", 8) && !strncmp(values, "TcpExt: ", 8), "TCP counters");
        fclose(file);
        double end = now();
        check(final || (start >= due && end - due <= 0.025), "late HyStart sample");
        char *key, *value;
        char *name = strtok_r(header, " \n", &key), *number = strtok_r(values, " \n", &value);
        unsigned found = 0;
        unsigned long long counters[4] = {0};
        while (name && number) {
            for (int k = 0; k < 4; k++) {
                if (strcmp(name, fields[k]))
                    continue;
                char *last;
                counters[k] = strtoull(number, &last, 10);
                check(!*last && !(found & (1U << k)), "invalid HyStart field");
                found |= 1U << k;
            }
            name = strtok_r(NULL, " \n", &key);
            number = strtok_r(NULL, " \n", &value);
        }
        check(!name && !number && found == 15, "incomplete HyStart statistics");
        printf("HYSTART %d %d %.6f %.9f %.9f %llu %llu %llu %llu\n", round,
               final ? -1 : ms[i], epoch, start, end, counters[0], counters[1], counters[2], counters[3]);
    }
}

enum { STEADY_BEGIN = 2, STEADY_END = 9 };

// Read the same TBF counters as tc -s, bracketing the query on the guest clock.
static void meter(const char *dev, int round, double epoch)
{
    int fd = socket(AF_NETLINK, SOCK_RAW, NETLINK_ROUTE);
    int index = if_nametoindex(dev);
    check(fd >= 0 && index > 0 && epoch > 0, "meter");
    struct {
        struct nlmsghdr hdr;
        struct tcmsg tc;
    } req = {.hdr = {.nlmsg_len = NLMSG_LENGTH(sizeof(struct tcmsg)), .nlmsg_type = RTM_GETQDISC,
                     .nlmsg_flags = NLM_F_REQUEST | NLM_F_DUMP}, .tc = {.tcm_ifindex = index}};
    struct sockaddr_nl kernel = {.nl_family = AF_NETLINK};
    const int targets[] = {100, 125, 150, 175, 200, 225, 250, 500, STEADY_BEGIN * 1000, STEADY_END * 1000};
    int first = getenv("RELAY_SYN_WINDOW") ? 0 : getenv("RELAY_ACK_TIMING") ? 6 : 8;
    int count = 10;
#if defined(RELAY_DIP_TRACE) || defined(RELAY_CROSS8)
    // One counter read every 200 ms from 600 through 9800 ms, including 2 and 9 s.
    if (!strcmp(dev, "downlink"))
        count = 8 + 47;
#endif
#ifdef RELAY_BURST8
    // Both directions, 500 through 9900 ms. Reuse the same reads for the
    // usual start, steady and 200 ms downlink samples.
    count = 8 + 1880;
#endif
    int extra = 0;
#ifdef RELAY_RAMP_TRACE
    // Only during the separate diagnostic boot. Fill the downlink gap
    // between the normal 250 ms and 500 ms samples at 5 ms intervals.
    if (count != 10)
        extra = 49;
#endif
    int fill = 0;
#ifdef RELAY_CREST8
    // Replace the first six 25 ms intervals with 150 one-ms intervals.
    // Use one query at every shared deadline, including the 250 ms anchor.
    check(first == 0, "missing startup link samples");
    fill = targets[6] - targets[0] - 6;
#endif
    for (int sample = first; sample < count + extra + fill; sample++) {
        int i = sample < fill ? 0 : sample - fill;
        int j = i >= 7 + extra ? i - extra : i;
        int detail = i >= 7 && i < 7 + extra;
        int offset = detail ? 250 + 5 * (i - 6) :
                     count == 10 || j < 8 ? targets[j] : 600 + (j - 8) * 200;
#ifdef RELAY_BURST8
        if (j >= 8)
            offset = 500 + (j - 7) * 5;
#endif
#ifdef RELAY_CREST8
        if (i <= 6)
            offset = targets[0] + sample;
#endif
        struct tc_stats stats = {0};
        int found = 0, done = 0;
        req.hdr.nlmsg_seq = offset;
        wait_until(epoch + offset / 1000.0);
        double start = now();
        check(sendto(fd, &req, sizeof(req), 0, (void *)&kernel, sizeof(kernel)) == sizeof(req), "request");
        while (!done) {
            _Alignas(struct nlmsghdr) char data[32768];
            int len = recv(fd, data, sizeof(data), MSG_TRUNC);
            check(len > 0 && len <= (int)sizeof(data), "qdisc dump");
            for (struct nlmsghdr *h = (void *)data; NLMSG_OK(h, len); h = NLMSG_NEXT(h, len)) {
                check(h->nlmsg_seq == req.hdr.nlmsg_seq && !(h->nlmsg_flags & NLM_F_DUMP_INTR), "sequence");
                if (h->nlmsg_type == NLMSG_DONE) {
                    done = 1;
                    break;
                }
                check(h->nlmsg_type == RTM_NEWQDISC && h->nlmsg_len >= NLMSG_LENGTH(sizeof(struct tcmsg)),
                      "qdisc reply");
                struct tcmsg *q = NLMSG_DATA(h);
                if (q->tcm_ifindex != index || q->tcm_parent != TC_H_ROOT)
                    continue;
                int left = TCA_PAYLOAD(h), tbf = 0;
                for (struct rtattr *a = TCA_RTA(q); RTA_OK(a, left); a = RTA_NEXT(a, left)) {
                    if (a->rta_type == TCA_KIND)
                        tbf = RTA_PAYLOAD(a) == 4 && !memcmp(RTA_DATA(a), "tbf", 4);
                    if (a->rta_type == TCA_STATS && RTA_PAYLOAD(a) >= sizeof(stats)) {
                        memcpy(&stats, RTA_DATA(a), sizeof(stats));
                        found++;
                    }
                }
                check(tbf && left == 0, "expected root TBF");
            }
        }
        double end = now();
        check(found == 1, "missing TBF counters");
#ifdef RELAY_CREST8
        if (offset <= 250) {
            printf("CREST_LINK %d %c %d %.9f %.9f %llu %u %u\n", round, dev[0], offset, start, end,
                   (unsigned long long)stats.bytes, stats.drops, stats.backlog);
            if (offset % 25)
                continue;
        }
#endif
#ifdef RELAY_BURST8
        if (offset >= 500) {
            printf("BURST_LINK %d %c %d %.9f %.9f %llu %u %u\n", round, dev[0], offset, start, end,
                   (unsigned long long)stats.bytes, stats.drops, stats.backlog);
            if (offset > 500 && offset != 2000 && offset != 9000 &&
                (strcmp(dev, "downlink") || offset % 200))
                continue;
        }
#endif
#if defined(RELAY_DIP_TRACE) || defined(RELAY_CROSS8)
        if (detail) {
            printf("RAMP_LINK %d %d %.6f %.9f %.9f %llu %u\n", round, offset, epoch, start, end,
                   (unsigned long long)stats.bytes, stats.drops);
            continue;
        }
        if (count != 10 && offset >= 600 && !strcmp(dev, "downlink")) {
#ifdef RELAY_CROSS8
            const char *tag = "CROSS_LINK";
#else
            const char *tag = "DIP_LINK";
#endif
            printf("%s %d %d %.6f %.9f %.9f %llu %u\n", tag, round, offset, epoch, start, end,
                   (unsigned long long)stats.bytes, stats.drops);
            if (offset != 2000 && offset != 9000)
                continue;
        }
#endif
        printf("%s %d %s %d %.6f %.9f %.9f %llu %u\n", offset < 1000 ? "START_LINK" : "METER",
               round, dev, offset < 1000 ? offset : offset / 1000, epoch, start, end,
               (unsigned long long)stats.bytes, stats.drops);
    }
    close(fd);
}

// Request cumulative TCP ACK timestamps for four byte offsets on the WAN sender.
enum { MARKS = 4 };
static const unsigned ack_blocks[MARKS] = {1, 16, 64, 256};

// Observe each simulated download sender before and after the bulk upload restart.
static const unsigned trace_ms[] = {100, 125, 150, 175, 200, 225, 250, 500};
enum { TRACE_COUNT = sizeof(trace_ms) / sizeof(trace_ms[0]) };

struct start_sample {
    unsigned us, cwnd, threshold, rtt;
    unsigned long long sent, resent, acked;
};

struct ack_stats {
    struct start_sample startup[TRACE_COUNT];
#ifdef RELAY_GRO8
    struct { unsigned retrans, dsack, reorder; } order[TRACE_COUNT];
#endif
    int next_mark;
    long long writes[MARKS];
    unsigned count, peak;
    unsigned long long total, window_sum;
    unsigned window_peak;
    double startup_end;
    unsigned startup_count, startup_peak;
    unsigned long long startup_total;
    double epoch;
    unsigned growth_us, cwnd, mss;
    unsigned long long sent, resent;
};

static void send_mark(int fd, unsigned char *data, size_t size, long long *start)
{
    _Alignas(struct cmsghdr) unsigned char control[CMSG_SPACE(sizeof(uint32_t))] = {0};
    struct iovec iov = {.iov_base = data, .iov_len = size};
    struct msghdr msg = {.msg_iov = &iov, .msg_iovlen = 1,
                         .msg_control = control, .msg_controllen = sizeof(control)};
    struct cmsghdr *c = CMSG_FIRSTHDR(&msg);
    uint32_t request = SOF_TIMESTAMPING_TX_ACK;
    c->cmsg_level = SOL_SOCKET;
    c->cmsg_type = SO_TIMESTAMPING;
    c->cmsg_len = CMSG_LEN(sizeof(request));
    memcpy(CMSG_DATA(c), &request, sizeof(request));
    struct timespec ts;
    check(!clock_gettime(CLOCK_REALTIME, &ts), "timestamp clock");
    *start = ts.tv_sec * 1000000000LL + ts.tv_nsec;
    check(sendmsg(fd, &msg, MSG_EOR) == (ssize_t)size, "incomplete timestamped write");
}

static void report_marks(int fd, int round, int id, unsigned blocks, const struct ack_stats *stats)
{
    long long acks[MARKS] = {0};
    for (;;) {
        _Alignas(struct cmsghdr) unsigned char control[512];
        struct msghdr msg = {.msg_control = control, .msg_controllen = sizeof(control)};
        ssize_t n = recvmsg(fd, &msg, MSG_ERRQUEUE | MSG_DONTWAIT);
        if (n < 0 && errno == EAGAIN)
            break;
        check(n == 0 && !(msg.msg_flags & MSG_CTRUNC), "ACK timestamp queue");
        struct scm_timestamping stamp = {0};
        struct sock_extended_err err = {0};
        for (struct cmsghdr *c = CMSG_FIRSTHDR(&msg); c; c = CMSG_NXTHDR(&msg, c)) {
            if (c->cmsg_level == SOL_SOCKET && c->cmsg_type == SCM_TIMESTAMPING &&
                c->cmsg_len >= CMSG_LEN(sizeof(stamp)))
                memcpy(&stamp, CMSG_DATA(c), sizeof(stamp));
            if (((c->cmsg_level == IPPROTO_IP && c->cmsg_type == IP_RECVERR) ||
                 (c->cmsg_level == IPPROTO_IPV6 && c->cmsg_type == IPV6_RECVERR)) &&
                c->cmsg_len >= CMSG_LEN(sizeof(err)))
                memcpy(&err, CMSG_DATA(c), sizeof(err));
        }
        check(err.ee_origin == SO_EE_ORIGIN_TIMESTAMPING && err.ee_errno == ENOMSG &&
              err.ee_info == SCM_TSTAMP_ACK, "unexpected timestamp");
        int i = 0;
        while (i < MARKS && err.ee_data != ack_blocks[i] * 65536 - 1)
            i++;
        check(i < MARKS && stats->writes[i] && !acks[i], "unexpected TCP byte offset");
        acks[i] = stamp.ts[0].tv_sec * 1000000000LL + stamp.ts[0].tv_nsec;
        check(acks[i] >= stats->writes[i], "invalid ACK time");
    }
    for (int i = 0; i < MARKS; i++) {
        // A timed stream can finish before a mark. A missing requested timestamp is still fatal.
        if (blocks < ack_blocks[i]) {
            check(!stats->writes[i] && !acks[i], "timestamp beyond transfer");
            printf("ACK_SHORT %d %d %u %u\n", round, id, ack_blocks[i] * 65536, blocks);
            continue;
        }
        check(acks[i] > 0, "missing ACK time");
        printf("ACK_TIME %d %d %u %lld %lld\n", round, id, ack_blocks[i] * 65536,
               stats->writes[i] - stats->writes[0], acks[i] - stats->writes[0]);
    }
}

static void record_growth(struct ack_stats *stats, const struct tcp_info *info, double elapsed)
{
    stats->growth_us = (unsigned)(elapsed * 1e6);
    stats->cwnd = info->tcpi_snd_cwnd;
    stats->mss = info->tcpi_snd_mss;
    stats->sent = info->tcpi_bytes_sent;
    stats->resent = info->tcpi_bytes_retrans;
}

static const unsigned path_ms[] = {550, 600, 650, 700, 750, 800, 900, 1000, 1250, 1500, 2000, 3000, 5000, 9000};
enum { PATH_COUNT = sizeof(path_ms) / sizeof(path_ms[0]) };
#ifdef RELAY_DIP_TRACE
enum { DIP_COUNT = 47 };
#endif

struct path_sample {
    unsigned us, cwnd, window;
    unsigned long long resent, acked;
};

#ifdef RELAY_RECOVERY
// Reuse the startup observer and its 500 ms sample. Nothing is printed
// from the timed thread, including during loss recovery.
enum { RECOVERY_FIRST = 500, RECOVERY_STEP = 25, RECOVERY_LAST = 9900,
       RECOVERY_COUNT = 1 + (RECOVERY_LAST - RECOVERY_FIRST) / RECOVERY_STEP };
struct recovery_sample {
    unsigned us, cwnd, window, state;
    unsigned long long retrans, acked;
};

static struct recovery_sample recovery_point(double elapsed, const struct tcp_info *info, socklen_t len)
{
    check(len >= offsetof(struct tcp_info, tcpi_snd_wnd) + sizeof(info->tcpi_snd_wnd),
          "short recovery TCP_INFO");
    return (struct recovery_sample){(unsigned)(elapsed * 1e6), info->tcpi_snd_cwnd,
                                    info->tcpi_snd_wnd, info->tcpi_ca_state,
                                    info->tcpi_bytes_retrans, info->tcpi_bytes_acked};
}
#endif

struct growth_timer {
#ifdef RELAY_RECOVERY
    struct recovery_sample recovery[RECOVERY_COUNT];
#endif
    struct path_sample *path;
    int fd;
    double epoch;
    struct ack_stats *stats;
    int trace;
#ifdef RELAY_DIP_TRACE
    struct path_sample dip[DIP_COUNT];
#endif
};

// A blocking sender can take more than half a second between 4 MiB samples.
// For this suite, sample all streams on the same clock regardless of progress.
static void *timed_growth(void *arg)
{
    struct growth_timer *timer = arg;
    for (int i = timer->trace ? 0 : TRACE_COUNT - 1; i < TRACE_COUNT; i++) {
        struct tcp_info info = {0};
        socklen_t len = sizeof(info);
        double due = trace_ms[i] / 1000.0;
        wait_until(timer->epoch + due + 0.000001);
        check(now() >= timer->epoch + due, "early growth sample");
        check(!getsockopt(timer->fd, IPPROTO_TCP, TCP_INFO, &info, &len) &&
              len >= offsetof(struct tcp_info, tcpi_bytes_retrans) + sizeof(info.tcpi_bytes_retrans),
              "timed TCP_INFO");
        double elapsed = now() - timer->epoch;
        check(elapsed <= due + 0.025, "late growth sample");
        if (timer->trace) {
#ifdef RELAY_GRO8
            check(len >= offsetof(struct tcp_info, tcpi_reord_seen) + sizeof(info.tcpi_reord_seen),
                  "short sender reordering sample");
            timer->stats->order[i].retrans = info.tcpi_total_retrans;
            timer->stats->order[i].dsack = info.tcpi_dsack_dups;
            timer->stats->order[i].reorder = info.tcpi_reord_seen;
#endif
            timer->stats->startup[i] = (struct start_sample){
                (unsigned)(elapsed * 1e6), info.tcpi_snd_cwnd, info.tcpi_snd_ssthresh,
                info.tcpi_rtt, info.tcpi_bytes_sent, info.tcpi_bytes_retrans, info.tcpi_bytes_acked};
        }
        if (i == TRACE_COUNT - 1)
            record_growth(timer->stats, &info, elapsed);
#ifdef RELAY_RECOVERY
        if (i == TRACE_COUNT - 1)
            timer->recovery[0] = recovery_point(elapsed, &info, len);
#endif
    }
#ifdef RELAY_RECOVERY
    for (int i = 1; i < RECOVERY_COUNT; i++) {
        struct tcp_info info = {0};
        socklen_t len = sizeof(info);
        double due = (RECOVERY_FIRST + RECOVERY_STEP * i) / 1000.0;
        wait_until(timer->epoch + due + 0.000001);
        check(!getsockopt(timer->fd, IPPROTO_TCP, TCP_INFO, &info, &len), "recovery TCP_INFO");
        double elapsed = now() - timer->epoch;
        check(elapsed >= due && elapsed < due + 0.025, "recovery timer");
        timer->recovery[i] = recovery_point(elapsed, &info, len);
    }
#endif
#ifdef RELAY_DIP_TRACE
    for (int i = 0; i < DIP_COUNT; i++) {
        struct tcp_info info = {0};
        socklen_t len = sizeof(info);
        double due = (600 + 200 * i) / 1000.0;
        wait_until(timer->epoch + due + 0.000001);
        check(!getsockopt(timer->fd, IPPROTO_TCP, TCP_INFO, &info, &len) &&
              len >= offsetof(struct tcp_info, tcpi_snd_wnd) + sizeof(info.tcpi_snd_wnd),
              "dip TCP_INFO");
        double elapsed = now() - timer->epoch;
        check(elapsed >= due && elapsed <= due + 0.025, "dip timer");
        timer->dip[i] = (struct path_sample){(unsigned)(elapsed * 1e6), info.tcpi_snd_cwnd,
                                             info.tcpi_snd_wnd, info.tcpi_bytes_retrans, info.tcpi_bytes_acked};
    }
#endif
    for (int i = 0; timer->path && i < PATH_COUNT; i++) {
        struct tcp_info info = {0};
        socklen_t len = sizeof(info);
        double due = path_ms[i] / 1000.0;
        wait_until(timer->epoch + due + 0.000001);
        check(!getsockopt(timer->fd, IPPROTO_TCP, TCP_INFO, &info, &len) &&
              len >= offsetof(struct tcp_info, tcpi_snd_wnd) + sizeof(info.tcpi_snd_wnd),
              "path TCP_INFO");
        double elapsed = now() - timer->epoch;
        check(elapsed >= due && elapsed <= due + 0.025, "path timer");
        timer->path[i] = (struct path_sample){(unsigned)(elapsed * 1e6), info.tcpi_snd_cwnd,
                                              info.tcpi_snd_wnd, info.tcpi_bytes_retrans, info.tcpi_bytes_acked};
    }
    return NULL;
}

static void sample_rtt(int fd, struct ack_stats *stats)
{
    struct tcp_info info = {0};
    socklen_t len = sizeof(info);
    check(!getsockopt(fd, IPPROTO_TCP, TCP_INFO, &info, &len) &&
          len >= offsetof(struct tcp_info, tcpi_rtt) + sizeof(info.tcpi_rtt) && info.tcpi_rtt,
          "missing RTT");
    check(len >= offsetof(struct tcp_info, tcpi_snd_wnd) + sizeof(info.tcpi_snd_wnd),
          "missing send window");
    stats->window_sum += info.tcpi_snd_wnd;
    if (stats->window_peak < info.tcpi_snd_wnd)
        stats->window_peak = info.tcpi_snd_wnd;
    stats->count++;
    stats->total += info.tcpi_rtt;
    if (stats->peak < info.tcpi_rtt)
        stats->peak = info.tcpi_rtt;
    // Reuse the first 4 MiB sample at or after 500 ms. Record its actual time.
    if (stats->epoch && !stats->growth_us) {
        double elapsed = now() - stats->epoch;
        if (elapsed >= 0.5)
            record_growth(stats, &info, elapsed);
    }
    if (stats->startup_end && now() < stats->startup_end) {
        stats->startup_count++;
        stats->startup_total += info.tcpi_rtt;
        if (stats->startup_peak < info.tcpi_rtt)
            stats->startup_peak = info.tcpi_rtt;
    }
}

#ifdef RELAY_SHARE8
// Generate one 64 KiB record at a time on a separate clock. A blocked
// TCP write can delay consumption, but must not move the production window.
enum { paced_records = 5LL * 400000000 / (65536 * 8) };

struct producer {
    sem_t ready;
    double epoch, begin, end;
    int count;
};

static void *produce(void *arg)
{
    struct producer *p = arg;
    wait_until(p->epoch + 2);
    p->begin = now();
    const double interval = 65536.0 * 8 / 400000000;
    while (p->count < paced_records) {
        wait_until(p->epoch + 2 + (++p->count) * interval);
        check(!sem_post(&p->ready), "produce");
    }
    wait_until(p->epoch + 7);
    p->end = now();
    check(!sem_post(&p->ready), "resume");
    return NULL;
}
#endif

static void transfer(int fd, int sender, int id, int mib, double epoch, double duration,
                     unsigned *blocks, unsigned *sample, struct ack_stats *stats, unsigned *early,
                     unsigned *steady)
{
    unsigned char expected[65536], received[sizeof(expected)];
    for (size_t i = 0; i < sizeof(expected); i++)
        expected[i] = (i * 73 + (i >> 8) + id) & 255;
#ifdef RELAY_ACTIVE8
    const char *quiet = getenv("RELAY_QUIET8");
    int rest = stats && duration == 10 && quiet && id >= 8 && id < 8 + atoi(quiet);
#endif
#ifdef RELAY_SHARE8
    const char *paced = getenv("RELAY_PACED8");
    int slow = stats && duration == 10 && paced && id >= 8 && id < 8 + atoi(paced);
    int start_block = -1;
    struct producer source = {.epoch = epoch};
    pthread_t worker;
    if (slow) {
        check(!sem_init(&source.ready, 0, 0), "producer semaphore");
        check(!pthread_create(&worker, NULL, produce, &source), "producer clock");
    }
#endif
#ifdef RELAY_CAPACITY_PAUSE
    // Diagnostic boot only. Stop producing data on one IPv4 and one IPv6
    // download while the TCP observers and all other transfers keep running.
    int pause_pair = stats && duration == 10 && (id == 8 || id == 9);
#endif
    // A timed sender finishes its last record. Its peer drains through FIN.
    for (int block = 0; mib ? block < 16 * mib : !sender || now() < epoch + duration; block++) {
#ifdef RELAY_ACTIVE8
        if (rest && now() >= epoch + 2) {
            double begin = now();
            wait_until(epoch + 7);
            printf("ACTIVE_PAUSE %d %.6f %.9f %.9f %d\n", id, epoch, begin, now(), block);
            rest = 0;
        }
#endif
#ifdef RELAY_CAPACITY_PAUSE
        if (pause_pair && now() >= epoch + 2) {
            double begin = now();
            wait_until(epoch + 7);
            printf("PAUSE_PAIR %d %.6f %.9f %.9f %d\n", id, epoch, begin, now(), block);
            pause_pair = 0;
        }
#endif
#ifdef RELAY_SHARE8
        if (slow && now() >= epoch + 2) {
            if (start_block < 0)
                start_block = block;
            check(!sem_wait(&source.ready), "consume");
            if (block - start_block == paced_records) {
                check(!pthread_join(worker, NULL), "producer join");
                check(source.count == block - start_block, "paced records");
                check(!sem_destroy(&source.ready), "producer cleanup");
                printf("SHARE_PACE %d %.6f %.9f %.9f %d %d %.9f\n", id, epoch, source.begin,
                       source.end, start_block, source.count, now());
                slow = 0;
            }
        }
#endif
        memcpy(expected, &block, sizeof(block));
        size_t pos = 0;
        if (stats && stats->next_mark < MARKS && (unsigned)block + 1 == ack_blocks[stats->next_mark]) {
            send_mark(fd, expected, sizeof(expected), &stats->writes[stats->next_mark++]);
            pos = sizeof(expected);
        }
        while (pos < sizeof(expected)) {
            ssize_t n = sender ? write(fd, expected + pos, sizeof(expected) - pos)
                               : read(fd, received + pos, sizeof(expected) - pos);
            if (n < 0 && errno == EINTR)
                continue;
            if (!mib && !sender && n == 0 && pos == 0)
                return;
            check(n > 0, "transfer");
            pos += n;
        }
        if (!sender)
            check(memcmp(expected, received, sizeof(expected)) == 0, "data mismatch");
        (*blocks)++;
        // One smoothed RTT sample per 4 MiB, including the first record.
        if (stats && block % 64 == 0)
            sample_rtt(fd, stats);
        if (!mib && !sender) {
            double elapsed = now() - epoch;
            if (steady && elapsed >= STEADY_BEGIN && elapsed < STEADY_END)
                (*steady)++;
#ifdef RELAY_ACTIVE8
            if (steady && early && elapsed >= 2 && elapsed < 9)
                early[elapsed < 4 ? 2 : elapsed < 7 ? 3 : 4]++;
#endif
            if (early && elapsed < 1.0) {
                early[0] += elapsed < 0.5;
                early[1]++;
#ifdef RELAY_FAMILY_RX
                // Reserve 2..4 for ACTIVE_PHASE. Both receivers count complete
                // payloads against the common clock, without another syscall.
                for (int i = 0; i < 7; i++)
                    early[5+i] += elapsed < (100 + i*25) / 1000.0;
#endif
#ifdef RELAY_CLIENT_START
                // Count only complete, verified records using the common epoch.
                early[2] += elapsed < 0.100;
                early[3] += elapsed < 0.125;
                early[4] += elapsed < 0.150;
                early[5] += elapsed < 0.250;
#endif
            }
            // Use the same 1.63-second window near the end of either run.
            if (elapsed >= duration - 1.70 && elapsed < duration - 0.07)
                (*sample)++;
        }
    }
#ifdef RELAY_SHARE8
    check(!slow, "incomplete paced transfer");
#endif
}

/* Probe a separate loopback connection after all timed transfers. The
 * pinned v3 inet_diag ABI reports gains in units of 1/256. */
static void startup_gain(const char *cc, uint32_t expected)
{
    int listener = socket(AF_INET, SOCK_STREAM, 0);
    int sender = socket(AF_INET, SOCK_STREAM, 0);
    struct sockaddr_in addr = {.sin_family = AF_INET, .sin_addr.s_addr = htonl(INADDR_LOOPBACK)};
    socklen_t len = sizeof(addr);
    check(listener >= 0 && sender >= 0, "gain sockets");
    check(!bind(listener, (struct sockaddr *)&addr, len) && !listen(listener, 1) &&
          !getsockname(listener, (struct sockaddr *)&addr, &len), "gain listener");
    check(!setsockopt(sender, IPPROTO_TCP, TCP_CONGESTION, cc, strlen(cc)), "gain algorithm");
    check(!connect(sender, (struct sockaddr *)&addr, len), "gain connect");
    int peer = accept(listener, NULL, NULL);
    char byte;
    check(peer >= 0 && write(sender, "x", 1) == 1 && read(peer, &byte, 1) == 1 && byte == 'x',
          "gain transfer");
    struct tcp_info info;
    do {
        len = sizeof(info);
        check(!getsockopt(sender, IPPROTO_TCP, TCP_INFO, &info, &len), "gain ACK");
        if (info.tcpi_unacked)
            usleep(1000);
    } while (info.tcpi_unacked);
    uint32_t bbr[13] = {0};
    const unsigned char *bytes = (const unsigned char *)bbr;
    len = sizeof(bbr);
    check(!getsockopt(sender, IPPROTO_TCP, TCP_CC_INFO, bbr, &len) && len == sizeof(bbr) &&
          bytes[39] == 3 && bytes[37] == 1, "BBRv3 STARTUP");
    printf("BBR_GAIN %s %u %u\n", cc, bbr[3], bbr[4]);
    check(bbr[3] == expected && bbr[4] == 512, "BBRv3 startup gains");
    close(peer);
    close(sender);
    close(listener);
}

int main(int argc, char **argv)
{
#ifdef RELAY_CPUSET8
    if (argc > 3 && !strcmp(argv[1], "cpuset8"))
        start_relay(argv + 2);
#endif
    if (argc == 2 && !strcmp(argv[1], "epoch")) {
        printf("%.6f\n", now() + 1.25);
        return 0;
    }
    alarm(30);
    if (argc == 3 && !strcmp(argv[1], "delay-start")) {
        double epoch = strtod(argv[2], NULL);
        check(epoch > 0, "delay epoch");
        wait_until(epoch + 2.1);
        printf("%.9f\n", now());
        return 0;
    }
    if (argc == 2 && !strcmp(argv[1], "delay-end")) {
        printf("%.9f\n", now());
        return 0;
    }
    if (argc == 2 && !strcmp(argv[1], "gains")) {
        startup_gain("bbr", 710);
        startup_gain("bbr_g200", 512);
        startup_gain("bbr_g150", 384);
        return 0;
    }
    if (argc == 6 && !strcmp(argv[1], "cpu")) {
        check(!strcmp(argv[5], "timed10") || !strcmp(argv[5], "timed"), "CPU duration");
        relay_cpu(atoi(argv[2]), atoi(argv[3]), strtod(argv[4], NULL), !strcmp(argv[5], "timed10"));
        return 0;
    }
    if (argc == 5 && !strcmp(argv[1], "hystart")) {
        check(!strcmp(argv[2], "trace") || !strcmp(argv[2], "end"), "HyStart phase");
        hystart(atoi(argv[3]), strtod(argv[4], NULL), !strcmp(argv[2], "end"));
        return 0;
    }
    if (argc == 5 && !strcmp(argv[1], "meter")) {
        meter(argv[2], atoi(argv[3]), strtod(argv[4], NULL));
        return 0;
    }
    check(argc == 8, "usage: probe server|client id round MiB|timed|timed10 up|down|both epoch cubic|bbr");
    int server = !strcmp(argv[1], "server");
    check(!strcmp(argv[7], "cubic") || (server && !strcmp(argv[7], "bbr")), "invalid endpoint CC");
    int id = atoi(argv[2]), round = atoi(argv[3]), mib = atoi(argv[4]);
    double epoch = strtod(argv[6], NULL);
    double duration = !strcmp(argv[4], "timed10") ? 10 : !strcmp(argv[4], "timed") ? 2.25 : 0;
    check((mib > 0 && epoch == 0) || (duration > 0 && epoch > 0), "duration");
    int down = !strcmp(argv[5], "down") || (!strcmp(argv[5], "both") && id >= 8);
    int sender = server == down;
    int af = id % 2 ? AF_INET6 : AF_INET;
    const char *addr = id % 2 ? "2001:db8:3::2" : "192.0.2.2";
    int port = 5100 + round * 16 + id;
    struct sockaddr_in v4 = {.sin_family = AF_INET, .sin_port = htons(port)};
    struct sockaddr_in6 v6 = {.sin6_family = AF_INET6, .sin6_port = htons(port)};
    struct sockaddr *sa = af == AF_INET ? (void *)&v4 : (void *)&v6;
    socklen_t len = af == AF_INET ? sizeof(v4) : sizeof(v6);
    check(inet_pton(af, addr, af == AF_INET ? (void *)&v4.sin_addr :
                      (void *)&v6.sin6_addr) == 1, "address");
    int fd = socket(af, SOCK_STREAM, 0);
    check(fd >= 0, "socket");
    double start = now();
    double accepted = 0;
    if (server) {
        check(!bind(fd, sa, len) && !listen(fd, 1), "listen");
        int conn = accept(fd, sa, &len);
        check(conn >= 0, "accept");
        accepted = now();
        close(fd);
        fd = conn;
        char src[INET6_ADDRSTRLEN];
        check(inet_ntop(af, af == AF_INET ? (void *)&v4.sin_addr : (void *)&v6.sin6_addr,
                        src, sizeof(src)) != NULL, "address of relay");
        check(!strcmp(src, id % 2 ? "2001:db8:1::1" : "192.0.2.1"), "relay not used");
    } else {
        if (!mib) {
            wait_until(epoch);
            start = now();
            check(start < epoch + 0.05, "late client");
        }
        check(!connect(fd, sa, len), "connect");
    }
    unsigned blocks = 0, sample = 0;
    const char *stamp = getenv("RELAY_STAMP");
    if (stamp) {
        struct tcp_info options = {0};
        len = sizeof(options);
        check(!getsockopt(fd, IPPROTO_TCP, TCP_INFO, &options, &len) &&
              len >= offsetof(struct tcp_info, tcpi_advmss) + sizeof(options.tcpi_advmss),
              "timestamp TCP_INFO");
        unsigned mask = TCPI_OPT_TIMESTAMPS | TCPI_OPT_SACK | TCPI_OPT_WSCALE;
        unsigned want = TCPI_OPT_SACK | TCPI_OPT_WSCALE;
        if (!strcmp(stamp, "1"))
            want |= TCPI_OPT_TIMESTAMPS;
        else
            check(!strcmp(stamp, "0"), "timestamp mode");
        check((options.tcpi_options & mask) == want, "unexpected TCP options");
        printf("STAMP_PEER %d %d %s %u %u %u\n", round, id, server ? "server" : "client",
               options.tcpi_options, options.tcpi_snd_mss, options.tcpi_advmss);
    }
    struct ack_stats acks = {0};
    int monitor = server && sender && getenv("RELAY_ACK_SAMPLE");
    int syn_window = monitor && !mib && getenv("RELAY_SYN_WINDOW");
    if (syn_window) {
        struct tcp_info first = {0};
        len = sizeof(first);
        check(!getsockopt(fd, IPPROTO_TCP, TCP_INFO, &first, &len) &&
              len >= offsetof(struct tcp_info, tcpi_snd_wnd) + sizeof(first.tcpi_snd_wnd) &&
              first.tcpi_snd_wnd && !first.tcpi_bytes_sent, "pre-write send window");
        printf("SYN_WND %d %d %u %u %u\n", round, id, first.tcpi_snd_wnd,
               first.tcpi_snd_mss, first.tcpi_snd_wscale);
    }
    int timing = monitor && !mib && getenv("RELAY_ACK_TIMING");
    acks.next_mark = timing ? 0 : MARKS;
    if (timing) {
        // SOF_TIMESTAMPING_OPT_ID_TCP (bit 16) is newer than the build host's UAPI.
        int flags = SOF_TIMESTAMPING_SOFTWARE | SOF_TIMESTAMPING_OPT_ID |
                    SOF_TIMESTAMPING_OPT_TSONLY | (1U << 16);
        check(!setsockopt(fd, SOL_SOCKET, SO_TIMESTAMPING, &flags, sizeof(flags)), "TCP timestamping");
    }
    int growth = monitor && getenv("RELAY_GROWTH");
    int single_trace = server && sender && duration == 10 && getenv("RELAY_SINGLE") && getenv("RELAY_SINGLE_TRACE");
    int fixed_growth = single_trace || (growth && !mib && getenv("RELAY_TIMED_GROWTH"));
    struct growth_timer timer = {.fd = fd, .epoch = epoch, .stats = &acks,
                                  .trace = single_trace || (fixed_growth && getenv("RELAY_SPREAD"))};
    struct path_sample path[PATH_COUNT];
    if (single_trace && getenv("RELAY_BDP"))
        timer.path = path;
    pthread_t observer;
    if (fixed_growth)
        check(!pthread_create(&observer, NULL, timed_growth, &timer), "start growth timer");
    else if (growth && !mib)
        acks.epoch = epoch;
    int start_rtt = monitor && getenv("RELAY_START_RTT");
    if (start_rtt && !mib)
        acks.startup_end = epoch + 1.0;
#if defined(RELAY_FAMILY_RX)
    unsigned early[12] = {0};
#elif defined(RELAY_CLIENT_START) || defined(RELAY_ACTIVE8)
    unsigned early[6] = {0};
#else
    unsigned early[2] = {0};
#endif
    int startup = !mib && !sender && getenv("RELAY_EARLY");
    unsigned steady = 0;
    int single = duration == 10 && getenv("RELAY_SINGLE");
    int metered = duration == 10 && !sender && (single || getenv("RELAY_STEADY"));
    transfer(fd, sender, id, mib, epoch, duration, &blocks, &sample, monitor ? &acks : NULL,
             startup ? early : NULL, metered ? &steady : NULL);
    double end = now();
    if (fixed_growth)
        check(!pthread_join(observer, NULL), "join growth timer");
    check(blocks > 0, "empty transfer");
    check(!shutdown(fd, SHUT_WR), "shutdown");
    char eof;
    check(read(fd, &eof, 1) == 0, "unexpected data after payload");
    char cc[32] = {0};
    len = sizeof(cc);
    check(!getsockopt(fd, IPPROTO_TCP, TCP_CONGESTION, cc, &len) && !strcmp(cc, argv[7]),
          "unexpected endpoint congestion control");
    if (server && sender) {
        struct tcp_info info = {0};
        len = sizeof(info);
        check(!getsockopt(fd, IPPROTO_TCP, TCP_INFO, &info, &len) &&
              len >= offsetof(struct tcp_info, tcpi_snd_wnd) + sizeof(info.tcpi_snd_wnd),
              "short TCP_INFO");
        printf("DOWNLOAD_INFO %d %d %llu %llu %llu %llu %u %u\n", round, id,
               (unsigned long long)info.tcpi_bytes_sent, (unsigned long long)info.tcpi_bytes_retrans,
               (unsigned long long)info.tcpi_busy_time, (unsigned long long)info.tcpi_rwnd_limited,
               info.tcpi_total_retrans, info.tcpi_snd_wnd);
        if (single_trace) {
            printf("SINGLE_START %d %d", round, id);
            for (int i = 0; i < TRACE_COUNT; i++) {
                const struct start_sample *s = &acks.startup[i];
                printf(" %u:%u:%u:%u:%llu:%llu:%llu", trace_ms[i], s->us, s->cwnd, s->rtt,
                       s->sent, s->resent, s->acked);
            }
            putchar('\n');
        }
#ifdef RELAY_DIP_TRACE
        if (fixed_growth) {
            for (int i = 0; i < DIP_COUNT; i++) {
                const struct path_sample *s = &timer.dip[i];
                printf("DIP_TCP %d %d %d %u %u %u %llu %llu\n", round, id, 600 + 200 * i,
                       s->us, s->cwnd, s->window, s->resent, s->acked);
            }
        }
#endif
        if (timer.path) {
            printf("SINGLE_PATH %d %d", round, id);
            for (int i = 0; i < PATH_COUNT; i++) {
                const struct path_sample *s = &path[i];
                printf(" %u:%u:%u:%u:%llu:%llu", path_ms[i], s->us, s->cwnd, s->window,
                       s->resent, s->acked);
            }
            putchar('\n');
        }
        if (single) {
            int sndbuf = 0;
            len = sizeof(sndbuf);
            check(!getsockopt(fd, SOL_SOCKET, SO_SNDBUF, &sndbuf, &len) && len == sizeof(sndbuf),
                  "read sender buffer");
            printf("SINGLE_INFO %d %d %d %llu %u %u %u\n", round, id, sndbuf,
                   (unsigned long long)info.tcpi_sndbuf_limited, info.tcpi_snd_mss,
                   info.tcpi_snd_cwnd, info.tcpi_rtt);
        }
        if (monitor) {
            check(info.tcpi_data_segs_in == 0 && info.tcpi_segs_in > 0, "reverse data on download");
            printf("ACK_SAMPLE %d %d %u %u %llu %u\n", round, id, info.tcpi_segs_in,
                   acks.count, acks.total, acks.peak);
            if (timing)
                report_marks(fd, round, id, blocks, &acks);
            if (timer.trace) {
                for (int i = 0; i < TRACE_COUNT; i++) {
                    const struct start_sample *s = &acks.startup[i];
                    printf("STARTFLOW %d %d %u %u %u %u %u %llu %llu %llu\n",
                           round, id, trace_ms[i], s->us, s->cwnd, s->threshold,
                           s->rtt, s->sent, s->resent, s->acked);
#ifdef RELAY_GRO8
                    printf("GRO_FLOW %d %d %u %u %u %u %u\n", round, id, trace_ms[i], s->us,
                           acks.order[i].retrans, acks.order[i].dsack, acks.order[i].reorder);
#endif
                }
            }
#ifdef RELAY_RECOVERY
            if (fixed_growth) {
                for (int i = 0; i < RECOVERY_COUNT; i++) {
                    const struct recovery_sample *s = &timer.recovery[i];
                    printf("RECOVERY %d %d %d %u %u %u %u %llu %llu\n", round, id,
                           RECOVERY_FIRST + RECOVERY_STEP * i, s->us, s->cwnd,
                           s->window, s->state, s->retrans, s->acked);
                }
            }
#endif
            if (growth)
                printf("GROWTH %d %d %u %u %u %llu %llu\n", round, id, acks.growth_us,
                       acks.cwnd, acks.mss, acks.sent, acks.resent);
            if (start_rtt)
                printf("START_RTT %d %d %u %llu %u\n", round, id, acks.startup_count,
                       acks.startup_total, acks.startup_peak);
            if (getenv("RELAY_WINDOW_SAMPLE"))
                printf("WINDOW_SAMPLE %d %d %u %llu %u\n", round, id, acks.count,
                       acks.window_sum, acks.window_peak);
        }
    }
    printf("ENDPOINT_CC %d %d %s %s\n", round, id, server ? "server" : "client", cc);
    if (server)
        printf("ACCEPT %d %d %.6f\n", round, id, accepted);
    printf("FLOW %d %d %s %s %.6f %.6f\n", round, id, server ? "server" : "client",
           down ? "down" : "up", start, end);
    if (!mib)
        printf("WINDOW %d %d %s %.6f %u %u\n", round, id, server ? "server" : "client",
               epoch, blocks, sample);
    if (startup)
        printf("EARLY %d %d %s %u %u\n", round, id, server ? "server" : "client", early[0], early[1]);
#ifdef RELAY_FAMILY_RX
    if (startup)
        printf("FAMILY_RX %d %d %s %u %u %u %u %u %u %u\n", round, id, server ? "server" : "client",
               early[5], early[6], early[7], early[8], early[9], early[10], early[11]);
#endif
#ifdef RELAY_ACTIVE8
    if (startup && metered && down && !server)
        printf("ACTIVE_PHASE %d %d %u %u %u\n", round, id, early[2], early[3], early[4]);
#endif
#ifdef RELAY_CLIENT_START
    if (startup && down && !server)
        printf("CLIENT_RX %d %d %u %u %u %u\n", round, id, early[2], early[3], early[4], early[5]);
#endif
    if (metered)
        printf("%s %d %d %s %u\n", single ? "SINGLE_RX" : "STEADY",
               round, id, server ? "server" : "client", steady);
    return close(fd) != 0;
}
