#pragma once
#include "window_frame.h"
#include <RemoteCommunicationKit/rcp.h>
#include <atomic>
#include <chrono>
#include <condition_variable>
#include <deque>
#include <memory>
#include <multimedia/player_framework/native_avbuffer.h>
#include <multimedia/player_framework/native_avcapability.h>
#include <multimedia/player_framework/native_avcodec_videodecoder.h>
#include <multimedia/player_framework/native_avformat.h>
#include <native_vsync/native_vsync.h>
#include <native_window/external_window.h>
#include <regex>
#include <thread>

namespace viewing {
using namespace std::chrono;
static int64_t nowUs() {
  return duration_cast<microseconds>(steady_clock::now().time_since_epoch())
      .count();
}
static const char *mime(int fmt) { return fmt ? "video/hevc" : "video/avc"; }
static unsigned supported(int fmt) {
  unsigned mask = 0;
  auto cap = OH_AVCodec_GetCapabilityByCategory(mime(fmt), false, HARDWARE);
  if (cap && OH_AVCapability_IsHardware(cap)) {
    for (int i = 0; i < 8; ++i)
      if (OH_AVCapability_AreVideoSizeAndFrameRateSupported(
              cap, modes[i][0], modes[i][1], modes[i][2]))
        mask |= 1u << i;
  }
  return mask;
}

struct Player {
  Parser parser;
  const int refresh;
  std::atomic<bool> stopped{false}, needKey{true}, slow{false};
  std::atomic<uint32_t> geometry{0};
  std::atomic<int> code{0}, depth{0};
  std::atomic<int64_t> decoded{0}, rendered{0}, drops{0}, latency{0},
      received{0}, receivedBytes{0};
  std::mutex guard, network, surfaceGuard;
  std::condition_variable changed;
  std::deque<std::pair<uint32_t, OH_AVBuffer *>> inputs;
  OHNativeWindow *window = nullptr;
  OH_NativeVSync *vsync = nullptr;
  OH_AVCodec *decoder = nullptr;
  Rcp_Session *session = nullptr;
  uint32_t config = 0;
  FrameClock clock;
  DecodeTiming timing;
  IntervalSamples waits, decodeTimes, ages;
  std::atomic<uint64_t> submittedSeq{0};
  SurfaceOrder order;
  int64_t lastPush = 0;
  std::atomic<int64_t> excess{0}, peakAge{0}, peakWait{0}, obsolete{0}, resyncs{0};
  static void peak(std::atomic<int64_t> &value, int64_t sample) {
    auto high = value.load();
    while (sample > high && !value.compare_exchange_weak(high, sample)) {}
  }
  std::atomic<int64_t> frameUs{16667}, lastOutput{0};
  std::atomic<bool> resetting{false};
  bool running = false;

  Player(unsigned generation, int format, unsigned levels)
      : parser(generation, format, levels), refresh(preferredRefresh(levels)) {}
  void stop() {
    stopped = true;
    changed.notify_all();
    std::lock_guard<std::mutex> lock(network);
    if (session)
      HMS_Rcp_CancelSession(session);
  }
  void release() {
    resetting = true;
    if (running)
      OH_VideoDecoder_Stop(decoder);
    if (decoder)
      OH_VideoDecoder_Destroy(decoder);
    decoder = nullptr;
    running = false;
    std::lock_guard<std::mutex> lock(guard);
    inputs.clear();
    drops += depth.exchange(0);
    timing = {};
  }
  static void error(OH_AVCodec *, int32_t, void *ctx) {
    auto &p = *static_cast<Player *>(ctx);
    p.stopped = true;
    p.changed.notify_all();
  }
  static void input(OH_AVCodec *, uint32_t idx, OH_AVBuffer *b, void *ctx) {
    auto &p = *static_cast<Player *>(ctx);
    std::lock_guard<std::mutex> lock(p.guard);
    if (p.inputs.size() >= 64 || !b)
      p.stopped = true;
    else
      p.inputs.emplace_back(idx, b);
    p.changed.notify_one();
  }
  static void output(OH_AVCodec *codec, uint32_t idx, OH_AVBuffer *b,
                     void *ctx) {
    auto &p = *static_cast<Player *>(ctx);
    OH_AVCodecBufferAttr attr{};
    if (!b || OH_AVBuffer_GetBufferAttr(b, &attr) != AV_ERR_OK) {
      OH_VideoDecoder_FreeOutputBuffer(codec, idx);
      p.stopped = true;
      return;
    }
    if (p.resetting || p.stopped) {
      OH_VideoDecoder_FreeOutputBuffer(codec, idx);
      return;
    }
    // Keep callbacks ordered through the actual render call without holding
    // the input lock while the decoder or surface is busy.
    std::lock_guard<std::mutex> surfaceLock(p.surfaceGuard);
    const int64_t now = nowUs();
    int64_t origin = 0;
    uint32_t geometry = 0;
    uint64_t sequence = 0;
    bool matched, newer;
    {
      std::lock_guard<std::mutex> lock(p.guard);
      matched = p.timing.take(attr.pts, origin, &geometry, &sequence);
      newer = p.timing.hasNewer(attr.pts);
      if (matched) {
        --p.depth;
        p.decodeTimes.add(now - attr.pts);
        p.ages.add(now - origin);
      }
    }
    if (!matched) {
      OH_VideoDecoder_FreeOutputBuffer(codec, idx);
      p.stopped = true;
      return;
    }
    p.changed.notify_one();
    p.lastOutput = now;
    ++p.decoded;
    p.latency = std::max<int64_t>(0, now - attr.pts);
    peak(p.peakAge, now - origin);
    // Include upstream delay and waiting for an input slot in the age.
    if (p.stopped || p.resetting ||
        p.order.discard(attr.pts, now, origin, newer, p.frameUs)) {
      ++p.drops;
      ++p.obsolete;
      // Dropping a superseded output during a burst preserves codec
      // references. Persistent loss is counted by the panel over the interval.
      if (now - origin > FrameClock::limitUs)
        p.slow = true;
      if (OH_VideoDecoder_FreeOutputBuffer(codec, idx) != AV_ERR_OK)
        p.stopped = true;
      // Timestamp at output readiness. The surface can then coalesce a burst
      // into the last buffer for this VSYNC, without replaying a delayed PTS.
    } else if (OH_VideoDecoder_RenderOutputBufferAtTime(
                   codec, idx,
                   duration_cast<nanoseconds>(
                       steady_clock::now().time_since_epoch())
                       .count()) == AV_ERR_OK) {
      p.order.submitted(attr.pts, now);
      p.geometry = geometry;
      p.submittedSeq = sequence;
      ++p.rendered;
      // Keep the refresh-rate request active only when new images arrive.
      // The callback is a cadence hint, never proof of presentation.
      if (p.vsync)
        OH_NativeVSync_RequestFrame(p.vsync, [](long long, void *) {}, nullptr);
    } else
      p.stopped = true;
  }
  bool configure(const Frame &f) {
    release();
    resetting = false;
    frameUs = 1000000 / f.fps;
    auto cap =
        OH_AVCodec_GetCapabilityByCategory(mime(f.codec), false, HARDWARE);
    if (!cap || !OH_AVCapability_IsHardware(cap))
      return false;
    decoder = OH_VideoDecoder_CreateByName(OH_AVCapability_GetName(cap));
    auto fmt = OH_AVFormat_CreateVideoFormat(mime(f.codec), f.width, f.height);
    if (!fmt)
      return false;
    OH_AVFormat_SetDoubleValue(fmt, OH_MD_KEY_FRAME_RATE, f.fps);
    if (OH_AVCapability_IsFeatureSupported(cap, VIDEO_LOW_LATENCY))
      OH_AVFormat_SetIntValue(fmt, OH_MD_KEY_VIDEO_ENABLE_LOW_LATENCY, 1);
    OH_AVCodecCallback cb{error, [](OH_AVCodec *, OH_AVFormat *, void *) {},
                          input, output};
    bool ok =
        decoder &&
        OH_VideoDecoder_RegisterCallback(decoder, cb, this) == AV_ERR_OK &&
        OH_VideoDecoder_Configure(decoder, fmt) == AV_ERR_OK &&
        OH_VideoDecoder_SetSurface(decoder, window) == AV_ERR_OK &&
        OH_VideoDecoder_Prepare(decoder) == AV_ERR_OK &&
        OH_VideoDecoder_Start(decoder) == AV_ERR_OK;
    OH_AVFormat_Destroy(fmt);
    config = f.config;
    return running = ok;
  }
  bool push(const Frame &f) {
    ++received;
    receivedBytes += f.bytes.size();
    const int64_t now = nowUs(),
                  origin = clock.origin(now, static_cast<int64_t>(f.source));
    excess = now - origin;
    if (now - origin > FrameClock::limitUs) {
      ++obsolete;
      needKey = true;
      slow = true;
      ++drops;
      return true;
    }
    if ((config != f.config || needKey) && !f.key) {
      ++drops;
      return true;
    }
    // Rebuild only at a fresh random-access boundary, without relearning
    // clock offset from a queued keyframe.
    const bool stalled = depth >= 3 && f.key &&
                         now - std::max(lastOutput.load(), lastPush) > 150000;
    if ((config != f.config || stalled) && !configure(f))
      return false;
    std::unique_lock<std::mutex> lock(guard);
    const auto queuedAt = nowUs();
    const auto wait = inputWaitUs(f.key, frameUs, rendered ? queuedAt - origin : 0);
    const bool ready = changed.wait_for(lock, microseconds(wait),
                          [this] { return stopped || (depth < 3 && !inputs.empty()); });
    const auto spent = nowUs() - queuedAt;
    waits.add(spent);
    peak(peakWait, spent);
    if (!ready) {
      ++drops;
      needKey = true;
      slow = true;
      return true;
    }
    if (stopped)
      return false;
    // A cold decoder may take longer than a frame to prepare. It has no
    // earlier image, so preserve the first picture of a static document.
    if (rendered && nowUs() - origin > FrameClock::limitUs) {
      ++obsolete;
      needKey = true;
      slow = true;
      ++drops;
      return true;
    }
    if (needKey && f.key && rendered)
      ++resyncs;
    auto item = inputs.front();
    inputs.pop_front();
    lock.unlock();
    auto b = item.second;
    int capacity = OH_AVBuffer_GetCapacity(b);
    if (capacity < 0 || static_cast<size_t>(capacity) < f.bytes.size() ||
        !OH_AVBuffer_GetAddr(b))
      return false;
    memcpy(OH_AVBuffer_GetAddr(b), f.bytes.data(), f.bytes.size());
    OH_AVCodecBufferAttr attr{};
    lastPush = std::max(lastPush + 1, nowUs());
    attr.pts = lastPush;
    attr.size = f.bytes.size();
    if (f.key)
      attr.flags = AVCODEC_BUFFER_FLAGS_SYNC_FRAME;
    if (OH_AVBuffer_SetBufferAttr(b, &attr) != AV_ERR_OK)
      return false;
    {
      std::lock_guard<std::mutex> guardLock(guard);
      if (!timing.insert(lastPush, origin, f.geometry, f.seq))
        return false;
      ++depth;
    }
    needKey = false;
    return OH_VideoDecoder_PushInputBuffer(decoder, item.first) == AV_ERR_OK;
  }
  static size_t read(void *ctx, Rcp_Buffer *buf) {
    auto &p = *static_cast<Player *>(ctx);
    if (!p.stopped && p.code == 200 && buf && buf->buffer &&
        p.parser.feed(buf->buffer, buf->length,
                      [&p](const Frame &f) { return p.push(f); }))
      return buf->length;
    p.stopped = true;
    return 0;
  }
  void run(std::array<std::string, 9> args) {
    uint32_t err = 0;
    const std::string url = args[0] + "/api/v2/app-stream/media";
    auto req = HMS_Rcp_CreateRequest(url.c_str());
    Rcp_Configuration config{};
    config.proxyConfiguration.proxyType = RCP_PROXY_CUSTOM;
    config.proxyConfiguration.customProxy.url = args[1].c_str();
    config.proxyConfiguration.customProxy.createTunnel =
        RCP_PROXY_TUNNEL_ALWAYS;
    config.securityConfiguration.remoteValidationType =
        RCP_REMOTE_VALIDATION_SYSTEM;
    config.transferConfiguration.autoRedirect = false;
    config.transferConfiguration.timeout = {4000, 0};
    vsync = OH_NativeVSync_Create("window-view", 11);
    OH_NativeVSync_ExpectedRateRange range{30, refresh, refresh};
    if (vsync)
      OH_NativeVSync_SetExpectedFrameRateRange(vsync, &range);
    auto headers = HMS_Rcp_CreateHeaders();
    Rcp_SessionConfiguration sc{};
    auto client = HMS_Rcp_CreateSession(&sc, &err);
    if (req && headers && client && !err &&
        !OH_NativeWindow_CreateNativeWindowFromSurfaceId(
            strtoull(args[5].c_str(), nullptr, 10), &window) &&
        !HMS_Rcp_SetHeaderValue(headers, "Cookie", args[2].c_str()) &&
        !HMS_Rcp_SetHeaderValue(headers, "User-Agent", args[3].c_str()) &&
        !HMS_Rcp_SetHeaderValue(headers, "X-Stream-Ticket", args[4].c_str()) &&
        !HMS_Rcp_SetHeaderValue(headers, "X-Window-Geometry", "1") &&
        !HMS_Rcp_SetHeaderValue(headers, "Origin", args[0].c_str()) &&
        !HMS_Rcp_SetHeaderValue(headers, "Accept-Encoding", "identity") &&
        !HMS_Rcp_SetRequestOnStatusCodeReceiveCallback(
            req, {[](void *p, uint32_t status) {
                    static_cast<Player *>(p)->code = status;
                  },
                  this}) &&
        !HMS_Rcp_SetRequestOnBinaryDataRecvCallback(req, {read, this})) {
      req->configuration = &config;
      req->headers = headers;
      {
        std::lock_guard<std::mutex> lock(network);
        session = client;
      }
      if (!stopped) {
        auto response = HMS_Rcp_FetchSync(client, req, &err);
        if (response)
          response->destroyResponse(response);
      }
      {
        std::lock_guard<std::mutex> lock(network);
        session = nullptr;
      }
      req->headers = nullptr;
      req->configuration = nullptr;
    }
    stopped = true;
    if (client)
      HMS_Rcp_CloseSession(&client);
    if (headers)
      HMS_Rcp_DestroyHeaders(headers);
    if (req)
      HMS_Rcp_DestroyRequest(req);
    release();
    if (vsync)
      OH_NativeVSync_Destroy(vsync);
    if (window)
      OH_NativeWindow_DestroyNativeWindow(window);
  }
};

static std::mutex currentLock;
static std::shared_ptr<Player> current;
static napi_value control(napi_env env, napi_callback_info info) {
  napi_value args[10], value;
  size_t n = 10;
  std::string op, reply = "closed";
  if (napi_get_cb_info(env, info, &n, args, nullptr, nullptr) != napi_ok ||
      !n || !String(env, args[0], op, 12))
    return nullptr;
  std::lock_guard<std::mutex> lock(currentLock);
  if (op == "caps")
    reply = std::to_string(supported(1)) + "," + std::to_string(supported(0));
  if (op == "stop" && current) {
    current->stop();
    current.reset();
  }
  if (op == "health" && current && !current->stopped)
    reply = "open";
  if (op == "geometry" && current && !current->stopped)
    reply = std::to_string(current->geometry.load());
  if (op == "stats" && current && !current->stopped) {
    auto &p = *current;
    int64_t oldest;
    IntervalSamples waits, decodeTimes, ages;
    {
      std::lock_guard<std::mutex> lock(p.guard);
      oldest = p.timing.oldestAge(nowUs());
      std::swap(waits, p.waits);
      std::swap(decodeTimes, p.decodeTimes);
      std::swap(ages, p.ages);
    }
    reply = std::to_string(p.received) + "," + std::to_string(p.decoded) + "," +
            std::to_string(p.rendered) + "," + std::to_string(p.drops) + "," +
            std::to_string(p.depth) + "," + std::to_string(p.latency) + "," +
            std::to_string(p.slow.exchange(false)) + "," +
            std::to_string(p.needKey) + "," + std::to_string(p.excess) + "," +
            std::to_string(p.receivedBytes) + "," + std::to_string(oldest) + "," +
            std::to_string(p.peakAge.exchange(0)) + "," +
            std::to_string(p.peakWait.exchange(0)) + "," +
            std::to_string(p.obsolete) + "," + std::to_string(p.resyncs) + "," +
            std::to_string(waits.p95()) + "," + std::to_string(decodeTimes.p95()) +
            "," + std::to_string(ages.p95()) + "," + std::to_string(p.submittedSeq.load());
  }
  if (op == "play" && n == 10 && !current) {
    std::array<std::string, 9> a;
    for (int i = 0; i < 9; ++i)
      if (!String(env, args[i + 1], a[i], 4096) || a[i].empty() ||
          a[i].find_first_of("\r\n") != std::string::npos)
        return nullptr;
    if (std::regex_match(
            a[0], std::regex(R"(https://[a-z0-9-]+\.[a-z0-9-]+\.ts\.net)")) &&
        std::regex_match(a[1],
                         std::regex(R"(http://127\.0\.0\.1:[0-9]{1,5})")) &&
        std::regex_match(a[4], std::regex("[0-9a-f]{64}")) &&
        std::regex_match(a[5], std::regex("[0-9]{1,20}")) &&
        std::regex_match(a[6], std::regex("[0-9]{1,10}")) &&
        (a[7] == "hevc" || a[7] == "avc") &&
        std::regex_match(a[8], std::regex("[0-9]{1,3}"))) {
      int format = a[7] == "hevc";
      unsigned levels = atoi(a[8].c_str()) & supported(format);
      if (levels) {
        current = std::make_shared<Player>(strtoul(a[6].c_str(), nullptr, 10),
                                           format, levels);
        std::thread([p = current, a] { p->run(a); }).detach();
        reply = "opening";
      }
    }
  }
  napi_create_string_utf8(env, reply.c_str(), reply.size(), &value);
  return value;
}
} // namespace viewing
