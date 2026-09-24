#pragma once
/*
 * Optional second TCP sink for the local AP portal (VIGI_TAP_PORT).
 * Never blocks or fails the Vigibot :8043 stream.
 */
#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <netinet/tcp.h>
#include <sys/select.h>
#include <sys/socket.h>
#include <unistd.h>

#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <cstring>

extern "C" {
#include <x264.h>
}

static int g_vigi_tap_fd = -1;
static int g_vigi_tap_port = 0;

static inline void vigi_tap_init() {
  const char *e = std::getenv("VIGI_TAP_PORT");
  if (e && *e)
    g_vigi_tap_port = std::atoi(e);
  if (g_vigi_tap_port > 0)
    std::fprintf(stderr, "vigi tap optional :%d\n", g_vigi_tap_port);
}

static inline void vigi_tap_close() {
  if (g_vigi_tap_fd >= 0) {
    close(g_vigi_tap_fd);
    g_vigi_tap_fd = -1;
  }
}

static inline void vigi_tap_try_connect() {
  if (g_vigi_tap_port <= 0 || g_vigi_tap_fd >= 0)
    return;
  static auto last =
      std::chrono::steady_clock::now() - std::chrono::seconds(3);
  auto now = std::chrono::steady_clock::now();
  if (now - last < std::chrono::seconds(2))
    return;
  last = now;

  int fd = socket(AF_INET, SOCK_STREAM, 0);
  if (fd < 0)
    return;
  int one = 1;
  setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof(one));
  int snd = 256 * 1024;
  setsockopt(fd, SOL_SOCKET, SO_SNDBUF, &snd, sizeof(snd));
  int flags = fcntl(fd, F_GETFL, 0);
  if (flags >= 0)
    fcntl(fd, F_SETFL, flags | O_NONBLOCK);

  sockaddr_in a{};
  a.sin_family = AF_INET;
  a.sin_port = htons(static_cast<uint16_t>(g_vigi_tap_port));
  inet_pton(AF_INET, "127.0.0.1", &a.sin_addr);
  int rc = connect(fd, reinterpret_cast<sockaddr *>(&a), sizeof(a));
  if (rc != 0 && errno != EINPROGRESS) {
    close(fd);
    return;
  }
  fd_set w;
  FD_ZERO(&w);
  FD_SET(fd, &w);
  timeval tv{};
  tv.tv_usec = 80000;
  if (rc != 0 && select(fd + 1, nullptr, &w, nullptr, &tv) <= 0) {
    close(fd);
    return;
  }
  int err = 0;
  socklen_t el = sizeof(err);
  if (getsockopt(fd, SOL_SOCKET, SO_ERROR, &err, &el) != 0 || err != 0) {
    close(fd);
    return;
  }
  g_vigi_tap_fd = fd;
  std::fprintf(stderr, "vigi tap connected :%d\n", g_vigi_tap_port);
}

static inline void vigi_tap_send(const void *p, size_t n) {
  if (g_vigi_tap_fd < 0)
    return;
  auto *b = static_cast<const uint8_t *>(p);
  while (n) {
    ssize_t w = ::send(g_vigi_tap_fd, b, n, MSG_NOSIGNAL);
    if (w < 0) {
      if (errno == EINTR)
        continue;
      if (errno == EAGAIN || errno == EWOULDBLOCK)
        return;
      vigi_tap_close();
      return;
    }
    if (w == 0) {
      vigi_tap_close();
      return;
    }
    b += static_cast<size_t>(w);
    n -= static_cast<size_t>(w);
  }
}

static inline void vigi_tap_nal(const x264_nal_t &nal) {
  vigi_tap_try_connect();
  if (g_vigi_tap_fd < 0)
    return;
  static const uint8_t sc4[4] = {0, 0, 0, 1};
  const uint8_t *p = nal.p_payload;
  int n = nal.i_payload;
  if (n >= 4 && p[0] == 0 && p[1] == 0 && p[2] == 0 && p[3] == 1) {
    p += 4;
    n -= 4;
  } else if (n >= 3 && p[0] == 0 && p[1] == 0 && p[2] == 1) {
    p += 3;
    n -= 3;
  }
  if (n <= 0)
    return;
  vigi_tap_send(sc4, 4);
  vigi_tap_send(p, static_cast<size_t>(n));
}
