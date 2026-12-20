// Loopback HTTP/1.1 client for kernel-autofdo.sh. Run until SIGINT or SIGTERM.
#define _GNU_SOURCE
#include <arpa/inet.h>
#include <errno.h>
#include <netinet/tcp.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/epoll.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>

struct connection {
	int fd;
	size_t len;
	char buf[2 << 20];
};

static volatile sig_atomic_t stop;
static char request[256];
static size_t request_len;

static void on_signal(int sig)
{
	(void)sig;
	stop = 1;
}

static void send_request(struct connection *c)
{
	if (send(c->fd, request, request_len, MSG_NOSIGNAL) != (ssize_t)request_len) {
		fprintf(stderr, "Failed to send HTTP request\n");
		exit(1);
	}
}

static void dial(int ep, struct connection *c, const struct sockaddr_in *addr)
{
	struct epoll_event event = { .events = EPOLLIN, .data.ptr = c };
	int one = 1;

	c->fd = socket(AF_INET, SOCK_STREAM, 0);
	if (c->fd < 0 ||
	    setsockopt(c->fd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof(one)) ||
	    connect(c->fd, (const struct sockaddr *)addr, sizeof(*addr)) ||
	    epoll_ctl(ep, EPOLL_CTL_ADD, c->fd, &event)) {
		perror("Opening loopback connection");
		exit(1);
	}
	send_request(c);
}

// Only one request is outstanding. Both nginx locations serve fixed-length files.
static int complete(const struct connection *c)
{
	const char *end = memmem(c->buf, c->len, "\r\n\r\n", 4);
	if (!end)
		return 0;

	size_t headers = end - c->buf + 4;
	const char key[] = "\r\nContent-Length: ";
	const char *field = memmem(c->buf, headers, key, sizeof(key) - 1);
	if (!field || memcmp(c->buf, "HTTP/1.1 200 ", 13)) {
		fprintf(stderr, "Unexpected nginx response\n");
		exit(1);
	}
	size_t body = strtoul(field + sizeof(key) - 1, NULL, 10);
	return c->len - headers >= body;
}

int main(int argc, char **argv)
{
	if ((argc != 4 && argc != 5) || (argc == 5 && strcmp(argv[4], "close"))) {
		fprintf(stderr, "Usage: hload PORT PATH CONNS [close]\n");
		return 2;
	}
	long port = strtol(argv[1], NULL, 10);
	long count = strtol(argv[3], NULL, 10);
	int use_close = argc == 5;
	int len = snprintf(request, sizeof(request),
			   "GET %s HTTP/1.1\r\nHost: localhost\r\nConnection: %s\r\n\r\n",
			   argv[2], use_close ? "close" : "keep-alive");
	if (port < 1 || port > 65535 || count < 1 || count > 256 ||
	    len < 0 || (size_t)len >= sizeof(request))
		return 2;
	request_len = len;

	struct sockaddr_in addr = {
		.sin_family = AF_INET,
		.sin_port = htons(port),
		.sin_addr.s_addr = htonl(INADDR_LOOPBACK),
	};
	struct connection *conns = calloc(count, sizeof(*conns));
	struct epoll_event events[256];
	int ep = epoll_create1(0);
	if (!conns || ep < 0) {
		perror("Setting up HTTP client");
		return 1;
	}

	signal(SIGINT, on_signal);
	signal(SIGTERM, on_signal);
	struct timespec start, end;
	long requests = 0;
	clock_gettime(CLOCK_MONOTONIC, &start);
	for (int i = 0; i < count; i++)
		dial(ep, &conns[i], &addr);

	while (!stop) {
		int n = epoll_wait(ep, events, 256, 1000);
		if (n < 0 && errno != EINTR) {
			perror("epoll_wait");
			return 1;
		}
		for (int i = 0; i < n && !stop; i++) {
			struct connection *c = events[i].data.ptr;
			ssize_t r = read(c->fd, c->buf + c->len, sizeof(c->buf) - c->len);
			if (r == 0 && !c->len && use_close) {
				// Wait for nginx to close its end before reconnecting.
				epoll_ctl(ep, EPOLL_CTL_DEL, c->fd, NULL);
				close(c->fd);
				dial(ep, c, &addr);
				continue;
			}
			if (r <= 0) {
				fprintf(stderr, "Lost connection to nginx\n");
				return 1;
			}
			c->len += r;
			if (complete(c)) {
				requests++;
				c->len = 0;
				if (!use_close)
					send_request(c);
			}
		}
	}

	clock_gettime(CLOCK_MONOTONIC, &end);
	double seconds = end.tv_sec - start.tv_sec + (end.tv_nsec - start.tv_nsec) / 1e9;
	printf("   %s%s: %.0f req/s\n", argv[2], use_close ? " (close)" : "", requests / seconds);
	return requests == 0;
}
