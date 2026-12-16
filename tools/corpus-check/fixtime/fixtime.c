// LD_PRELOAD shim: freeze the wall clock at FIXTIME (epoch seconds) so CMS signingTime is reproducible.
// Lets determinism.sh compare whole signed trees byte for byte (RSA signatures are deterministic).
// Build: gcc -shared -fPIC -O2 -o .ios-cache/fixtime.so tools/corpus-check/fixtime/fixtime.c
#define _GNU_SOURCE
#include <stdlib.h>
#include <sys/time.h>
#include <time.h>
static time_t fixed(void) { const char* s = getenv("FIXTIME"); return s ? (time_t)atoll(s) : (time_t)1765800000; }
time_t time(time_t* t) { time_t v = fixed(); if (t) *t = v; return v; }
int gettimeofday(struct timeval* tv, void* tz) { (void)tz; if (tv) { tv->tv_sec = fixed(); tv->tv_usec = 0; } return 0; }
int clock_gettime(clockid_t id, struct timespec* ts) {
    if (id == CLOCK_REALTIME || id == CLOCK_REALTIME_COARSE) { ts->tv_sec = fixed(); ts->tv_nsec = 0; return 0; }
    extern int __clock_gettime(clockid_t, struct timespec*); return __clock_gettime(id, ts);
}
