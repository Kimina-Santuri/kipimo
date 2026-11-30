// Lock-free SPSC ring of interleaved stereo float frames. Writer: the Core Audio IOProc. Reader: the analysis thread.
#pragma once
#include <stddef.h>

typedef struct kp_ring kp_ring;

kp_ring *kp_ring_create(size_t frames);
void kp_ring_destroy(kp_ring *ring);
// Writes stereo frames; drops what doesn't fit (the reader fell behind). Returns frames written.
size_t kp_ring_write_interleaved(kp_ring *ring, const float *lr, size_t frames, unsigned channels);
size_t kp_ring_write_planar(kp_ring *ring, const float *left, const float *right, size_t frames);
// Reads up to max_frames interleaved stereo frames into out. Returns frames read.
size_t kp_ring_read(kp_ring *ring, float *out, size_t max_frames);
void kp_ring_clear(kp_ring *ring);
