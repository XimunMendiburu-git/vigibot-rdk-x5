/*
 * Apply Vigibot CAMERAS[].ROTATE (0/90/180/270) on NV12 frames.
 * Output size always matches the requested encode WxH (like Pi v4l2 rotate).
 *
 * Define VIGI_USE_OPENCV before including this header to enable 90/270 via OpenCV
 * (pose / yolo / stereo). Without it, only 0 and 180 are applied in pure C.
 */
#pragma once

#include <cstdint>
#include <cstring>

#ifdef VIGI_USE_OPENCV
#include <opencv2/core.hpp>
#include <opencv2/imgproc.hpp>
#endif

static inline int vigi_normalize_rotate(int deg) {
  if (deg < 0)
    deg = -((-deg) % 360);
  deg %= 360;
  if (deg < 0)
    deg += 360;
  if (deg > 45 && deg <= 135)
    return 90;
  if (deg > 135 && deg <= 225)
    return 180;
  if (deg > 225 && deg <= 315)
    return 270;
  return 0;
}

static inline void vigi_nv12_rotate_180(const uint8_t *src, uint8_t *dst, int w,
                                        int h) {
  const int y_size = w * h;
  for (int y = 0; y < h; ++y) {
    const uint8_t *srow = src + (h - 1 - y) * w;
    uint8_t *drow = dst + y * w;
    for (int x = 0; x < w; ++x)
      drow[x] = srow[w - 1 - x];
  }
  const uint8_t *suv = src + y_size;
  uint8_t *duv = dst + y_size;
  const int uh = h / 2;
  for (int y = 0; y < uh; ++y) {
    const uint8_t *srow = suv + (uh - 1 - y) * w;
    uint8_t *drow = duv + y * w;
    for (int x = 0; x < w; x += 2) {
      drow[x] = srow[w - 2 - x];
      drow[x + 1] = srow[w - 1 - x];
    }
  }
}

/* Returns pointer to use for encode (src or tmp). */
static inline const uint8_t *vigi_nv12_apply_rotate(const uint8_t *src,
                                                    uint8_t *tmp, int w, int h,
                                                    int rotate_deg) {
  const int r = vigi_normalize_rotate(rotate_deg);
  if (r == 0)
    return src;
  if (r == 180) {
    vigi_nv12_rotate_180(src, tmp, w, h);
    return tmp;
  }
#ifdef VIGI_USE_OPENCV
  cv::Mat nv(h * 3 / 2, w, CV_8UC1, const_cast<uint8_t *>(src));
  cv::Mat bgr;
  cv::cvtColor(nv, bgr, cv::COLOR_YUV2BGR_NV12);
  int code = (r == 90) ? cv::ROTATE_90_CLOCKWISE
                       : cv::ROTATE_90_COUNTERCLOCKWISE;
  cv::Mat rot;
  cv::rotate(bgr, rot, code);
  if (rot.cols != w || rot.rows != h)
    cv::resize(rot, rot, cv::Size(w, h), 0, 0, cv::INTER_LINEAR);
  cv::Mat yuv;
  cv::cvtColor(rot, yuv, cv::COLOR_BGR2YUV_I420);
  const int y_size = w * h;
  std::memcpy(tmp, yuv.data, static_cast<size_t>(y_size));
  const uint8_t *u = yuv.data + y_size;
  const uint8_t *v = u + y_size / 4;
  uint8_t *uv = tmp + y_size;
  for (int i = 0; i < y_size / 4; ++i) {
    uv[2 * i] = u[i];
    uv[2 * i + 1] = v[i];
  }
  return tmp;
#else
  /* 90/270 need OpenCV on this build — leave frame unrotated. */
  return src;
#endif
}

#ifdef VIGI_USE_OPENCV
static inline void vigi_bgr_apply_rotate(cv::Mat &bgr, int rotate_deg, int out_w,
                                         int out_h) {
  const int r = vigi_normalize_rotate(rotate_deg);
  if (r == 0)
    return;
  int code = (r == 90)    ? cv::ROTATE_90_CLOCKWISE
             : (r == 270) ? cv::ROTATE_90_COUNTERCLOCKWISE
                          : cv::ROTATE_180;
  cv::Mat rot;
  cv::rotate(bgr, rot, code);
  if (rot.cols != out_w || rot.rows != out_h)
    cv::resize(rot, bgr, cv::Size(out_w, out_h), 0, 0, cv::INTER_LINEAR);
  else
    bgr = rot;
}
#endif
