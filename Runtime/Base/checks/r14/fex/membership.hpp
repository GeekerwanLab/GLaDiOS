// SPDX-License-Identifier: GPL-3.0-only
// A hint for the *membership* (page,address), not a translation or a pointer.
// The full page number follows from Address for the common same-page case.
// If a block touches multiple pages all other page associations are inserted
// into the authoritative tree normally. Existing LookupCache lock discipline.
struct alignas(64) BcdMembership {
  static constexpr unsigned Order = 13;
  struct alignas(16) Row { uint64_t First, Second; };
  Row Table[1u << Order] {};
  static constexpr unsigned Index(uint64_t A) {
    return static_cast<unsigned>((A * 0x9e3779b97f4a7c15ULL) >> (64 - Order));
  }
  void Forget(uint64_t A, uint64_t Page) {
    if ((A >> 12) != Page) return;
    Row& R = Table[Index(A)];
    if (R.First == A) R.First = 0;
    if (R.Second == A) R.Second = 0;
  }
  void Reset() { for (Row& R : Table) R = {}; }
  template<class ReverseMap>
  bool Register(ReverseMap& Reverse, uint64_t A, uint64_t Page) {
    if (!A || (A >> 12) != Page) {
      Reverse[Page].insert(A);
      return true;
    }
    Row& R = Table[Index(A)];
    if (R.First == A || R.Second == A) return false;
    Reverse[Page].insert(A);
    if (R.First) R.Second = R.First;
    R.First = A;
    return true;
  }
};
static_assert(sizeof(BcdMembership) == 128 * 1024);
