// SPDX-License-Identifier: MIT
// Only copied into the temporary System Trace fixture.
package conn

/*
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <time.h>

// Darwin's Go trace M uses pthread_self, Instruments uses the kernel TID.
// Register each observed native thread once, without pinning goroutines.
static uint64_t pairedClock(void) {
    static _Thread_local int seen;
    if (!seen) {
        uint64_t tid;
        if (pthread_threadid_np(NULL, &tid) != 0) return 0;
        fprintf(stderr, "native %llu %llu\n",
                (unsigned long long)(uintptr_t)pthread_self(), (unsigned long long)tid);
        seen = 1;
    }
    return clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
}
*/
import "C"

func SystemClock() uint64 {
	return uint64(C.pairedClock())
}
