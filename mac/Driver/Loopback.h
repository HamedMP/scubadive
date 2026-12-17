// Fixed-size sample timeline shared by the device's input and output streams.
#pragma once
#include <stdatomic.h>
#include <stdint.h>
#include <string.h>

enum { SampleRate = 48000, FrameBytes = 8, Delay = 2048, Capacity = 16384 };
_Static_assert(ATOMIC_LLONG_LOCK_FREE == 2, "Audio thread requires lock-free 64-bit atomics");
_Static_assert(2 * sizeof(float) == FrameBytes, "Expected two Float32 channels");

// One mixer writes. The input callback may run concurrently. A slot is valid
// only for its absolute sample time. Lost writes and old turns produce silence.
typedef struct {
    _Atomic uint64_t stamp;
    _Atomic uint64_t stereo;
} Slot;

static Slot timeline[Capacity];

static void clearTimeline(void) {
    for (unsigned i = 0; i < Capacity; ++i) {
        timeline[i].stamp = 0;
        timeline[i].stereo = 0;
    }
}

static void writeFrames(int64_t start, uint32_t count, const void *input) {
    const unsigned char *src = input;
    for (uint32_t i = 0; i < count; ++i) {
        const int64_t frame = start + i;
        if (frame < 0) continue;
        Slot *slot = &timeline[frame % Capacity];
        uint64_t bits;
        memcpy(&bits, src + FrameBytes * i, FrameBytes);
        // Invalidate before replacing either channel. Sequentially consistent
        // loads/stores make a racing read resolve to one stereo pair or zero.
        slot->stamp = 0;
        slot->stereo = bits;
        slot->stamp = (uint64_t)frame + 1;
    }
}

static void readFrames(int64_t start, uint32_t count, void *output) {
    unsigned char *dst = output;
    for (uint32_t i = 0; i < count; ++i) {
        const int64_t frame = start + i - Delay;
        uint64_t bits = 0;
        if (frame >= 0) {
            Slot *slot = &timeline[frame % Capacity];
            const uint64_t expected = (uint64_t)frame + 1;
            if (slot->stamp == expected) {
                bits = slot->stereo;
                if (slot->stamp != expected) bits = 0;
            }
        }
        memcpy(dst + FrameBytes * i, &bits, FrameBytes);
    }
}
