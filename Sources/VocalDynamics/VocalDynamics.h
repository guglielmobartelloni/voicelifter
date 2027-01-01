#ifndef VOCAL_DYNAMICS_H
#define VOCAL_DYNAMICS_H
#include <stdint.h>
typedef struct VDState VDState;
VDState *vd_create(double sampleRate, uint32_t channels);
void vd_destroy(VDState *s);
void vd_reset(VDState *s);
void vd_set_controls(VDState *s, float gateDB, float compressionDB, float ceilingDB, int enabled);
float vd_take_gain_reduction(VDState *s);
void vd_process(VDState *s, const float *const *input, float *const *output, uint32_t frames);
#endif
