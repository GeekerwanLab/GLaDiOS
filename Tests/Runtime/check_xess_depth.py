"""Exercise the restored XeSS depth lookup, recording, GPU replay order and resource lifetime on the host."""
from pathlib import Path
import subprocess
import sys
import tempfile

pe = Path(sys.argv[1]).resolve() / "madeira-d3d12/src/pe"
source = (pe / "madeira_d3d12.c").read_text()


def section(start, end):
    pos = source.index(start)
    return source[pos:source.index(end, pos)]


dispatch = section("static void exec_dispatch(struct mad_exec", "if (g_capture_on && g_cap_uav)")
assert dispatch.index("MTLComputeCommandEncoder_encodeCommands(") < dispatch.index("ideck_xess_dispatched(e,c);")
assert "if (q->xess.motion) ideck_xess_writes(&e,c);" in source
assert "c_pso.threadgroup_size.width = e->cpso->tg[0]" in dispatch
present = section("if (__atomic_load_n(&s->dev->xess_on,", "src = s->buffers[idx];")

with tempfile.TemporaryDirectory() as folder:
    root = Path(folder)
    (root / "depth_pair.h").write_text(section("struct ideck_xess_pair {", "struct mad_device {"))
    (root / "depth_recording.h").write_text("\n".join([
        next(line for line in source.splitlines() if line.startswith("#define MAD_ROOT_PARAM_MAX ")),
        section("struct mad_rtvp {", "static enum WMTCompareFunction mad_compare("),
        section("enum mad_ck {", "#define MAD_ARG_RING_BYTES"),
        section("struct mad_list {", "static void STDMETHODCALLTYPE list_SetPipelineState("),
        section("static int mad_grow(void **arr", "/* ml1049: view-id map."),
        section("static struct mad_cmd *mad_list_push(", "/* ml1300 (upstream Madeira;"),
    ]))
    (root / "depth_present.h").write_text(present)
    exe = root / "xess-depth"
    subprocess.run(["xcrun", "clang", "-std=c11", "-O2", "-Wall", "-Werror",
                    "-I", root, "-I", pe, "-I", pe.parent, Path(__file__).with_name("XeSSDepth.c"),
                    "-o", exe], check=True)
    subprocess.run([exe], check=True)
