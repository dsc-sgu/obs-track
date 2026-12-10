#pragma once

#include "person-tracker.hpp"

#include <algorithm>
#include <array>
#include <atomic>
#include <chrono>
#include <cmath>
#include <cstring>
#include <deque>
#include <memory>
#include <mutex>
#include <vector>

namespace track_dock {
constexpr int thumb_width = 240;
constexpr int thumb_height = thumb_width;
// Logical pixels, independent of the stored portrait resolution.
constexpr int icon_side = 64;
constexpr int tile_width = 80;
constexpr int tile_height = 90;
constexpr int tile_gap = 4;
constexpr int columns_for_width(int width) noexcept
{
    return std::clamp((std::max(0, width) + tile_gap) / (tile_width + tile_gap),
                      1, int(TRACK_MP_MAX_PERSONS));
}
constexpr int tile_row(int index, int columns) noexcept { return index / columns; }
constexpr int tile_column(int index, int columns) noexcept { return index % columns; }
constexpr int grid_height(int count, int columns) noexcept
{
    return count > 0 ? (1 + tile_row(count - 1, columns)) * (tile_height + tile_gap) - tile_gap : 0;
}
// Do not increase inference resolution or do an extra GPU readback. Retain
// more detail from the already mapped input for the higher-res snapshots.
constexpr uint32_t preview_max_edge = 768;
constexpr size_t preview_history_limit = 16;
constexpr uint64_t stale_us = 2000000;

inline uint64_t now_us()
{
    return static_cast<uint64_t>(std::chrono::duration_cast<std::chrono::microseconds>(
        std::chrono::steady_clock::now().time_since_epoch()).count());
}

struct Thumbnail {
    uint64_t id = 0;
    std::vector<uint8_t> rgba;
};

struct Snapshot {
    std::vector<TrackedPersonView> people;
    uint64_t selected = 0, updated = 0, image_revision = 0;
    std::shared_ptr<const std::vector<Thumbnail>> images;
};

struct PreviewFrame {
    uint64_t timestamp = 0;
    uint32_t width = 0, height = 0;
    std::vector<uint8_t> rgba;
};

// Called only for an already mapped inference input. No new GPU readback.
inline PreviewFrame make_preview(const uint8_t *rgba, uint32_t stride,
                                 uint32_t w, uint32_t h, uint64_t timestamp)
{
    PreviewFrame out;
    if (!rgba || !w || !h || uint64_t(stride) < uint64_t(w) * 4)
        return out;
    out.timestamp = timestamp;
    const double scale = std::min(1.0, double(preview_max_edge) / std::max(w, h));
    out.width = std::max(1u, uint32_t(std::lround(w * scale)));
    out.height = std::max(1u, uint32_t(std::lround(h * scale)));
    out.rgba.resize(size_t(out.width) * out.height * 4);
    std::vector<size_t> offsets(out.width);
    for (uint32_t x = 0; x < out.width; ++x)
        offsets[x] = size_t(uint64_t(x) * w / out.width) * 4;
    for (uint32_t y = 0; y < out.height; ++y) {
        const auto *src = rgba + size_t(uint64_t(y) * h / out.height) * stride;
        auto *dst = out.rgba.data() + size_t(y) * out.width * 4;
        if (out.width == w) {
            std::memcpy(dst, src, size_t(w) * 4);
        } else {
            for (uint32_t x = 0; x < out.width; ++x)
                std::memcpy(dst + size_t(x) * 4, src + offsets[x], 4);
        }
    }
    return out;
}

// Crop in pixel coordinates (not normalized coordinates): a square in a
// landscape or portrait frame must remain square. The landmark envelope does
// not include the top of the hair; use the nose height plus a safety margin.
struct SquareCrop {
    int x = 0, y = 0, side = 0;
};

inline SquareCrop thumbnail_crop(uint32_t w, uint32_t h,
                                  const TrackedPersonView &p)
{
    if (!w || !h || !std::isfinite(p.bbox_left) ||
        !std::isfinite(p.bbox_right) || !std::isfinite(p.bbox_top) ||
        !std::isfinite(p.bbox_bottom) || p.bbox_right <= p.bbox_left ||
        p.bbox_bottom <= p.bbox_top)
        return {};
    const auto norm = [](float v) { return double(std::clamp(v, 0.0f, 1.0f)); };
    const double left = norm(p.bbox_left) * w, right = norm(p.bbox_right) * w;
    const double top = norm(p.bbox_top) * h, bottom = norm(p.bbox_bottom) * h;
    const double bw = right - left, bh = bottom - top;
    if (bw <= 0 || bh <= 0) return {};
    const double nose = std::isfinite(p.head_y) ? norm(p.head_y) * h : top;
    // Aim for head and upper body, allowing context above the landmarks.
    const double margin = std::max({2.0, bh * 0.18, bw * 0.16});
    const double target_top = std::min(top - margin, nose - 1.35 * margin);
    const double wanted_side = std::max({bw * 1.20, bh * 0.65,
                                         nose - target_top + margin});
    const int side = std::clamp(int(std::ceil(std::min(wanted_side,
                                    double(std::min(w, h))))), 1, int(std::min(w, h)));
    const int x = std::clamp(int(std::floor((left + right - side) / 2.0)),
                             0, int(w) - side);
    // Shift the square inward at the frame edges; do not pad or stretch it.
    // In a constrained square, keep the nose inside even with raised arms.
    const double y_target = std::max(target_top, nose + std::min(margin, side * 0.25) - side);
    const int y = std::clamp(int(std::floor(y_target)), 0, int(h) - side);
    return {x, y, side};
}

inline Thumbnail make_thumbnail(const uint8_t *rgba, uint32_t stride, uint32_t w,
                                uint32_t h, const TrackedPersonView &p)
{
    Thumbnail out{p.id, {}};
    if (!rgba || !w || !h || uint64_t(stride) < uint64_t(w) * 4)
        return out;
    const auto crop = thumbnail_crop(w, h, p);
    if (!crop.side) return out;
    out.rgba.resize(thumb_width * thumb_height * 4);
    // Bilinear sampling in the original square (pixel-center convention).
    // Clamp both neighbors to the crop so we never read outside it.
    struct Sample { int lo, hi; unsigned weight; };
    std::array<Sample, thumb_width> positions{};
    for (int i = 0; i < thumb_width; ++i) {
        const double pos = std::clamp((i + 0.5) * crop.side / thumb_width - 0.5,
                                      0.0, double(crop.side - 1));
        const int lo = int(pos);
        positions[i] = {lo, std::min(lo + 1, crop.side - 1),
                        unsigned(std::lround((pos - lo) * 256.0))};
    }
    // Separable filter: cache the two horizontal rows. Adjacent output
    // rows often reuse them; the vertical pass reads contiguous memory.
    using Row = std::array<uint16_t, thumb_width * 4>;
    Row row_a{}, row_b{};
    Row *top = &row_a, *bottom = &row_b;
    int top_index = -1, bottom_index = -1;
    const auto horizontal = [&](int y, Row &dst) {
        const auto *src = rgba + size_t(crop.y + y) * stride;
        for (int x = 0; x < thumb_width; ++x) {
            const auto sx = positions[x];
            const size_t a = size_t(crop.x + sx.lo) * 4;
            const size_t b = size_t(crop.x + sx.hi) * 4;
            for (int channel = 0; channel < 4; ++channel)
                dst[x * 4 + channel] = uint16_t(src[a + channel] * (256 - sx.weight) +
                                                 src[b + channel] * sx.weight);
        }
    };
    for (int y = 0; y < thumb_height; ++y) {
        const auto sy = positions[y];
        if (top_index != sy.lo) {
            if (bottom_index == sy.lo) {
                std::swap(top, bottom);
                std::swap(top_index, bottom_index);
            } else {
                horizontal(sy.lo, *top);
                top_index = sy.lo;
            }
        }
        if (sy.hi != sy.lo && bottom_index != sy.hi) {
            horizontal(sy.hi, *bottom);
            bottom_index = sy.hi;
        }
        const Row &lower = sy.hi == sy.lo ? *top : *bottom;
        auto *dst = out.rgba.data() + size_t(y) * thumb_width * 4;
        for (int i = 0; i < thumb_width * 4; ++i)
            dst[i] = uint8_t(((*top)[i] * (256 - sy.weight) + lower[i] * sy.weight + 32768) >> 16);
    }
    return out;
}

class State {
    mutable std::mutex mutex_;
    Snapshot snapshot_;
    std::deque<PreviewFrame> history_;
    uint64_t generation_ = 0;
    bool images_pending_ = true;

public:
    std::atomic_bool watching{false};
    std::atomic_uint64_t requested{0};

    void watch(bool on)
    {
        std::lock_guard<std::mutex> l(mutex_);
        if (watching.load() == on)
            return;
        watching.store(on);
        ++generation_;
        images_pending_ = true;
        history_.clear();
        snapshot_.images.reset();
        ++snapshot_.image_revision;
        if (!on) {
            snapshot_.people.clear();
            snapshot_.updated = 0;
        }
    }

    void reset()
    {
        std::lock_guard<std::mutex> l(mutex_);
        const auto rev = snapshot_.image_revision + 1;
        snapshot_ = {};
        snapshot_.image_revision = rev;
        ++generation_;
        history_.clear();
        images_pending_ = true;
        requested.store(0);
    }

    Snapshot read() const
    {
        std::lock_guard<std::mutex> l(mutex_);
        return snapshot_;
    }

    // The result is asynchronous: retain the already mapped input for a
    // possible membership change. No extra GPU readback or periodic portraits.
    void remember(const uint8_t *rgba, uint32_t stride, uint32_t w, uint32_t h,
                  uint64_t timestamp, uint64_t /*now*/)
    {
        if (!watching.load(std::memory_order_relaxed))
            return;
        uint64_t generation;
        {
            std::lock_guard<std::mutex> l(mutex_);
            if (!watching.load())
                return;
            generation = generation_;
        }
        auto frame = make_preview(rgba, stride, w, h, timestamp);
        if (frame.rgba.empty())
            return;
        std::lock_guard<std::mutex> l(mutex_);
        if (!watching.load() || generation != generation_)
            return;
        history_.push_back(std::move(frame));
        while (history_.size() > preview_history_limit)
            history_.pop_front();
    }

    void publish(const std::vector<TrackedPersonView> &people, uint64_t selected,
                 uint64_t now, uint64_t timestamp)
    {
        PreviewFrame frame;
        uint64_t generation;
        {
            std::lock_guard<std::mutex> l(mutex_);
            if (!watching.load())
                return;
            // The tracker supplies visible people sorted by persistent ID.
            // A replacement at the same count is also a membership change;
            // otherwise the panel could display the wrong person's portrait.
            bool changed = people.size() != snapshot_.people.size();
            if (!changed)
                for (size_t i = 0; i < people.size(); ++i)
                    if (people[i].id != snapshot_.people[i].id) { changed = true; break; }
            snapshot_.people = people;
            snapshot_.selected = selected;
            snapshot_.updated = now;
            if (changed) {
                images_pending_ = true;
                ++generation_; // Invalidate any thumbnail job for old membership.
                if (snapshot_.images) {
                    auto kept = std::make_shared<std::vector<Thumbnail>>();
                    for (const auto &thumb : *snapshot_.images)
                        if (std::any_of(people.begin(), people.end(), [&](const auto &p) { return p.id == thumb.id; }))
                            kept->push_back(thumb);
                    snapshot_.images = std::move(kept);
                    ++snapshot_.image_revision;
                }
            }
            while (!history_.empty() && history_.front().timestamp < timestamp)
                history_.pop_front();
            if (people.empty()) {
                if (snapshot_.images) { snapshot_.images.reset(); ++snapshot_.image_revision; }
                images_pending_ = true;
                if (!history_.empty() && history_.front().timestamp == timestamp)
                    history_.pop_front();
                return;
            }
            if (history_.empty() || history_.front().timestamp != timestamp)
                return; // Retry a pending refresh on the next matched result.
            if (!images_pending_) {
                history_.pop_front();
                return;
            }
            frame = std::move(history_.front());
            history_.pop_front(); // Keep later submitted frames for later results.
            generation = generation_;
        }
        auto images = std::make_shared<std::vector<Thumbnail>>();
        images->reserve(people.size());
        for (const auto &p : people)
            if (p.visible)
                images->push_back(make_thumbnail(frame.rgba.data(), frame.width * 4,
                                                 frame.width, frame.height, p));
        std::lock_guard<std::mutex> l(mutex_);
        if (!watching.load() || generation != generation_)
            return;
        snapshot_.images = std::move(images);
        ++snapshot_.image_revision;
        images_pending_ = false;
    }
};
} // namespace track_dock
