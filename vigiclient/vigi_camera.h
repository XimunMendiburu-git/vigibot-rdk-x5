/*
 * Shared MIPI camera open for Vigibot encoders.
 *
 * IMX219 (mono) can run native 640x480 / 1280x720 sensor modes.
 * The official RDK stereo module (2x SC230AI) only exposes 1920x1080@30,
 * so we capture that RAW size and let VPS downscale to the encode size.
 *
 * Auto profile: vigi-detect-camera.sh writes /run/vigi-camera.env;
 * wrappers export VIGI_CAM_KIND=mono|stereo and optional RAW/INDEX/PIPE.
 */
#pragma once

#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <thread>

extern "C" {
#include "sp_vio.h"
}

struct VigiCamOpen {
  int pipe = 0;
  int host = -1;
  int raw_w = 1920;
  int raw_h = 1080;
  int fps = 30;
};

static void vigi_cam_drop(void **cam) {
  if (!cam || !*cam)
    return;
  sp_release_vio_module(*cam);
  *cam = nullptr;
}

static void vigi_cam_release(void **cam) {
  if (!cam || !*cam)
    return;
  sp_vio_close(*cam);
  sp_release_vio_module(*cam);
  *cam = nullptr;
}

static bool vigi_cam_try_open(void **cam, const VigiCamOpen &cfg, int out_w,
                              int out_h) {
  vigi_cam_drop(cam);
  *cam = sp_init_vio_module();
  if (!*cam) {
    std::fprintf(stderr, "sp_init_vio_module failed\n");
    return false;
  }

  sp_sensors_parameters sens{};
  sens.fps = cfg.fps;
  sens.raw_width = cfg.raw_w;
  sens.raw_height = cfg.raw_h;
  int32_t widths[1] = {out_w};
  int32_t heights[1] = {out_h};

  std::fprintf(stderr,
               "sp_open_camera_v2 pipe=%d host=%d raw=%dx%d@%d -> %dx%d\n",
               cfg.pipe, cfg.host, cfg.raw_w, cfg.raw_h, cfg.fps, out_w, out_h);
  if (sp_open_camera_v2(*cam, cfg.pipe, cfg.host, 1, &sens, widths, heights) !=
      0)
    return false;

  std::this_thread::sleep_for(std::chrono::milliseconds(800));
  std::fprintf(stderr, "camera ready (host=%d raw=%dx%d@%d)\n", cfg.host,
               cfg.raw_w, cfg.raw_h, cfg.fps);
  return true;
}

static bool vigi_cam_kind_is_mono() {
  const char *k = std::getenv("VIGI_CAM_KIND");
  if (!k || !*k)
    return false;
  return std::strcmp(k, "mono") == 0 || std::strcmp(k, "imx219") == 0;
}

static bool vigi_cam_kind_is_stereo() {
  const char *k = std::getenv("VIGI_CAM_KIND");
  if (!k || !*k)
    return false;
  return std::strcmp(k, "stereo") == 0 || std::strcmp(k, "sc230ai") == 0;
}

/* Open one eye of a stereo pair (or a mono CSI camera) for NV12 encode. */
static void *vigi_open_sp_camera(int out_w, int out_h) {
  VigiCamOpen cfg{};
  if (const char *e = std::getenv("VIGI_CAM_PIPE"))
    cfg.pipe = std::atoi(e);
  if (const char *e = std::getenv("VIGI_CAM_INDEX"))
    cfg.host = std::atoi(e);
  if (const char *e = std::getenv("VIGI_CAM_RAW_W"))
    cfg.raw_w = std::atoi(e);
  if (const char *e = std::getenv("VIGI_CAM_RAW_H"))
    cfg.raw_h = std::atoi(e);
  if (const char *e = std::getenv("VIGI_CAM_FPS"))
    cfg.fps = std::atoi(e);

  const bool env_override = std::getenv("VIGI_CAM_INDEX") ||
                            std::getenv("VIGI_CAM_RAW_W") ||
                            std::getenv("VIGI_CAM_RAW_H") ||
                            std::getenv("VIGI_CAM_FPS") ||
                            std::getenv("VIGI_CAM_PIPE");

  void *cam = nullptr;
  if (env_override) {
    for (int attempt = 1; attempt <= 3; ++attempt) {
      if (vigi_cam_try_open(&cam, cfg, out_w, out_h))
        return cam;
      std::fprintf(stderr, "sp_open_camera_v2 failed (env try %d/3)\n",
                   attempt);
      std::this_thread::sleep_for(std::chrono::milliseconds(400));
    }
    std::fprintf(stderr,
                 "env camera open failed — falling back to built-in tries\n");
    vigi_cam_drop(&cam);
    /* continue into mono/stereo try lists below */
  }

  /* Prefer the detected kind's native modes, then fall back. */
  if (vigi_cam_kind_is_mono()) {
    const VigiCamOpen mono_tries[] = {
        {0, -1, 1920, 1080, 30},
        {0, -1, 1280, 720, 30},
        {0, -1, 640, 480, 30},
        {0, 0, 1920, 1080, 30},
        {0, 2, 1920, 1080, 30},
        {0, -1, 640, 480, 15},
    };
    for (const auto &try_cfg : mono_tries) {
      for (int attempt = 1; attempt <= 3; ++attempt) {
        if (vigi_cam_try_open(&cam, try_cfg, out_w, out_h))
          return cam;
        std::fprintf(stderr, "sp_open_camera_v2 failed (mono try %d/3)\n",
                     attempt);
        std::this_thread::sleep_for(std::chrono::milliseconds(400));
      }
    }
  }

  if (vigi_cam_kind_is_stereo() || !vigi_cam_kind_is_mono()) {
    /* Stereo SC230AI first (1080p@30), then other MIPI hosts, then IMX219. */
    const VigiCamOpen stereo_tries[] = {
        {0, -1, 1920, 1080, 30},
        {0, 0, 1920, 1080, 30},
        {0, 2, 1920, 1080, 30},
        {0, -1, 1920, 1080, 15},
        {0, -1, -1, -1, 15},
        {0, -1, 640, 480, 15},
        {0, -1, 1280, 720, 30},
    };
    for (const auto &try_cfg : stereo_tries) {
      for (int attempt = 1; attempt <= 3; ++attempt) {
        if (vigi_cam_try_open(&cam, try_cfg, out_w, out_h))
          return cam;
        std::fprintf(stderr, "sp_open_camera_v2 failed (try %d/3)\n", attempt);
        std::this_thread::sleep_for(std::chrono::milliseconds(400));
      }
    }
  }

  vigi_cam_drop(&cam);
  std::fprintf(stderr, "sp_open_camera_v2 failed permanently\n");
  return nullptr;
}

/* Open a specific MIPI host (right eye of the SC230AI pair is often host 2). */
static void *vigi_open_sp_camera_on_host(int out_w, int out_h, int host) {
  const VigiCamOpen tries[] = {
      {0, host, 1920, 1080, 30},
      {0, host, 1920, 1080, 15},
      {0, host, 1280, 720, 30},
      {0, host, -1, -1, 15},
      {0, host, 640, 480, 15},
  };
  void *cam = nullptr;
  for (const auto &try_cfg : tries) {
    for (int attempt = 1; attempt <= 2; ++attempt) {
      if (vigi_cam_try_open(&cam, try_cfg, out_w, out_h))
        return cam;
      std::this_thread::sleep_for(std::chrono::milliseconds(300));
    }
  }
  vigi_cam_drop(&cam);
  return nullptr;
}
