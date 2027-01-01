#include "VocalDynamics.h"
#include <assert.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
static void run(VDState *s, float *l, float *r, float *ol, float *or, int n) { const float *i[]={l,r}; float *o[]={ol,or}; vd_process(s,i,o,(uint32_t)n); }
static void check(double rate) {
    enum { N=48000 }; float *l=calloc(N,sizeof(float)), *r=calloc(N,sizeof(float)), *a=calloc(N,sizeof(float)), *b=calloc(N,sizeof(float)); assert(l&&r&&a&&b);
    VDState *s=vd_create(rate,2); assert(s);
    l[0]=.5f; r[0]=-.25f; run(s,l,r,a,b,256);
    for(int i=0;i<64;i++) assert(a[i]==0 && b[i]==0);
    assert(fabsf(a[64]-.5f)<1e-6f && fabsf(b[64]+.25f)<1e-6f);
    memset(l,0,N*sizeof(float)); memset(r,0,N*sizeof(float)); vd_reset(s);
    for(int i=0;i<N;i++){l[i]=.8f;r[i]=.4f;}
    /* A quiet signal must follow Gain even when it never reaches the ceiling. */
    for(int i=0;i<N;i++){l[i]=.1f;r[i]=.05f;}
    vd_set_controls(s,-96,0,-12,1); run(s,l,r,a,b,N);
    assert(fabsf(a[N-1] - .1f*powf(10.f,-12.f/20.f)) < 1e-5f);
    assert(fabsf(b[N-1] - .05f*powf(10.f,-12.f/20.f)) < 1e-5f);
    for(int i=0;i<N;i++){l[i]=.8f;r[i]=.4f;}
    vd_set_controls(s,-96,-24,-6,1); run(s,l,r,a,b,N);
    for(int i=10000;i<N;i++){ assert(fabsf(a[i]) <= .502f); assert(fabsf(a[i]-2*b[i])<1e-5f); }
    assert(vd_take_gain_reduction(s)>1); assert(vd_take_gain_reduction(s)==0);
    vd_set_controls(s,-96,-36,-36,0); run(s,l,r,a,b,N); assert(fabsf(a[N-1]-.8f)<1e-5f);
    vd_set_controls(s,-40,0,0,1); for(int i=0;i<N;i++){l[i]=r[i]=.001f;} run(s,l,r,a,b,N); assert(vd_take_gain_reduction(s)>5);
    vd_set_controls(s,-96,0,0,1); run(s,l,r,a,b,N); assert(fabsf(a[N-1]-.001f)<.0001f);
    memset(l,0,N*sizeof(float)); memset(r,0,N*sizeof(float)); run(s,l,r,a,b,N); assert(isfinite(a[N-1]) && fabsf(a[N-1])<1e-10f);
    vd_destroy(s); free(l);free(r);free(a);free(b);
}
int main(void) { check(44100);check(48000); puts("vocal dynamics tests passed"); }
