#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2027 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""Check the two Steam 3489700 layouts against the restored Wine allocator."""
from pathlib import Path
import subprocess
import sys
import tempfile


def main():
    source = (Path(sys.argv[1]) / "build/ntdll-unix/virtual_ios.c").read_text()
    helpers = []
    for name in ("ios_pool_parse_head_reserve", "ios_pool_hole_between", "ios_pool_code_cap"):
        signature = "static size_t " + name + "("
        assert source.count(signature) == 1, name
        start = source.index(signature)
        helpers.append(source[start:source.index("\n}", start) + 2])
    probe = "#include <assert.h>\n#include <stdlib.h>\n" + "\n".join(helpers) + r"""
#define CHECK(expr) assert(expr)
#define MB ((size_t)1 << 20)

int main(void)
{
    /* Stellar Blade, Steam 3489700. Reproduce the code-buffer requests
     * at two observed head positions. C and the free list can satisfy a
     * request separately, so these are only caps on a new pool carve. */
    {
        size_t reserve = ios_pool_parse_head_reserve("144");
        CHECK(reserve == 144 * MB);
        /* 498.8 MiB usable. The head has already crossed the gap. */
        CHECK(ios_pool_code_cap(508 * MB, 0xef20000, 0x300c000, 0xd8e8000, 0xe21c000, 48 * MB) == 128 * MB);
        CHECK(ios_pool_code_cap(508 * MB, 0xef20000, 0x300c000, 0xd8e8000, 0xe21c000, reserve) == 64 * MB);
        /* 664.4 MiB usable. A second 128 MiB carve crowded out image loads. */
        CHECK(ios_pool_code_cap(672 * MB, 0x15480000, 128 * MB, 0x18d74000, 0x19504000, 48 * MB) == 128 * MB);
        CHECK(ios_pool_code_cap(672 * MB, 0x15480000, 128 * MB, 0x18d74000, 0x19504000, reserve) == 32 * MB);
    }
    return 0;
}
"""
    with tempfile.TemporaryDirectory() as work:
        binary = Path(work) / "stellar-pool"
        subprocess.run(["xcrun", "--sdk", "macosx", "clang", "-std=c11", "-Wall", "-Wextra",
                        "-Werror", "-fsanitize=address,undefined", "-x", "c", "-", "-o", binary],
                       input=probe, text=True, check=True)
        subprocess.run([binary], check=True)
    print("PASS Stellar Blade pool headroom on both layouts")


if __name__ == "__main__":
    main()
