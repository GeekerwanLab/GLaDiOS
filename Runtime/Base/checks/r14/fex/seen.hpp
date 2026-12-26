// SPDX-License-Identifier: GPL-3.0-only
// Marks only. A clear bit rules out *every* previously published PE range.
// No pointer, destination or negative result is cached. Reuse, removal,
// capacity refusal and collisions are allowed to cause extra full walks.
extern "C" {
alignas(64) uint64_t BcdSeen[4096] {};
}
static inline uint32_t BcdPageIndex(uint64_t Page) {
  return (Page ^ (Page >> 18)) & ((1u << 18)-1);
}
static void BcdPublishPages(uint64_t PeBase, uint64_t Size) {
  if (!Size) return;
  const uint64_t First=PeBase>>16;
  const uint64_t Last=(PeBase+(Size-1))>>16;
  if ((Size-1)>~uint64_t{0}-PeBase || Last-First >= (1u<<18)) {
    // Also bounds work on oversized and malformed inputs. Saturate.
    for (auto& Word : BcdSeen) __atomic_store_n(&Word, ~uint64_t{0}, __ATOMIC_RELEASE);
    return;
  }
  for (uint64_t P=First;P<=Last;++P) {
    const uint32_t I=BcdPageIndex(P);
    __atomic_fetch_or(&BcdSeen[I>>6], uint64_t{1}<<(I&63), __ATOMIC_RELEASE);
  }
}
