#include "Loopback.h"
#include <string.h>
void lb_init(LBRing *r) {
    atomic_init(&r->epoch, 1);
    for (size_t i = 0; i < LB_CAPACITY; ++i) {
        atomic_init(&r->slots[i].stamp, LB_EMPTY);
        atomic_init(&r->slots[i].bits, 0);
        atomic_init(&r->slots[i].epoch, 0);
    }
}
void lb_invalidate(LBRing *r) { atomic_fetch_add_explicit(&r->epoch, 1, memory_order_seq_cst); }
void lb_write(LBRing *r, uint64_t frame, const float *input, size_t count) {
    uint64_t epoch = atomic_load_explicit(&r->epoch, memory_order_seq_cst);
    for (size_t i = 0; i < count; ++i) {
        uint64_t t = frame + i;
        if (t == LB_EMPTY) continue;
        LBSlot *s = &r->slots[t % LB_CAPACITY];
        uint32_t bits; memcpy(&bits, &input[i], sizeof bits);
        atomic_store_explicit(&s->stamp, LB_EMPTY, memory_order_seq_cst);
        atomic_store_explicit(&s->bits, bits, memory_order_seq_cst);
        atomic_store_explicit(&s->epoch, epoch, memory_order_seq_cst);
        atomic_store_explicit(&s->stamp, t, memory_order_seq_cst);
    }
}
void lb_read(const LBRing *r, uint64_t frame, float *output, size_t count) {
    for (size_t i = 0; i < count; ++i) {
        uint64_t t = frame + i;
        const LBSlot *s = &r->slots[t % LB_CAPACITY];
        uint64_t epoch = atomic_load_explicit(&r->epoch, memory_order_seq_cst);
        uint64_t before = atomic_load_explicit(&s->stamp, memory_order_seq_cst);
        uint64_t slot_epoch = atomic_load_explicit(&s->epoch, memory_order_seq_cst);
        uint32_t bits = atomic_load_explicit(&s->bits, memory_order_seq_cst);
        uint64_t after = atomic_load_explicit(&s->stamp, memory_order_seq_cst);
        output[i] = 0;
        if (t != LB_EMPTY && before == t && after == t && slot_epoch == epoch && atomic_load_explicit(&r->epoch, memory_order_seq_cst) == epoch) memcpy(&output[i], &bits, sizeof bits);
    }
}
