// Host fixture. Input comes from the production Python serializer.
#include "../mobile/harmony/entry/src/main/cpp/window_frame.h"
#include <cassert>
#include <iostream>
#include <iterator>
#include <string>

static void checkClockAndBacklog() {
  using namespace viewing;
  assert(preferredRefresh(255) == 120);
  assert(preferredRefresh(0b1100110) == 90);
  assert(preferredRefresh(0b1100100) == 60);
  assert(preferredRefresh(128) == 30);
  assert(inputWaitUs(false, 8333, 0) == 8333);
  assert(inputWaitUs(false, 16666, 0) == 16666);
  assert(inputWaitUs(false, 33333, 0) == 17000);
  assert(inputWaitUs(false, 16666, 98000) == 2000);
  assert(inputWaitUs(true, 8333, 0) == 80000);
  assert(inputWaitUs(true, 8333, 100100) == 0);
  FrameClock clock;
  constexpr int64_t clockSkew = 90000000000;
  int64_t source = 5000000;
  int64_t arrival = source + clockSkew;
  assert(clock.origin(arrival, source) == arrival);
  for (int i = 0; i < 120; ++i) {
    // Virtual dynamic 120 Hz, no real waiting.
    source += 8333;
    arrival += 8333;
    assert(clock.origin(arrival, source) == arrival);
  }
  // A new resolution or IDR after a one-second backlog must remain late.
  source += 8333;
  arrival += 1008333;
  assert(arrival - clock.origin(arrival, source) > 990000);
  source += 1008333;
  arrival += 8333;
  assert(clock.origin(arrival, source) == arrival);
  IntervalSamples samples;
  assert(samples.p95() == -1);
  for (int i = 1; i <= 192; ++i) samples.add(i);
  assert(samples.p95() == 183);
  for (int i = 1; i <= 192; ++i) samples.add(7);
  assert(samples.p95() == 7);
  DecodeTiming probe;
  uint64_t sequence = 0;
  int64_t origin = 0;
  assert(probe.insert(13, 11, 0, 9000000001ULL));
  assert(probe.take(13, origin, nullptr, &sequence) && sequence == 9000000001ULL);
  assert(probe.oldestAge(1500) == 0);
  assert(probe.insert(1200, 1000) && probe.insert(1250, 1100));
  assert(probe.oldestAge(1700) == 500);
  int64_t captured;
  assert(probe.take(1200, captured) && probe.oldestAge(1700) == 450);
  assert(probe.take(1250, captured) && probe.oldestAge(1700) == 0);
  DecodeTiming queue;
  assert(queue.insert(1, 1000) && queue.insert(2, 2000) &&
         queue.insert(3, 3000));
  assert(!queue.insert(4, 4000));
  int64_t stamp = 0;
  assert(queue.take(2, stamp) && stamp == 2000);
  assert(queue.hasNewer(2) && !queue.hasNewer(3));
  assert(!queue.take(2, stamp));
  assert(queue.insert(4, 4000));
  assert(queue.take(1, stamp) && stamp == 1000);
  assert(DecodeTiming::expired(19000 - stamp, 2, 8333));
  assert(!DecodeTiming::expired(19000 - stamp, 0, 8333));
  assert(DecodeTiming::expired(120000 - stamp, 0, 33333));
  assert(!DecodeTiming::expired(140000, 0, 8333, true));
  assert(DecodeTiming::expired(140000, 1, 8333, true));
  assert(DecodeTiming::expired(1000000, 0, 8333, true));
  queue = {};
  assert(!queue.take(3, stamp));
}

static void checkSurfaceOrder() {
  using namespace viewing;
  SurfaceOrder order;
  constexpr int64_t period = 8333;
  assert(!order.discard(1, 150000, 1000, false, period));
  assert(order.discard(1, 150000, 1000, true, period));
  assert(order.discard(1, 501001, 1000, false, period));
  // With two frames queued and 22 ms of fixed pipeline delay, the earlier
  // policy discarded every output. No sleep or device clock is involved.
  for (int i = 0; i < 120; ++i) {
    const int64_t pts = 1000000 + i * period;
    const int64_t now = pts + 22000;
    assert(!order.discard(pts, now, pts, true, period));
    order.submitted(pts, now);
    assert(order.discard(pts - 1, now + 1, pts - 1, false, period));
    assert(order.discard(pts, now + 2, pts, false, period));
    assert(order.discard(pts + 1, now + 100, pts + 1, true, period));
  }
  SurfaceOrder burst;
  burst.submitted(1, 20000);
  assert(burst.discard(2, 22000, 11000, true, period));
  assert(!burst.discard(2, 22000, 11000, false, period));
  assert(order.discard(3000000, 3100001, 3000000, false, period));
  assert(!order.discard(3000001, 3100001, 3000001, false, period));
}

int main() {
  checkClockAndBacklog();
  checkSurfaceOrder();
  const std::string data(std::istreambuf_iterator<char>(std::cin), {});
  assert(data.size() > 120);
  const bool extended = data.substr(0,4) == "CMB2";
  if (extended) {
    viewing::DecodeTiming frames;
    int64_t origin;
    uint32_t geometry;
    assert(frames.insert(10, 1, 123));
    assert(frames.insert(11, 2, 567));
    assert(frames.take(11, origin, &geometry) && geometry == 567);
    assert(frames.take(10, origin, &geometry) && geometry == 123);
    for (size_t at : {40,42}) {
      auto bad = data;
      bad[at] = bad[at+1] = 0;
      viewing::Parser parser(11,1,5);
      assert(!parser.feed(bad.data(),bad.size(),[](const viewing::Frame &){return true;}));
    }
  }
  for (size_t n = 1; n <= data.size(); ++n) {
    viewing::Parser parser(11, 1, 5);
    unsigned count = 0;
    for (size_t i = 0; i < data.size(); i += n) {
      assert(parser.feed(data.data() + i, std::min(n, data.size() - i),
                         [&](const viewing::Frame &f) {
                           assert(f.seq == ++count && f.width == 2560 &&
                                  f.height == 1440);
                           uint32_t shape = !extended ? (2560u << 16) + 1440 :
                               count == 1 ? (1953u << 16) + 2121 : (2560u << 16) + 1080;
                           assert(f.geometry == shape);
                           assert(f.fps == (count == 3 ? 60 : 120));
                           assert(f.key == (count != 2));
                           return true;
                         }));
    }
    assert(count == 3);
  }
  for (size_t field : {0, 7, 11, 19, 20, 28, 30, 32, 34, 35, 36, 40}) {
    auto bad = data;
    bad[field] ^= 0xff;
    viewing::Parser parser(11, 1, 5);
    assert(!parser.feed(bad.data(), bad.size(),
                        [](const viewing::Frame &) { return true; }));
  }
  viewing::Parser low(11, 1, 4);
  assert(!low.feed(data.data(), data.size(),
                   [](const viewing::Frame &) { return true; }));
  viewing::Parser aborted(11, 1, 5);
  assert(!aborted.feed(data.data(), data.size(),
                       [](const viewing::Frame &) { return false; }));
}
