#include "kipimo_ring.h"
#include <stdatomic.h>
#include <stdlib.h>

struct kp_ring {
    float *buf;              // cap frames * 2 floats
    size_t cap;
    _Atomic size_t w, r;     // frame counters (wrap via modulo)
};

kp_ring *kp_ring_create(size_t frames) {
    kp_ring *ring = calloc(1, sizeof *ring);
    if (!ring) return NULL;
    ring->buf = calloc(frames * 2, sizeof(float));
    if (!ring->buf) { free(ring); return NULL; }
    ring->cap = frames;
    return ring;
}

void kp_ring_destroy(kp_ring *ring) {
    if (!ring) return;
    free(ring->buf);
    free(ring);
}

static size_t space(kp_ring *ring, size_t *w_out) {
    size_t w = atomic_load_explicit(&ring->w, memory_order_relaxed);
    size_t r = atomic_load_explicit(&ring->r, memory_order_acquire);
    *w_out = w;
    return ring->cap - (w - r);
}

size_t kp_ring_write_interleaved(kp_ring *ring, const float *in, size_t frames, unsigned channels) {
    size_t w, free_frames = space(ring, &w);
    if (frames > free_frames) frames = free_frames;
    for (size_t i = 0; i < frames; i++) {
        size_t at = ((w + i) % ring->cap) * 2;
        float l = in[i * channels];
        ring->buf[at] = l;
        ring->buf[at + 1] = channels > 1 ? in[i * channels + 1] : l;
    }
    atomic_store_explicit(&ring->w, w + frames, memory_order_release);
    return frames;
}

size_t kp_ring_write_planar(kp_ring *ring, const float *left, const float *right, size_t frames) {
    size_t w, free_frames = space(ring, &w);
    if (frames > free_frames) frames = free_frames;
    if (!right) right = left;
    for (size_t i = 0; i < frames; i++) {
        size_t at = ((w + i) % ring->cap) * 2;
        ring->buf[at] = left[i];
        ring->buf[at + 1] = right[i];
    }
    atomic_store_explicit(&ring->w, w + frames, memory_order_release);
    return frames;
}

size_t kp_ring_read(kp_ring *ring, float *out, size_t max_frames) {
    size_t r = atomic_load_explicit(&ring->r, memory_order_relaxed);
    size_t w = atomic_load_explicit(&ring->w, memory_order_acquire);
    size_t n = w - r;
    if (n > max_frames) n = max_frames;
    for (size_t i = 0; i < n; i++) {
        size_t at = ((r + i) % ring->cap) * 2;
        out[i * 2] = ring->buf[at];
        out[i * 2 + 1] = ring->buf[at + 1];
    }
    atomic_store_explicit(&ring->r, r + n, memory_order_release);
    return n;
}

void kp_ring_clear(kp_ring *ring) {
    // Only call from the reader side.
    atomic_store_explicit(&ring->r, atomic_load_explicit(&ring->w, memory_order_acquire), memory_order_release);
}
