// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7. See legal/LICENSE-EXCEPTION.md.
#pragma once
#include "Interface/Core/CPUBackend.h"
#include "Interface/Core/Dispatcher/Dispatcher.h"
#include "Interface/Core/LookupCache.h"
#include <algorithm>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <vector>

// The pinned emitter ends each block with a 64-bit reference to
// the per-process exit linker. Normalize only that reference. Preserve all
// other instructions, padding, relocations, guest RIPs and offsets.
static void writeFEXImage(const uint8_t* start, size_t bytes, uint64_t linker, const FEXCore::GuestToHostMap& map) {
    using Backend = FEXCore::CPU::CPUBackend;
    auto require = [](bool ok) {
        if (!ok) {
            std::fputs("Invalid FEX JIT image or short write\n", stderr);
            std::exit(2);
        }
    };
    std::vector<uint8_t> copy(start, start + bytes);
    for (size_t i = 0; i < bytes;) {
        Backend::JITCodeHeader header;
        Backend::JITCodeTail tail;
        require(bytes - i >= sizeof(header) + sizeof(linker) + sizeof(tail));
        memcpy(&header, copy.data() + i, sizeof(header));
        size_t offset = header.OffsetToBlockTail;
        require(offset >= sizeof(header) + sizeof(linker) && offset <= bytes - i - sizeof(tail));
        memcpy(&tail, copy.data() + i + offset, sizeof(tail));
        require(tail.Size >= offset + sizeof(tail) && tail.Size <= bytes - i && tail.Size % 16 == 0);
        auto* location = copy.data() + i + offset - sizeof(linker);
        if (memcmp(location, &linker, sizeof(linker))) {
            require(offset >= sizeof(header) + sizeof(linker) + 4);
            location -= 4;
        }
        require(!memcmp(location, &linker, sizeof(linker)));
        memset(location, 0, sizeof(linker));
        i += tail.Size;
    }
    auto word = [&](uint64_t v) { require(fwrite(&v, sizeof(v), 1, stdout) == 1); };
    word(bytes);
    require(fwrite(copy.data(), 1, bytes, stdout) == bytes);
    // Include the actual published entry mappings and both directions of
    // page registration. Hash table iteration order is not significant.
    std::vector<uint64_t> addresses;
    for (auto& [address, entry] : map.BlockList) addresses.push_back(address);
    std::sort(addresses.begin(), addresses.end());
    word(addresses.size());
    for (auto address : addresses) {
        const auto& entry = map.BlockList.at(address);
        const auto offset = entry.HostCode - reinterpret_cast<uint64_t>(start);
        require(offset < bytes);
        word(address);
        word(offset);
        word(entry.CodePages.size());
        for (auto page : entry.CodePages) word(page);
    }
    word(map.CodePages.size());
    for (const auto& [page, entries] : map.CodePages) {
        word(page);
        word(entries.size());
        for (auto address : entries) word(address);
    }
}
