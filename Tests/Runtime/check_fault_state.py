# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""Run the restored iOS register and sub-floor paths on the Mac, without a guest."""
from pathlib import Path
import subprocess
import sys
import tempfile

native = Path(sys.argv[1]).resolve()
wine = native / "build/ntdll-unix"
host = native / "tests/host"
source = (wine / "signal_arm64_ios.c").read_text()

# Older releases have no high-page support. Never silently skip a partial
# integration, even when the feature is not required by the caller.
high_files = [wine / name for name in ("DeckHighVA.h", "DeckHighVAWine.h", "DeckHighVAFault.h")]
high_files.extend(host / name for name in ("check-high-va.py", "HighVA.c", "HighVAFault.c", "HighVAWine.c"))
vm = (wine / "virtual_ios.c").read_text()
fixture = host / "check-self-write.py"
self_write = fixture.read_text() if fixture.is_file() else ""
high_va = any("DeckHighVA" in part or "deck_va_" in part for part in (source, vm, self_write))
if high_va or any(p.exists() for p in high_files) or "--require-high-va" in sys.argv[2:]:
    complete = (all(p.is_file() for p in high_files)
                and '#include "DeckHighVAFault.h"' in source
                and 'deck_va_mach(thread, &state, sf_peb,' in source
                and 'deck_va_fault(ctx, peb,' in source
                and '#include "DeckHighVAWine.h"' in vm
                and 'deck_va_retry(' in vm
                and 'deck_va_copy(' in self_write)
    if not complete:
        raise RuntimeError("高地址运行时或测试不完整。 Incomplete high VA runtime or host tests")
    subprocess.run([sys.executable, "-B", host / "check-high-va.py"], check=True)


def section(first, last):
    start = source.index(first)
    return source[start:source.index(last, start)]


def function(signature):
    start = source.rindex("\nstatic " + signature) + 1
    return source[start:source.index("\n}\n", start) + 3]


assert '&neon_state, ios_fault_neon_get( &neon ), req->exception,' in source
assert 'ios_subfloor_service( context, siginfo->si_addr, "segv", ios_jit_current_peb(), NULL )' in source
assert 'const int have_neon = (insn & (1u << 26)) && ios_fault_neon_get( &neon );' in source
handler = section('static void *ios_mach_exception_thread(', 'ios_commit_currentel:')
assert 'thread_get_state(thread, ARM_NEON_STATE64' not in handler
assert 'if (!handled && fault_addr)' in handler[handler.index('int entry_prot = '):]
assert handler.index('int entry_prot = ') < handler.index('int srcwatch_hit = ')

delivery = function('int ios_mach_deliver_guest_exception_inner(')
# The page and GPR retry paths must stay ahead of the full-context gate.
dispatch = delivery.index('\ndispatch:\n')
assert delivery.index('ios_native_unaligned_emulate(') < delivery.index('return 2;') < dispatch
assert dispatch < delivery.index('ios_virtual_setup_exception_for_thread(\n') < delivery.index('save_context( &frame.context, &uc );')

with tempfile.TemporaryDirectory() as directory:
    root = Path(directory)
    functions = [
        section('struct ios_fault_neon {', '/* ml974: is the ucontext'),
        function('inline uint64_t ios_get_reg('), function('int ios_emulate_store('),
        function('uint64_t ios_ld_extend('), function('void ios_ld_setreg('),
        function('int ios_ld_setvec('), function('int ios_emulate_load('),
        function('int ios_emulate_store_rel('), function('void ios_subfloor_writeback('),
        function('int ios_subfloor_classify('), function('int ios_subfloor_backing_probe('),
    ]
    if high_va:
        functions.append('#include "DeckHighVAFault.h"')
    functions.append(function('int ios_subfloor_service('))
    (root / 'fault_state.h').write_text('\n'.join(functions))
    (root / 'fault_x18.h').write_text(section(
        'if (!emulated &&\n                            ((insn & 0x3f200c00) == 0x3c200800',
        'if (emulated)'))
    (root / 'fault_dispatch.h').write_text(
        delivery[dispatch + len('\ndispatch:\n'):delivery.index('    /* resolve the dispatcher', dispatch)])
    binary = root / 'fault-state'
    extra = ['-DTEST_HIGH_VA', '-I', wine, '-I', host] if high_va else []
    subprocess.run(['xcrun', 'clang', '-std=gnu11', '-O2', '-Wall', '-Wextra', '-Werror',
                    '-I', root, *extra, Path(__file__).with_name('FaultState.c'), '-o', binary], check=True)
    result = subprocess.run([binary], stderr=subprocess.PIPE, text=True)
    if result.returncode:
        sys.stderr.write(result.stderr)
        result.check_returncode()
