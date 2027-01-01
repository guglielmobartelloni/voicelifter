#include "VocalDynamics.h"
#include <math.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

/* Independent approximation: public descriptions establish topology, not curves or times. */
struct VDState {
    double rate; uint32_t channels, pos;
    float delay[2][64], envelope, gain, limiter; uint32_t limiterHold;
    float desired, limit, reduction; uint32_t controlTick;
    float gate, comp, ceiling, enabled;
    _Atomic float targetGate, targetComp, targetCeiling;
    _Atomic int targetEnabled;
    _Atomic float peakReduction;
};
static float clampf(float x, float a, float b) { return fminf(b, fmaxf(a, isfinite(x) ? x : a)); }
static float dbamp(float db) { return powf(10.f, db * .05f); }
VDState *vd_create(double rate, uint32_t channels) {
    if (!isfinite(rate) || rate < 8000 || rate > 384000 || channels < 1 || channels > 2) return NULL;
    VDState *s = calloc(1, sizeof(*s)); if (!s) return NULL;
    s->rate = rate; s->channels = channels; s->gain = s->limiter = s->desired = s->limit = 1;
    s->gate = -96; s->enabled = 1;
    atomic_init(&s->targetGate, -96); atomic_init(&s->targetComp, 0);
    atomic_init(&s->targetCeiling, 0); atomic_init(&s->targetEnabled, 1);
    atomic_init(&s->peakReduction, 0); return s;
}
void vd_destroy(VDState *s) { free(s); }
void vd_reset(VDState *s) { if (!s) return; memset(s->delay, 0, sizeof(s->delay)); s->pos=0; s->envelope=0; s->gain=s->limiter=1; s->limiterHold=0; s->desired=s->limit=1; s->reduction=0; s->controlTick=0; atomic_store(&s->peakReduction, 0); }
void vd_set_controls(VDState *s, float gate, float comp, float ceiling, int enabled) {
    if (!s) return; atomic_store(&s->targetGate, clampf(gate,-96,0)); atomic_store(&s->targetComp,clampf(comp,-36,0));
    atomic_store(&s->targetCeiling,clampf(ceiling,-36,0)); atomic_store(&s->targetEnabled,!!enabled);
}
float vd_take_gain_reduction(VDState *s) { return s ? atomic_exchange(&s->peakReduction,0) : 0; }
void vd_process(VDState *s, const float *const *in, float *const *out, uint32_t n) {
    if (!s || !in || !out) return;
    const float gate=atomic_load(&s->targetGate), comp=atomic_load(&s->targetComp), ceiling=atomic_load(&s->targetCeiling);
    const int enabled=atomic_load(&s->targetEnabled);
    const float smooth=1.f-expf(-1.f/(.01f*(float)s->rate));
    const float attack=1.f-expf(-1.f/(.001f*(float)s->rate));
    /* Approximate release only: a public user observation reports ~350 ms to
       two-thirds recovery at heavy compression (Gearspace post 19, 2023). */
    const float releaseFast=1.f-expf(-1.f/(.18f*(float)s->rate));
    const float releaseSlow=1.f-expf(-1.f/(.32f*(float)s->rate));
    float peak=0;
    for (uint32_t i=0;i<n;i++) {
        s->gate += smooth*(gate-s->gate); s->comp += smooth*(comp-s->comp); s->ceiling += smooth*(ceiling-s->ceiling); s->enabled += smooth*((float)enabled-s->enabled);
        float x[2]={0,0}, level=0;
        for (uint32_t c=0;c<s->channels;c++) { x[c]=in[c] && isfinite(in[c][i]) ? in[c][i] : 0; level=fmaxf(level,fabsf(x[c])); }
        float rel = s->envelope > .25f ? releaseSlow : releaseFast;
        s->envelope += (level>s->envelope ? attack : rel)*(level-s->envelope);
        /* Update the expensive static curve every 16 samples; the detector and
           all gain ramps still run per sample. */
        if ((s->controlTick++ & 15u) == 0) {
            float db=20.f*log10f(fmaxf(s->envelope,1e-12f));
            float amount=-s->comp/36.f, threshold=-30.f*amount, ratio=1.f+5.f*amount;
            float over=db-threshold, knee=6.f, soft;
            if (over <= -knee*.5f) soft=0; else if (over >= knee*.5f) soft=over; else { float t=over+knee*.5f; soft=t*t/(2.f*knee); }
            float cr=soft*(1.f-1.f/ratio);
            float gr=0;
            if (s->gate > -95.9f) { float below=s->gate-db; if (below>0) gr=fminf(72.f, below*below/(below+6.f)*1.5f); }
            s->reduction=fmaxf(0,cr+gr);
            float makeup=(-threshold)*(1.f-1.f/ratio)*.65f;
            s->desired=dbamp(clampf(makeup-s->reduction,-100,24));
            s->limit=dbamp(s->ceiling);
        }
        peak=fmaxf(peak,s->reduction*s->enabled);
        s->gain += (s->desired < s->gain ? attack : rel)*(s->desired-s->gain);
        float limit=s->limit;
        /* Output Gain acts as both trim and ceiling in this approximation. */
        float needed = fminf(1.f, limit / fmaxf(level * s->gain * limit, 1e-20f));
        if (needed < s->limiter) { s->limiter=needed; s->limiterHold=64; }
        else if (s->limiterHold) s->limiterHold--;
        else s->limiter += releaseFast*(1.f-s->limiter);
        for (uint32_t c=0;c<s->channels;c++) {
            float dry=s->delay[c][s->pos]; s->delay[c][s->pos]=x[c];
            float wet=dry*s->gain*limit*s->limiter; wet=fmaxf(-limit,fminf(limit,wet));
            out[c][i]=dry+(wet-dry)*s->enabled;
        }
        s->pos=(s->pos+1)&63;
    }
    float old=atomic_load(&s->peakReduction);
    while (old<peak && !atomic_compare_exchange_weak(&s->peakReduction,&old,peak)) {}
}

struct ALState {
    uint32_t channels, windowSize, samples, quietWindows;
    float sum, speechPower, targetGain, gain, limiter;
    float raise, lower, release;
    _Atomic int enabled;
    int wasEnabled;
};

ALState *al_create(double rate, uint32_t channels) {
    if (!isfinite(rate) || rate < 8000 || rate > 384000 || channels < 1 || channels > 2) return NULL;
    ALState *state = calloc(1, sizeof(*state));
    if (!state) return NULL;
    state->channels = channels;
    state->windowSize = (uint32_t)(rate * 0.02);
    state->raise = (float)-expm1(-1.0 / (rate * 0.35));
    state->lower = (float)-expm1(-1.0 / (rate * 0.12));
    state->release = (float)-expm1(-1.0 / (rate * 0.065));
    atomic_init(&state->enabled, 0);
    al_reset(state);
    return state;
}

void al_destroy(ALState *state) { free(state); }

void al_reset(ALState *state) {
    state->samples = state->quietWindows = 0;
    state->sum = state->speechPower = 0;
    state->gain = state->targetGain = state->limiter = 1;
    state->wasEnabled = 0;
}

void al_set_enabled(ALState *state, int enabled) {
    atomic_store_explicit(&state->enabled, enabled != 0, memory_order_relaxed);
}

void al_process(ALState *state, const float *const *input, float *const *output, uint32_t frames) {
    const int enabled = atomic_load_explicit(&state->enabled, memory_order_relaxed);
    const float maxGain = 15.848932f;     /* +24 dB */
    const float activityFloor = 3.162278e-6f; /* -55 dBFS mean square */
    const float peakCeiling = 0.891251f; /* -1 dBFS sample peak */
    if (!enabled && !state->wasEnabled) {
        for (uint32_t channel = 0; channel < state->channels; channel++) {
            if (input[channel] != output[channel]) {
                memmove(output[channel], input[channel], frames * sizeof(float));
            }
        }
        return;
    }

    for (uint32_t frame = 0; frame < frames; frame++) {
        const float left = isfinite(input[0][frame]) ? input[0][frame] : 0;
        const float right = state->channels == 2 ? (isfinite(input[1][frame]) ? input[1][frame] : 0) : left;
        const float peak = fmaxf(fabsf(left), fabsf(right));
        if (enabled) {
            const float detector = fminf(peak, 1);
            state->sum += detector * detector;
            if (++state->samples == state->windowSize) {
                const float power = state->sum / (float)state->windowSize;
                state->sum = 0;
                state->samples = 0;
                if (power >= activityFloor) {
                    const float prior = state->speechPower;
                    const float coefficient = power > prior ? 0.23f : 0.07f;
                    state->speechPower = prior > 0 ? prior + coefficient * (power - prior) : power;
                    state->quietWindows = 0;
                    state->targetGain = clampf(0.1f / sqrtf(state->speechPower), 1, maxGain);
                } else if (state->quietWindows < 20 && ++state->quietWindows == 20) {
                    state->speechPower = 0;
                    state->targetGain = 1;
                }
            }
        }
        const float targetGain = enabled ? state->targetGain : 1;
        const float coefficient = targetGain > state->gain ? state->raise : state->lower;
        state->gain += coefficient * (targetGain - state->gain);
        const float ceiling = enabled ? peakCeiling : fmaxf(peakCeiling, peak);
        const float limit = fminf(1, ceiling / fmaxf(peak * state->gain, 1e-12f));
        if (limit < state->limiter) state->limiter = limit;
        else state->limiter = fminf(limit, state->limiter + state->release * (1 - state->limiter));
        const float gain = state->gain * state->limiter;
        output[0][frame] = left * gain;
        if (state->channels == 2) output[1][frame] = right * gain;
    }
    if (!enabled && fabsf(state->gain - 1) < 0.001f && state->limiter > 0.999f) al_reset(state);
    else state->wasEnabled = 1;
}
