// SPDX-License-Identifier: GPL-3.0-only
#include <assert.h>
#include "GuestLink.h"
static GuestLinkSet carried;
static struct { uint64_t slide; } guest;
static const struct mach_header *guest_image_header(uint32_t index) {
    assert(!index);
    return (const struct mach_header *)(uintptr_t)0x100040000;
}
static const char *guest_image_name(uint32_t index) {
    assert(!index);
    return "/game/Main";
}
#include "DeckImageList.inc"

int main(void) {
    const uint32_t host = _dyld_image_count();
    guest.slide = 0x40000;
    assert(DeckImageCount() == host);
    assert(DeckImageHeader(0) == guest_image_header(0));
    assert(DeckImageName(0) == guest_image_name(0));
    assert(DeckImageSlide(0) == 0x40000);
    carried.count = 2;
    carried.libraries[0].path = "/game/A.dylib";
    carried.libraries[1].path = "/game/B.dylib";
    carried.libraries[0].image.header_address = 0x100000;
    carried.libraries[1].image.header_address = 0x200000;
    carried.libraries[0].slide = 0x4000;
    carried.libraries[1].slide = 0x8000;
    assert(DeckImageCount() == host + 2);
    for (uint32_t i = 1; i <= 2; i++) {
        assert(DeckImageName(i) == carried.libraries[i - 1].path);
        assert((uintptr_t)DeckImageHeader(i) == 0x104000 * i);
        assert(DeckImageSlide(i) == 0x4000 * i);
    }
    for (uint32_t i = 1; i < host; i++) {
        assert(DeckImageName(i + 2) == _dyld_get_image_name(i));
        assert(DeckImageHeader(i + 2) == _dyld_get_image_header(i));
        assert(DeckImageSlide(i + 2) == _dyld_get_image_vmaddr_slide(i));
    }
    assert(!DeckImageName(host + 2));
    assert(!DeckImageHeader(UINT32_MAX));
    assert(!DeckImageSlide(UINT32_MAX));
    puts("PASS: guest module counts, paths, headers, slides and native tail");
}
