#pragma once
#include <algorithm>
#include <array>
#include <cstdint>
#include <cstring>
#include <vector>

namespace viewing {
constexpr int modes[][3] = {
    {2560, 1440, 120}, {2560, 1440, 90}, {2560, 1440, 60}, {1920, 1080, 120},
    {1920, 1080, 90},  {1920, 1080, 60}, {1920, 1080, 30}, {1280, 720, 30}};
// Ask the display for the highest signed, hardware-supported cadence while
// motion arrives. The current display rate also gates promotion on Linux.
inline int preferredRefresh(unsigned levels) {
  int hz = 30;
  for (unsigned i = 0; i < std::size(modes); ++i)
    if (levels & (1u << i))
      hz = std::max(hz, modes[i][2]);
  return hz;
}

struct Frame {
  uint32_t config, geometry;
  uint64_t seq, source;
  int width, height, fps, codec;
  bool key;
  std::vector<uint8_t> bytes;
};

// A lease has one source clock, including across format changes and IDRs.
// The minimum offset measures excess queueing, not absolute network latency.
class FrameClock {
  int64_t minimum = INT64_MAX, previous = 0, fractional = 0;

public:
  static constexpr int64_t limitUs = 100000;
  int64_t origin(int64_t received, int64_t source) {
    const int64_t delta = received - source;
    if (previous) {
      // Allow 200 ppm clock drift. Carry fractional microseconds at high
      // cadence and limit movement after a long static interval.
      fractional += std::clamp<int64_t>(received - previous, 0, 25000000);
      minimum += fractional / 5000;
      fractional %= 5000;
    }
    previous = received;
    minimum = std::min(minimum, delta);
    return source + minimum;
  }
};

// A missed compressed reference loses its entire GOP. Give the callback
// one frame period to release a slot, bounded by remaining frame freshness.
inline int64_t inputWaitUs(bool key, int64_t period, int64_t age) {
  const int64_t budget = key ? 80000 : std::min<int64_t>(period, 17000);
  return std::clamp<int64_t>(FrameClock::limitUs - age, 0, budget);
}

// A fixed-size sample per renewal. The producer only writes a slot, and
// selection runs on a snapshot outside the decoder callback lock.
class IntervalSamples {
  std::array<int64_t, 192> values{};
  size_t count = 0;
public:
  void add(int64_t value) { values[count++ % values.size()] = value; }
  int64_t p95() {
    const auto n = std::min(count, values.size());
    if (!n) return -1;
    const auto k = (95 * n - 1) / 100;
    std::nth_element(values.begin(), values.begin() + k, values.begin() + n);
    return values[k];
  }
};

// Matched by decoder PTS. No retained images and no unbounded queue.
// The caller serializes these operations with the input callback lock.
class DecodeTiming {
  struct Slot {
    int64_t pts = 0, origin = 0;
    uint32_t geometry = 0;
    uint64_t sequence = 0;
  };
  std::array<Slot, 3> slots{};

public:
  bool insert(int64_t pts, int64_t origin, uint32_t geometry = 0, uint64_t sequence = 0) {
    for (auto &s : slots)
      if (!s.pts) {
        s = {pts, origin, geometry, sequence};
        return true;
      }
    return false;
  }
  bool take(int64_t pts, int64_t &origin, uint32_t *geometry = nullptr, uint64_t *sequence = nullptr) {
    for (auto &s : slots)
      if (s.pts && s.pts == pts) {
        origin = s.origin;
        if (geometry) *geometry = s.geometry;
        if (sequence) *sequence = s.sequence;
        s = {};
        return true;
      }
    return false;
  }
  int64_t oldestAge(int64_t now) const {
    int64_t age = 0;
    for (const auto &slot : slots)
      if (slot.pts)
        age = std::max(age, now - slot.pts);
    return age;
  }
  bool hasNewer(int64_t pts) const {
    return std::any_of(slots.begin(), slots.end(),
                       [pts](const Slot &s) { return s.pts > pts; });
  }
  static bool expired(int64_t age, int queued, int64_t period,
                      bool first = false) {
    // A cold start with a lone IDR may be the only frame of a static window.
    // Keep it only while awaiting the first image and within the warm-up bound.
    if (first && !queued)
      return age > 500000;
    return age > FrameClock::limitUs || (queued > 0 && age > 2 * period);
  }
};

// Output callbacks may arrive out of PTS order. Only successful Surface
// submissions advance this boundary. A busy decoder with a constant two-frame
// backlog must still update the view while the output is fresh enough.
class SurfaceOrder {
  int64_t lastPts = 0, lastAt = 0;

public:
  bool discard(int64_t pts, int64_t now, int64_t origin, bool newer,
               int64_t period) const {
    if (pts <= lastPts)
      return true;
    if (!lastPts)
      return now - origin > (newer ? FrameClock::limitUs : 500000);
    // Drop burst catch-up, not a steady stream with a fixed pipeline delay.
    // Tolerate scheduler jitter around a full period.
    const bool burst = newer && now - lastAt < period * 3 / 4;
    // If a second newer picture is already in flight, avoid flooding a
    // single refresh with a sub-half-period catch-up frame.
    if (newer && now - lastAt < period / 2 && now - origin > period)
      return true;
    return DecodeTiming::expired(now - origin, burst, period);
  }
  void submitted(int64_t pts, int64_t now) {
    lastPts = pts;
    lastAt = now;
  }
};

// The proxy may split any integer, or coalesce multiple access units.
class Parser {
  std::array<uint8_t, 44> header{};
  size_t headerSize = 40, version = 0;
  size_t have = 0, used = 0;
  uint32_t generation, mask;
  int codec;
  Frame frame{};
  uint64_t field(int start, int count) const {
    uint64_t x = 0;
    for (int i = 0; i < count; ++i)
      x = (x << 8) | header[start + i];
    return x;
  }
  bool parse() {
    uint32_t rev = field(8, 4), length = field(36, 4);
    uint64_t seq = field(12, 8), source = field(20, 8);
    int w = field(28, 2), h = field(30, 2), fps = field(32, 2);
    bool key = header[35] == 1;
    bool allowed = false;
    for (int i = 0; i < 8; i++) {
      if ((mask & (1u << i)) && modes[i][0] == w && modes[i][1] == h &&
          modes[i][2] == fps)
        allowed = true;
    }
    const bool extended = headerSize == 44;
    int sw = extended ? field(40, 2) : w, sh = extended ? field(42, 2) : h;
    if (!allowed || memcmp(header.data(), extended ? "CMB2" : "CMB1", 4) ||
        !sw || !sh || sw > 32768 || sh > 32768 || (version && version != headerSize) ||
        field(4, 4) != generation || header[34] != codec || header[35] > 1 ||
        !rev || !seq || seq != frame.seq + 1 || source <= frame.source ||
        source > INT64_MAX / 2 || length < 5 || length > 4194304 ||
        (rev == frame.config
             ? (frame.width != w || frame.height != h || frame.fps != fps)
             : (!key || rev != frame.config + 1)))
      return false;
    version = headerSize;
    frame.geometry = (uint32_t(sw) << 16) | uint32_t(sh);
    frame.width = w;
    frame.height = h;
    frame.config = rev;
    frame.source = source;
    frame.seq = seq;
    frame.key = key;
    frame.codec = codec;
    frame.fps = fps;
    frame.bytes.resize(length);
    return true;
  }

public:
  Parser(uint32_t id, int format, uint32_t levels)
      : generation(id), mask(levels), codec(format) {}
  template <class Consumer>
  bool feed(const char *src, size_t n, Consumer consume) {
    while (n) {
      if (have < headerSize) {
        size_t k = std::min(n, headerSize - have);
        memcpy(header.data() + have, src, k);
        src += k;
        have += k;
        n -= k;
        if (have < headerSize)
          continue;
        if (headerSize == 40 && !memcmp(header.data(), "CMB2", 4)) {
          headerSize = 44;
          continue;
        }
        if (!parse())
          return false;
      }
      size_t k = std::min(n, frame.bytes.size() - used);
      memcpy(frame.bytes.data() + used, src, k);
      src += k;
      n -= k;
      used += k;
      if (used == frame.bytes.size()) {
        const auto &b = frame.bytes;
        if (b[0] || b[1] || !(b[2] == 1 || (!b[2] && b[3] == 1)) ||
            !consume(frame))
          return false;
        have = used = 0;
        headerSize = 40;
      }
    }
    return true;
  }
};
} // namespace viewing
