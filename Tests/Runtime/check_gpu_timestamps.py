"""Run the restored D3D12 query recording, replay and retirement paths with mock Metal times."""
from pathlib import Path
import subprocess
import sys
import tempfile

source = (Path(sys.argv[1]) / "madeira-d3d12/src/pe/madeira_d3d12.c").read_text()


def section(start, end):
    pos = source.index(start)
    return source[pos:source.index(end, pos)]


assert "else if (q->vis && q->vis->has_timestamp && !ideck_benchmark_boundary(&e))" in source
with tempfile.TemporaryDirectory() as folder:
    root = Path(folder)
    (root / "gpu_queries.h").write_text("\n".join([
        section("static int mad_grow(void **arr", "/* ml1049: view-id map."),
        section("#define MAD_VIS_SLOTS", "static struct mad_vis_batch *mad_vis_get("),
        section("static int mad_query_is_occlusion(", "static UINT64 mad_qts_now_ns("),
        section("static void STDMETHODCALLTYPE list_EndQuery(", "static obj_handle_t mad_vis_chunk("),
        section("static UINT64 mad_vis_read_off(", "static void mad_vis_retire(struct mad_device *d, obj_handle_t cb) {"),
        section("static int ideck_benchmark_boundary(", "\n}\n") + "\n}\n"
    ]))
    exe = root / "gpu-queries"
    subprocess.run(["xcrun", "clang", "-std=c11", "-O2", "-Wall", "-Werror", "-I", root,
                    Path(__file__).with_name("GPUTimestamps.c"), "-o", exe], check=True)
    subprocess.run([exe], check=True)
