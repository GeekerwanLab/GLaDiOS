// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.

// Some iPads expose the real AGX child of the GPU's AppleARMIODevice
// with a different match category. Use the Metal registry ID, not a class
// name or a new iterator, to identify the device the game can render on.
static bool deckStrayRegistry;
void DeckEnableStrayRegistry(void) {
    deckStrayRegistry = true;
}

static BOOL deckMetalEntry(io_registry_entry_t entry) {
    if (!deckStrayRegistry || !macIdentity || !entry || isStandIn(entry)) return NO;
    uint64_t identifier = 0;
    return IORegistryEntryGetRegistryEntryID(entry, &identifier) == KERN_SUCCESS &&
           AKGPUIsMetalDevice(identifier);
}

static void deckMetalProperties(CFMutableDictionaryRef properties) {
    id<MTLDevice> device = MTLCreateSystemDefaultDevice();
    NSBundle *plugin = [NSBundle bundleForClass:device.class];
    NSString *name = plugin.executableURL.lastPathComponent;
    NSMutableDictionary *info = (__bridge NSMutableDictionary *)properties;
    [info addEntriesFromDictionary:AKGPUStandInProperties(device.name)];
    info[@"IOMatchCategory"] = @"IOAccelerator";
    if (name.length) info[@"MetalPluginName"] = name;
    // Unreal also uses the driver bundle as the key for its version query.
    if (plugin.bundleIdentifier.length) info[@"CFBundleIdentifier"] = plugin.bundleIdentifier;
}
