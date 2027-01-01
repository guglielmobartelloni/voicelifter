#include "Loopback.h"
#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
int main(void) {
    LBRing *r = malloc(sizeof *r); assert(r); lb_init(r);
    float a[4] = { .25f, -.5f, 1, -.125f }, x[4], y[4];
    lb_read(r, 10, x, 4); for (int i=0;i<4;i++) assert(x[i]==0);
    lb_write(r, 10, a, 4); lb_read(r, 10, x, 4); lb_read(r, 10, y, 4);
    for (int i=0;i<4;i++) assert(x[i]==a[i] && y[i]==a[i]);
    lb_write(r, 10 + LB_CAPACITY, a, 4); lb_read(r, 10, x, 4);
    for (int i=0;i<4;i++) assert(x[i]==0);
    lb_read(r, 10 + LB_CAPACITY, x, 4); for (int i=0;i<4;i++) assert(x[i]==a[i]);
    lb_read(r, 20 + LB_CAPACITY, x, 4); for (int i=0;i<4;i++) assert(x[i]==0);
    lb_invalidate(r); lb_read(r, 10 + LB_CAPACITY, x, 4);
    for (int i=0;i<4;i++) assert(x[i]==0);
    lb_write(r, 10 + LB_CAPACITY, a, 4); lb_read(r, 10 + LB_CAPACITY, x, 4);
    for (int i=0;i<4;i++) assert(x[i]==a[i]);
    free(r); puts("loopback tests passed"); return 0;
}
