/*
 * Vigibot source 3 — hobot_stereonet visual -> libx264 -> :8043 + TAP
 *   Subscribes /StereoNetNode/compare_stereonet_visual (BGR)
 */
#include <algorithm>
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <functional>
#include <memory>
#include <stdexcept>
#include <string>
#include <vector>

#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <netinet/tcp.h>
#include <sys/socket.h>
#include <unistd.h>

#include <opencv2/core.hpp>
#include <opencv2/imgproc.hpp>

#include <rclcpp/rclcpp.hpp>
#include <sensor_msgs/msg/image.hpp>

extern "C" {
#include <x264.h>
}

#define VIGI_USE_OPENCV 1
#include "vigi_rotate.h"
#include "vigi_tap.h"

static const char *kTopic = "/StereoNetNode/stereonet_visual";

static int connect_8043(int port) {
  sockaddr_in a{};
  a.sin_family = AF_INET;
  a.sin_port = htons(static_cast<uint16_t>(port));
  inet_pton(AF_INET, "127.0.0.1", &a.sin_addr);
  int fd = socket(AF_INET, SOCK_STREAM, 0);
  if (fd < 0)
    return -1;
  int one = 1;
  setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof(one));
  int snd = 256 * 1024;
  setsockopt(fd, SOL_SOCKET, SO_SNDBUF, &snd, sizeof(snd));
  if (connect(fd, reinterpret_cast<sockaddr *>(&a), sizeof(a)) != 0) {
    close(fd);
    return -1;
  }
  int flags = fcntl(fd, F_GETFL, 0);
  if (flags >= 0)
    fcntl(fd, F_SETFL, flags | O_NONBLOCK);
  return fd;
}

static bool send_all(int fd, const void *p, size_t n) {
  auto *b = static_cast<const uint8_t *>(p);
  while (n) {
    ssize_t w = ::send(fd, b, n, MSG_NOSIGNAL);
    if (w < 0) {
      if (errno == EINTR)
        continue;
      return false;
    }
    if (w == 0)
      return false;
    b += static_cast<size_t>(w);
    n -= static_cast<size_t>(w);
  }
  return true;
}

static bool send_nal_annexb4(int fd, const x264_nal_t &nal) {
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
    return true;
  if (!send_all(fd, sc4, 4))
    return false;
  return send_all(fd, p, static_cast<size_t>(n));
}

struct X264Enc {
  x264_t *h = nullptr;
  x264_param_t param{};
  x264_picture_t pic{};
  x264_picture_t pic_out{};
  int W = 0;
  int H = 0;

  bool open(int width, int height, int fps, int bitrate_bps) {
    W = width;
    H = height;
    if (x264_param_default_preset(&param, "veryfast", "zerolatency") < 0)
      return false;
    param.i_csp = X264_CSP_NV12;
    param.i_width = W;
    param.i_height = H;
    param.i_fps_num = fps;
    param.i_fps_den = 1;
    param.i_keyint_max = fps;
    param.i_keyint_min = fps;
    param.b_repeat_headers = 1;
    param.b_annexb = 1;
    param.i_bframe = 0;
    param.b_cabac = 0;
    param.rc.i_rc_method = X264_RC_ABR;
    param.rc.i_bitrate = std::max(bitrate_bps / 1000, 100);
    param.rc.i_vbv_max_bitrate = param.rc.i_bitrate;
    param.rc.i_vbv_buffer_size = std::max(param.rc.i_bitrate / 2, 50);
    param.rc.i_qp_min = 10;
    param.rc.i_qp_max = 40;
    param.i_threads = 1;
    param.b_sliced_threads = 0;
    param.i_sync_lookahead = 0;
    param.rc.i_lookahead = 0;
    param.b_vfr_input = 0;
    param.i_scenecut_threshold = 0;
    if (x264_param_apply_profile(&param, "baseline") < 0)
      return false;
    param.i_level_idc = 31;
    h = x264_encoder_open(&param);
    if (!h)
      return false;
    if (x264_picture_alloc(&pic, param.i_csp, param.i_width, param.i_height) <
        0) {
      x264_encoder_close(h);
      h = nullptr;
      return false;
    }
    return true;
  }

  void close() {
    if (h) {
      x264_picture_clean(&pic);
      x264_encoder_close(h);
      h = nullptr;
    }
  }

  int encode_nv12(const uint8_t *nv12, int64_t pts, int sock, bool force_key) {
    const int y_size = W * H;
    std::memcpy(pic.img.plane[0], nv12, static_cast<size_t>(y_size));
    std::memcpy(pic.img.plane[1], nv12 + y_size,
                static_cast<size_t>(y_size / 2));
    pic.i_pts = pts;
    pic.i_type = force_key ? X264_TYPE_IDR : X264_TYPE_AUTO;
    x264_nal_t *nals = nullptr;
    int nal_count = 0;
    int frame_size =
        x264_encoder_encode(h, &nals, &nal_count, &pic, &pic_out);
    if (frame_size < 0)
      return -1;
    if (frame_size == 0)
      return 0;
    for (int i = 0; i < nal_count; ++i) {
      if (!send_nal_annexb4(sock, nals[i])) {
        if (errno == EAGAIN || errno == EWOULDBLOCK)
          return -2;
        return -1;
      }
      vigi_tap_nal(nals[i]);
    }
    return frame_size;
  }
};

static void bgr_to_nv12(const cv::Mat &bgr, uint8_t *nv12) {
  cv::Mat yuv;
  cv::cvtColor(bgr, yuv, cv::COLOR_BGR2YUV_I420);
  const int w = bgr.cols;
  const int h = bgr.rows;
  const int y_size = w * h;
  std::memcpy(nv12, yuv.data, static_cast<size_t>(y_size));
  const uint8_t *u = yuv.data + y_size;
  const uint8_t *v = u + y_size / 4;
  uint8_t *uv = nv12 + y_size;
  for (int i = 0; i < y_size / 4; ++i) {
    uv[2 * i] = u[i];
    uv[2 * i + 1] = v[i];
  }
}

class StereoEncNode : public rclcpp::Node {
public:
  StereoEncNode(int W, int H, int fps, int br, int port, int rotate)
      : Node("vigi_stereo_enc"), W_(W), H_(H), port_(port), rotate_(rotate) {
    if (!enc_.open(W, H, fps, br))
      throw std::runtime_error("libx264 open failed");
    nv12_.assign(static_cast<size_t>(W) * static_cast<size_t>(H) * 3 / 2, 0);
    sub_ = create_subscription<sensor_msgs::msg::Image>(
        kTopic, rclcpp::SensorDataQoS().keep_last(1),
        std::bind(&StereoEncNode::on_img, this, std::placeholders::_1));
    std::fprintf(stderr,
                 "vigi-encode-stereo: C++ DStereo %dx%d@%d br=%d rot=%d :%d\n",
                 W, H, fps, br, rotate_, port);
  }

  ~StereoEncNode() override {
    enc_.close();
    if (sock_ >= 0)
      close(sock_);
  }

private:
  void ensure_sock() {
    if (sock_ >= 0)
      return;
    sock_ = connect_8043(port_);
    if (sock_ >= 0) {
      std::fprintf(stderr, "connected tcp://127.0.0.1:%d\n", port_);
      need_key_ = true;
    }
  }

  void on_img(const sensor_msgs::msg::Image::SharedPtr msg) {
    if (busy_)
      return;
    busy_ = true;
    ensure_sock();
    if (sock_ < 0) {
      busy_ = false;
      return;
    }

    const std::string enc = msg->encoding;
    cv::Mat bgr;
    if (enc == "bgr8" || enc == "rgb8" || enc == "8UC3") {
      cv::Mat raw(static_cast<int>(msg->height), static_cast<int>(msg->width),
                  CV_8UC3, const_cast<uint8_t *>(msg->data.data()));
      if (enc == "rgb8")
        cv::cvtColor(raw, bgr, cv::COLOR_RGB2BGR);
      else
        bgr = raw;
    } else if (enc == "nv12") {
      cv::Mat nv(static_cast<int>(msg->height) * 3 / 2,
                 static_cast<int>(msg->width), CV_8UC1,
                 const_cast<uint8_t *>(msg->data.data()));
      cv::cvtColor(nv, bgr, cv::COLOR_YUV2BGR_NV12);
    } else {
      busy_ = false;
      return;
    }
    if (bgr.cols != W_ || bgr.rows != H_)
      cv::resize(bgr, bgr, cv::Size(W_, H_), 0, 0, cv::INTER_AREA);
    vigi_bgr_apply_rotate(bgr, rotate_, W_, H_);
    bgr_to_nv12(bgr, nv12_.data());

    int got = enc_.encode_nv12(nv12_.data(), pts_++, sock_, need_key_);
    if (got == -2) {
      need_key_ = true;
    } else if (got < 0) {
      close(sock_);
      sock_ = -1;
      need_key_ = true;
    } else {
      need_key_ = false;
      ++n_;
    }

    auto now = std::chrono::steady_clock::now();
    if (now - t_log_ >= std::chrono::seconds(2)) {
      double sec = std::chrono::duration<double>(now - t_log_).count();
      std::fprintf(stderr, "fps=%.1f frames=%llu %ux%u %s\n", n_ / sec,
                   static_cast<unsigned long long>(pts_), msg->width,
                   msg->height, enc.c_str());
      n_ = 0;
      t_log_ = now;
    }
    busy_ = false;
  }

  int W_ = 640;
  int H_ = 480;
  int port_ = 8043;
  int rotate_ = 0;
  X264Enc enc_;
  std::vector<uint8_t> nv12_;
  int sock_ = -1;
  int64_t pts_ = 0;
  uint64_t n_ = 0;
  bool need_key_ = true;
  bool busy_ = false;
  std::chrono::steady_clock::time_point t_log_{
      std::chrono::steady_clock::now()};
  rclcpp::Subscription<sensor_msgs::msg::Image>::SharedPtr sub_;
};

int main(int argc, char **argv) {
  int W = argc > 1 ? std::atoi(argv[1]) : 640;
  int H = argc > 2 ? std::atoi(argv[2]) : 480;
  int fps = argc > 3 ? std::atoi(argv[3]) : 10;
  int br = argc > 4 ? std::atoi(argv[4]) : 800000;
  int rotate = argc > 5 ? std::atoi(argv[5]) : 0;
  if (const char *env = std::getenv("VIGI_ROTATE"))
    rotate = std::atoi(env);
  rotate = vigi_normalize_rotate(rotate);
  if (W <= 0 || W > 640)
    W = 640;
  if (H <= 0 || H > 480)
    H = 480;
  W &= ~1;
  H &= ~1;
  if (fps <= 0 || fps > 15)
    fps = 10;
  if (br <= 0)
    br = 800000;
  if (br > 1500000)
    br = 1500000;
  const int port =
      std::getenv("VIGI_PORT") ? std::atoi(std::getenv("VIGI_PORT")) : 8043;
  vigi_tap_init();
  setvbuf(stderr, nullptr, _IOLBF, 0);

  rclcpp::init(argc, argv);
  try {
    auto node = std::make_shared<StereoEncNode>(W, H, fps, br, port, rotate);
    rclcpp::spin(node);
  } catch (const std::exception &e) {
    std::fprintf(stderr, "stereo enc: %s\n", e.what());
    rclcpp::shutdown();
    return 1;
  }
  rclcpp::shutdown();
  return 0;
}
