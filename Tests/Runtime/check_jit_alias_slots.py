# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""Run restored Wine alias accessors against a linear oracle, including slot reuse."""
from pathlib import Path
import subprocess
import sys
import tempfile

source = (Path(sys.argv[1]) / "build/ntdll-unix/virtual_ios.c").read_text()


def function(signature):
    start = source.index(signature)
    return source[start:source.index("\n}", start) + 2]


declarations = source[source.index("#define IOS_JIT_MAX_ANON_ALIASES"):source.index("void ios_jit_anon_alias_note_write(")]
add = function("static int ios_jit_anon_alias_add_pair(")
assert add.index("pthread_mutex_lock(") < add.index("ios_alias_index_add(") < add.index("__atomic_store_n( &ios_alias_generation[idx]")
parts = [declarations, add, function("int ios_jit_anon_alias_add("), function("void ios_jit_anon_alias_set_rx("),
         function("int ios_jit_anon_alias_find_cover("), function("int ios_jit_anon_alias_overlaps("),
         function("static int ios_jit_anon_alias_lookup_span("),
         function("uintptr_t ios_jit_anon_alias_lookup(uintptr_t fault_addr)"),
         function("uintptr_t ios_jit_anon_alias_lookup_rx(uintptr_t fault_addr)"),
         function("void ios_jit_anon_alias_note_write(")]
with tempfile.TemporaryDirectory() as folder:
    path = Path(__file__).with_name("JITAliasSlots.c")
    (Path(folder) / "jit_alias.h").write_text("\n".join(parts))
    exe = Path(folder) / "alias"
    for sanitizers in ("address,undefined", "thread"):
        subprocess.run(["xcrun", "clang", "-std=gnu11", "-O1", "-g", "-Wall", "-Wextra", "-Werror",
                        "-fsanitize=" + sanitizers, "-fno-sanitize-recover=all", "-pthread", "-I", folder, path, "-o", exe],
                       check=True)
        subprocess.run([exe], check=True, timeout=60)
