// What malloc has given out and not got back, for MemoryTests.swift: Swift's
// Glibc module leaves <malloc.h> out.
#pragma once

#include <stddef.h>
#ifdef __APPLE__
#include <malloc/malloc.h>
#else
#include <malloc.h>
#endif

static inline size_t malloc_in_use(void) {
#ifdef __APPLE__
    malloc_statistics_t s;
    malloc_zone_statistics(NULL, &s); // of all zones
    return s.size_in_use;
#else
    struct mallinfo2 m = mallinfo2();
    return m.uordblks + m.hblkhd; // from the heaps, and mapped alone
#endif
}
