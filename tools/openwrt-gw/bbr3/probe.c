/* The TCP_CC_INFO payload must come from the connected socket, not sysctl. */
#include <arpa/inet.h>
#include <errno.h>
#include <netinet/tcp.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>

static void check(int ok, const char *what)
{
	if (!ok) {
		fprintf(stderr, "FAIL %s (%s)\n", what, strerror(errno));
		exit(1);
	}
}

/* Generate independent, deterministic test data in both directions. */
static void transfer(int fd, int sender, unsigned seed)
{
	unsigned char want[32768], got[sizeof(want)];
	for (size_t i = 0; i < sizeof(want); i++)
		want[i] = (i * 73 + (i >> 8) + seed) & 255;
	for (unsigned i = 0; i < 1024; i++) {
		memcpy(want, &i, sizeof(i));
		for (size_t pos = 0; pos < sizeof(want); ) {
			ssize_t n = sender ? write(fd, want + pos, sizeof(want) - pos)
			                   : read(fd, got + pos, sizeof(got) - pos);
			if (n < 0 && errno == EINTR)
				continue;
			check(n > 0, "transfer");
			pos += n;
		}
		if (!sender)
			check(memcmp(want, got, sizeof(got)) == 0, "content mismatch");
	}
}

int main(int argc, char **argv)
{
	check(argc == 3, "usage: probe listen|connect address");
	alarm(25);
	int server = !strcmp(argv[1], "listen");
	check(server || !strcmp(argv[1], "connect"), "mode");
	int af = strchr(argv[2], ':') ? AF_INET6 : AF_INET;
	struct sockaddr_in v4 = { .sin_family = AF_INET, .sin_port = htons(5040) };
	struct sockaddr_in6 v6 = { .sin6_family = AF_INET6, .sin6_port = htons(5040) };
	struct sockaddr *sa = af == AF_INET ? (void *)&v4 : (void *)&v6;
	socklen_t sz = af == AF_INET ? sizeof(v4) : sizeof(v6);
	check(inet_pton(af, argv[2], af == AF_INET ? (void *)&v4.sin_addr :
	                                          (void *)&v6.sin6_addr) == 1, "address");
	int fd = socket(af, SOCK_STREAM, 0);
	check(fd >= 0, "socket");
	if (server) {
		check(bind(fd, sa, sz) == 0 && listen(fd, 1) == 0, "listen");
		int client = accept(fd, NULL, NULL);
		check(client >= 0, "accept");
		close(fd);
		fd = client;
	} else {
		check(connect(fd, sa, sz) == 0, "connect");
	}
	transfer(fd, !server, 31);
	transfer(fd, server, 211);
	char cc[32] = {0};
	socklen_t len = sizeof(cc);
	check(getsockopt(fd, IPPROTO_TCP, TCP_CONGESTION, cc, &len) == 0 &&
	      !strcmp(cc, "bbr"), "TCP_CONGESTION");
	unsigned char info[256] = {0};
	len = sizeof(info);
	/* Google v3 inet_diag.h: 9 u32 fields and 3 u8 fields precede bbr_version. */
	check(getsockopt(fd, IPPROTO_TCP, TCP_CC_INFO, info, &len) == 0 &&
	      len >= 40 && info[39] == 3, "BBR version");
	check(shutdown(fd, SHUT_WR) == 0, "shutdown");
	char eof;
	check(read(fd, &eof, 1) == 0, "expected FIN");
	printf("verified %s %s BBRv%u 32MiB each way\n", argv[1], argv[2], info[39]);
	return close(fd) != 0;
}
