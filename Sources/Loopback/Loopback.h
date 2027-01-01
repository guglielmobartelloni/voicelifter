#ifndef LOOPBACK_H
#define LOOPBACK_H
#include <stdatomic.h>
#include <stdint.h>
#include <stddef.h>
/* Single writer, arbitrary concurrent readers. Storage is allocated before I/O. */
#define LB_CAPACITY 16384u
#define LB_EMPTY UINT64_MAX
typedef struct { _Atomic uint64_t stamp; _Atomic uint64_t epoch; _Atomic uint32_t bits; } LBSlot;
typedef struct { _Atomic uint64_t epoch; LBSlot slots[LB_CAPACITY]; } LBRing;
void lb_init(LBRing *ring);
/* Invalidate at transport restart, even while readers are active. */
void lb_invalidate(LBRing *ring);
void lb_write(LBRing *ring, uint64_t frame, const float *samples, size_t count);
void lb_read(const LBRing *ring, uint64_t frame, float *samples, size_t count);
#endif
