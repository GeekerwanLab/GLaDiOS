// SPDX-License-Identifier: GPL-3.0-only
#pragma once
#include <CoreFoundation/CoreFoundation.h>

// A desktop Unity player owns and releases the answer unconditionally.
// The iOS session has no desktop Dynamic Store. Provide an application
// name without requesting or exposing the user's device or account name.
static CFStringRef DeckCopyComputerName(CFTypeRef store, CFStringEncoding *encoding) CF_RETURNS_RETAINED;
static CFStringRef DeckCopyComputerName(CFTypeRef store, CFStringEncoding *encoding) {
    (void)store;
    if (encoding) *encoding = kCFStringEncodingUTF8;
    return CFStringCreateCopy(kCFAllocatorDefault, CFSTR("GLaDiOS"));
}
