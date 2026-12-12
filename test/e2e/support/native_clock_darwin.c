// Test-only interposition. Change the calendar seen by the worker VM and
// embedded Rust libraries while leaving the host and elapsed clocks alone.
#include <dlfcn.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <sys/time.h>
#include <time.h>

static int64_t offset;
static _Atomic uint8_t veil_wall_observed;

__attribute__((visibility("default")))
uint8_t xveil_test_veil_wall_observed(void) {
    return atomic_load_explicit(&veil_wall_observed, memory_order_relaxed);
}

static void record_veil_wall_read(const void *caller) {
    if (!offset || xveil_test_veil_wall_observed()) return;
    Dl_info image;
    if (dladdr(caller, &image) && image.dli_fname &&
        strstr(image.dli_fname, "libveilclient_ffi")) {
        atomic_store_explicit(&veil_wall_observed, 1, memory_order_relaxed);
    }
}

__attribute__((constructor))
static void read_offset(void) {
    if (strcmp(getprogname(), "flutter_tester") != 0) return;
    const char *value = getenv("XVEIL_TEST_NATIVE_CLOCK_OFFSET");
    if (value) offset = strtoll(value, NULL, 10);
}

static int offset_clock_gettime(clockid_t clock, struct timespec *stamp) {
    int result = clock_gettime(clock, stamp);
    if (result == 0 && clock == CLOCK_REALTIME) {
        record_veil_wall_read(__builtin_return_address(0));
        stamp->tv_sec += offset;
    }
    return result;
}

static uint64_t offset_clock_gettime_nsec_np(clockid_t clock) {
    uint64_t now = clock_gettime_nsec_np(clock);
    if (now && clock == CLOCK_REALTIME) {
        record_veil_wall_read(__builtin_return_address(0));
        return now + offset * INT64_C(1000000000);
    }
    return now;
}

static int offset_gettimeofday(struct timeval *stamp, void *zone) {
    int result = gettimeofday(stamp, zone);
    if (result == 0 && stamp) {
        record_veil_wall_read(__builtin_return_address(0));
        stamp->tv_sec += offset;
    }
    return result;
}

#define INTERPOSE(function, replacement) \
    __attribute__((used)) static const struct { const void *new; const void *old; } \
    interpose_##function __attribute__((section("__DATA,__interpose"))) = { \
        (const void *)(replacement), (const void *)(function) };
INTERPOSE(clock_gettime, offset_clock_gettime)
INTERPOSE(clock_gettime_nsec_np, offset_clock_gettime_nsec_np)
INTERPOSE(gettimeofday, offset_gettimeofday)
