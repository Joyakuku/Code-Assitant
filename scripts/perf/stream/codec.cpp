// API 20+ buffer mode. Only length-prefixed synthetic Annex B access units.
#include <algorithm>
#include <atomic>
#include <string>
#ifdef MEDIA_HAP
#include <native_window/external_window.h>
#include <mutex>
static std::mutex mediaMutex;
static std::string pendingFrames;
#endif
static std::atomic<bool> cancelled{false};
#include <arpa/inet.h>
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <multimedia/player_framework/native_avbuffer.h>
#include <multimedia/player_framework/native_avcapability.h>
#include <multimedia/player_framework/native_avcodec_videodecoder.h>
#include <multimedia/player_framework/native_avformat.h>
#include <thread>
#include <vector>
using namespace std::chrono;
using Clock = steady_clock;
#include <time.h>
#include <unistd.h>
static std::atomic<long long> endMs{0};
static long long bootMs() {
  timespec t{};
  if (clock_gettime(CLOCK_BOOTTIME, &t)) return INT64_MAX;
  return t.tv_sec * 1000LL + t.tv_nsec / 1000000;
}
static bool arm(long long end) {
  long long zero = 0, now = bootMs();
  if (end <= now || end - now > 155000 || !endMs.compare_exchange_strong(zero, end)) return false;
  std::thread([end] {
    while (bootMs() < end && endMs.load() == end) std::this_thread::sleep_for(milliseconds(50));
    if (endMs.load() == end) _exit(124); // Isolated measurement process only, even if a driver hangs.
  }).detach();
  return true;
}
static const char *types[] = {"video/avc", "video/hevc", "video/av01"};
static const int sizes[][2] = {
    {1280, 720}, {1920, 1080}, {2560, 1440}, {3840, 2160}};
static long us(Clock::time_point start) {
  return duration_cast<microseconds>(Clock::now() - start).count();
}
static OH_AVCapability *cap(int c) {
  return OH_AVCodec_GetCapabilityByCategory(types[c], false, HARDWARE);
}
static void capabilities(std::string &out) {
  for (int c = 0; c < 3; c++) {
    auto p = cap(c);
    for (int s = 0; s < 4; s++) {
      unsigned rates = 0;
      for (int rate : {30, 60, 90, 120}) {
        if (p && OH_AVCapability_AreVideoSizeAndFrameRateSupported(
                     p, sizes[s][0], sizes[s][1], rate))
          rates |= 1u << (rate / 30 - 1);
      }
      char line[100];
      snprintf(line, sizeof(line), "C,%d,%d,%d,%d,%u\n", c, s, p && OH_AVCapability_IsHardware(p),
             p && OH_AVCapability_IsFeatureSupported(p, VIDEO_LOW_LATENCY),
             rates);
      out += line;
    }
  }
}
struct Decoder {
  OH_AVCodec *codec = nullptr;
  OH_AVFormat *fmt = nullptr;
  bool running = false;
#ifdef MEDIA_HAP
  OHNativeWindow *window = nullptr;
#endif
  ~Decoder() {
    if (running)
      OH_VideoDecoder_Stop(codec);
    if (codec)
      OH_VideoDecoder_Destroy(codec);
#ifdef MEDIA_HAP
    if (window)
      OH_NativeWindow_DestroyNativeWindow(window);
#endif
    if (fmt)
      OH_AVFormat_Destroy(fmt);
  }
};
static int decode(int c, int s, int fps, int seconds, FILE *fp, uint64_t surface, std::string &out) {
  if (!fp || c < 0 || c > 1 || s < 0 || s > 3 || fps < 30 || fps > 120 ||
      fps % 30 || seconds < 1 || seconds > 60 || endMs <= bootMs() + (seconds+4)*1000LL)
    return 2;
  int w = sizes[s][0], h = sizes[s][1];
  auto p = cap(c);
  if (!p || !OH_AVCapability_IsHardware(p) ||
      !OH_AVCapability_AreVideoSizeAndFrameRateSupported(p, w, h, fps))
    return 3;
  std::vector<std::vector<unsigned char>> video;
  for (int i = 0; i < fps; i++) {
    uint32_t size = 0;
    if (fread(&size, 4, 1, fp) != 1)
      return 4;
    size = ntohl(size);
    if (!size || size > 4 * 1024 * 1024)
      return 4;
    video.emplace_back(size);
    if (fread(video.back().data(), 1, size, fp) != size)
      return 4;
  }
  Decoder d;
  d.codec = OH_VideoDecoder_CreateByName(OH_AVCapability_GetName(p));
  d.fmt = OH_AVFormat_CreateVideoFormat(types[c], w, h);
  if (!d.codec || !d.fmt ||
      !OH_AVFormat_SetIntValue(d.fmt, OH_MD_KEY_ENABLE_SYNC_MODE, 1))
    return 5;
  if (OH_AVCapability_IsFeatureSupported(p, VIDEO_LOW_LATENCY))
    OH_AVFormat_SetIntValue(d.fmt, OH_MD_KEY_VIDEO_ENABLE_LOW_LATENCY, 1);
  if (OH_VideoDecoder_Configure(d.codec, d.fmt) != AV_ERR_OK)
    return 6;
#ifdef MEDIA_HAP
  if (surface && (OH_NativeWindow_CreateNativeWindowFromSurfaceId(surface, &d.window) ||
                  OH_VideoDecoder_SetSurface(d.codec, d.window) != AV_ERR_OK))
    return 17;
#endif
  if (OH_VideoDecoder_Prepare(d.codec) != AV_ERR_OK ||
      OH_VideoDecoder_Start(d.codec) != AV_ERR_OK)
    return 7;
  d.running = true;
  const int total = fps * seconds;
  auto start = Clock::now();
  std::vector<Clock::time_point> pushed(total);
  int input = 0, output = 0;
  bool eos = false;
  while (us(start) < (seconds + 4) * 1000000L) {
    if (cancelled || bootMs() >= endMs) return 18;
    uint32_t idx = 0;
    if (input <= total && us(start) >= input * 1000000L / fps) {
      auto r = OH_VideoDecoder_QueryInputBuffer(d.codec, &idx, 1000);
      if (r == AV_ERR_OK) {
        auto b = OH_VideoDecoder_GetInputBuffer(d.codec, idx);
        if (!b)
          return 8;
        OH_AVCodecBufferAttr attr{};
        attr.pts = input * 1000000L / fps;
        if (input == total)
          attr.flags = AVCODEC_BUFFER_FLAGS_EOS;
        else {
          auto &data = video[input % fps];
          attr.size = data.size();
          if (OH_AVBuffer_GetCapacity(b) < attr.size || !OH_AVBuffer_GetAddr(b))
            return 9;
          memcpy(OH_AVBuffer_GetAddr(b), data.data(), data.size());
          if (input % fps == 0)
            attr.flags = AVCODEC_BUFFER_FLAGS_SYNC_FRAME;
          pushed[input] = Clock::now();
        }
        if (OH_AVBuffer_SetBufferAttr(b, &attr) != AV_ERR_OK ||
            OH_VideoDecoder_PushInputBuffer(d.codec, idx) != AV_ERR_OK)
          return 10;
        input++;
      } else if (r != AV_ERR_TRY_AGAIN_LATER)
        return 11;
    }
    auto r = OH_VideoDecoder_QueryOutputBuffer(d.codec, &idx, 1500);
    if (r == AV_ERR_TRY_AGAIN_LATER || r == AV_ERR_STREAM_CHANGED)
      continue;
    if (r != AV_ERR_OK)
      return 12;
    auto b = OH_VideoDecoder_GetOutputBuffer(d.codec, idx);
    OH_AVCodecBufferAttr attr{};
    if (!b || OH_AVBuffer_GetBufferAttr(b, &attr) != AV_ERR_OK)
      return 13;
    eos = attr.flags & AVCODEC_BUFFER_FLAGS_EOS;
    if (!eos) {
      int frame = (attr.pts * fps + 500000) / 1000000;
      if (frame < 0 || frame >= std::min(input, total))
        return 14;
      long ready = us(pushed[frame]), elapsed = us(start);
      auto submit = Clock::now();
      if ((surface ? OH_VideoDecoder_RenderOutputBuffer(d.codec, idx)
                   : OH_VideoDecoder_FreeOutputBuffer(d.codec, idx)) != AV_ERR_OK)
        return 15;
      char line[100];
      snprintf(line, sizeof(line), "F,%d,%ld,%ld,%ld;", frame, ready, elapsed, us(submit));
#ifdef MEDIA_HAP
      if (seconds > 30) {
        std::lock_guard<std::mutex> guard(mediaMutex);
        if (pendingFrames.size() > 256 * 1024) return 22;
        pendingFrames += line;
      } else
#endif
        out += line;
      output++;
    }
    if (eos && OH_VideoDecoder_FreeOutputBuffer(d.codec, idx) != AV_ERR_OK)
      return 15;
    if (eos)
      break;
  }
  return eos && output == total ? 0 : 16;
}
#ifndef MEDIA_HAP
int main(int argc, char **argv) {
  if (argc == 2 && arm(atoll(argv[1]))) {
    std::string out;
    capabilities(out);
    printf("%s", out.c_str());
    return 0;
  }
  if (argc != 7 || !arm(atoll(argv[6])))
    return 1;
  FILE *fp = fopen(argv[5], "rb");
  std::string out;
  int status =
      decode(atoi(argv[1]), atoi(argv[2]), atoi(argv[3]), atoi(argv[4]), fp, 0, out);
  for (char &c : out) if (c == ';') c = '\n';
  printf("%s", out.c_str());
  if (fp)
    fclose(fp);
  printf("R,%d\n", status);
  return status;
}
#endif
