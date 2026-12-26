// SPDX-License-Identifier: GPL-3.0-only
// dyld owns the system images. GuestLink owns the guest's executable and
// libraries. Give a guest enumerating its modules the same paths, headers
// and slides that its dladdr calls see. Preserve all system images and
// their relative ordering. Only the guest's imported functions use this.
#include <mach-o/dyld.h>

static uint32_t DeckImageCount(void) {
    uint32_t count = _dyld_image_count();
    return count <= UINT32_MAX - carried.count ? count + (uint32_t)carried.count : UINT32_MAX;
}

static const struct mach_header *DeckImageHeader(uint32_t index) {
    if (!index) return guest_image_header(0);
    if (index > carried.count) return _dyld_get_image_header(index - (uint32_t)carried.count);
    const GuestLibrary *lib = &carried.libraries[index - 1];
    return (const struct mach_header *)(uintptr_t)(lib->image.header_address + lib->slide);
}

static const char *DeckImageName(uint32_t index) {
    if (!index) return guest_image_name(0);
    if (index > carried.count) return _dyld_get_image_name(index - (uint32_t)carried.count);
    return carried.libraries[index - 1].path;
}

static intptr_t DeckImageSlide(uint32_t index) {
    if (!index) return (intptr_t)guest.slide;
    if (index > carried.count) return _dyld_get_image_vmaddr_slide(index - (uint32_t)carried.count);
    return (intptr_t)carried.libraries[index - 1].slide;
}
