"""Cache sample store art only for the local simulator. No request requires login."""
from pathlib import Path
from concurrent.futures import ThreadPoolExecutor
import subprocess, sys, runpy, os
engine = Path(sys.argv[1]).resolve()
cache = Path(sys.argv[2]).resolve()
official = runpy.run_path(str(engine/'tools/ui-preview.py'))
ids=[2358720,4115450,1044620]+official['PREVIEW_STEAM_APPS']
art=official['ART_FILES']
def fetch(job):
    game,name=job
    dst=cache/str(game)/name
    dst.parent.mkdir(parents=True,exist_ok=True)
    if dst.is_file():return True
    for pattern in official['ART_SOURCES']:
        url=pattern.format(app=game,name=name)
        tmp=dst.with_suffix('.download')
        result=subprocess.run(['curl','--proto','=https','-fsL','--connect-timeout','6','--max-filesize','8000000','--max-time','14','-o',str(tmp),url])
        if result.returncode==0 and tmp.is_file() and tmp.stat().st_size>1024:
            with tmp.open('rb') as f:header=f.read(8)
            if header.startswith((b'\x89PNG',b'\xff\xd8\xff')):
                os.replace(tmp,dst)
                return True
        tmp.unlink(missing_ok=True)
    return False
with ThreadPoolExecutor(max_workers=5) as pool:
    print('Artwork',sum(pool.map(fetch,[(game,f) for game in ids for f in art])),'/',len(ids)*len(art))
