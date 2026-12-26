// Included by NativeGuest.m for the GLaDiOS Mac test host only.
// Span helper recognition and the ARM64 call convention are from
// Ross Fisher's macos-on-ios-public (MIT). See ThirdParty.txt.
#import "SpanCaller.inc"

typedef struct {
    void *base;
    size_t length;
} DeckMapping;

__attribute__((used, noinline)) static DeckMapping DeckReserve(void *address, size_t length, int protection,
                                                               int flags, int fd, off_t offset,
                                                               uintptr_t caller, size_t roundedLength) {
    // Do not shorten normal mmap requests. Only these two known span helpers
    // consume the granted upper bound, and restore the original saved register.
    const size_t unit = 8ULL << 30;
    bool span = !address && fd == -1 && !offset && protection == (PROT_READ | PROT_WRITE) &&
                flags == (MAP_PRIVATE | MAP_ANON) && length >= unit && length % unit == 0 &&
                roundedLength == length && caller >= 60 && inside((void *)(caller - 60), 84) &&
                ShimReservationCaller(caller);
    size_t mapped = span ? length / 4 : length;
    void *base = guest_mmap(address, mapped, protection, flags, fd, offset);
    if (!span || base == MAP_FAILED) return (DeckMapping){base, 0};
    int saved = errno;
    LOG("[deck] reservation requested=%zuMiB granted=%zuMiB\n", length >> 20, mapped >> 20);
    errno = saved;
    return (DeckMapping){base, mapped};
}

#if defined(__arm64__)
__attribute__((naked)) static void *DeckGuestMap(void *address, size_t size, int protection, int flags,
                                                 int fd, off_t offset) {
    __asm__ volatile("stp x29, x30, [sp, #-16]!\n"
                     "mov x29, sp\n"
                     "mov x6, x30\n"
                     "mov x7, x19\n"
                     "bl _DeckReserve\n"
                     "cbz x1, 1f\n"
                     "mov x19, x1\n"
                     "1: ldp x29, x30, [sp], #16\n"
                     "ret\n");
}
#else
#define DeckGuestMap guest_mmap
#endif
