"""One reviewed dependency snapshot per Git tree, independent of release ordering."""
from dataclasses import asdict, dataclass
import hashlib
import json
from pathlib import Path
import re

LOCK_PATH = 'Tools/Build/engine.lock.json'
VIRTUAL = 'build/ntdll-unix/virtual_ios.c'
FOLDERS = ('Base/patches', 'Graphics/MetalFX')


@dataclass(frozen=True)
class Lock:
    runtime: str
    sha256: str
    size: int

    def __post_init__(self):
        for key in (self.runtime, self.sha256):
            if not isinstance(key, str) or not re.fullmatch('[a-f0-9]{64}', key):
                raise ValueError('Invalid engine lock digest')
        if type(self.size) is not int or not 0 < self.size <= 160 * 1024 * 1024:
            raise ValueError('Invalid engine lock size')

    @property
    def filename(self):
        return f'iDeck-engine-1023-arm64-{self.sha256}.zip'

    @property
    def tag(self):
        return 'build-deps-1023-arm64-' + self.sha256

    def encode(self):
        return (json.dumps(asdict(self), indent=2) + '\n').encode()

    @classmethod
    def parse(cls, data):
        obj = json.loads(data)
        if not isinstance(obj, dict) or set(obj) != {'runtime', 'sha256', 'size'}:
            raise ValueError('Invalid engine lock format')
        return cls(**obj)


def read_lock():
    return Lock.parse(Path(__file__).with_name('engine.lock.json').read_bytes())


def frozen_inputs(overlay, sources):
    merged = {k: v["after"] for k, v in json.loads(overlay).items()
              if not k.startswith('app/') and k != VIRTUAL}
    for name, data in sources:
        if Path(name).suffix in {'.patch', '.h', '.c'}:
            merged[name] = hashlib.sha256(data).hexdigest()
    return merged


def fingerprint(inputs):
    return hashlib.sha256(json.dumps(inputs, sort_keys=True).encode()).hexdigest()


def runtime_key(root: Path):
    runtime = root / 'Runtime'
    sources = ((p.relative_to(runtime).as_posix(), p.read_bytes())
               for folder in FOLDERS for p in (runtime / folder).iterdir() if p.is_file())
    return fingerprint(frozen_inputs((runtime / 'changes.json').read_bytes(), sources))
