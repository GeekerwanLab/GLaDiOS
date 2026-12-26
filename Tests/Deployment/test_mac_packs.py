"""The iPhone and Mac C reader use the same synthetic boundary/EOF fixture."""
import base64
import contextlib
import hashlib
import io
import json
import os
from pathlib import Path
import socket
import subprocess
import sys
import tempfile
import time
import unittest
from unittest.mock import Mock

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "Tools/MacLab"))
import packs

NAME = packs.DATA + "Synthetic.pak"


def fixture(folder):
    path = folder / NAME
    path.parent.mkdir(parents=True, exist_ok=True)
    block = packs.BLOCK
    hashes = [hashlib.sha256(bytes(block)).digest()] * 4096 + [None]
    with path.open("wb") as file:
        for n, letter in ((0, b"A"), (1, b"B"), (2, b"C"), (4095, b"D"), (4096, b"E")):
            file.seek(n * block)
            data = letter * (23 if n == 4096 else block)
            file.write(data)
            hashes[n] = hashlib.sha256(data).digest()
    return [dict(name=NAME, size=path.stat().st_size, hashes=base64.b64encode(b"".join(hashes)).decode())]


class PackTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.folder = Path(directory.name).resolve()
        self.source = self.folder / "source"
        self.path = self.source / NAME
        self.path.parent.mkdir(parents=True)
        self.path.write_bytes(b"abc")

    def test_boundaries_and_changes(self):
        data = b"B" * packs.BLOCK + b"tail"
        self.path.write_bytes(data)
        entry = packs.record(self.path, NAME)
        with packs.Reader(self.source, [entry]) as reader:
            self.assertEqual(reader.block(0, 1), b"tail")
            for args in [(0, -1), (0, 2), (1, 0), (-1, 0), (2**32 - 1, 2**32 - 1)]:
                with self.assertRaises(ValueError):
                    reader.block(*args)
            self.path.write_bytes(b"C" + data[1:])
            with self.assertRaises(ValueError):
                reader.block(0, 0)

    def test_pack_names_must_be_local(self):
        good = packs.record(self.path, NAME)
        for bad in ("../escape", "/tmp/a.pak", packs.DATA + "a.dylib", packs.DATA + "../a.pak",
                    packs.DATA + "nested/x.pak", packs.DATA + "file.pak\n"):
            with self.assertRaises(ValueError):
                packs.Reader(self.source, [{**good, "name": bad}])
        for key, value in (("size", 4), ("hashes", ""), ("hashes", "???")):
            with self.assertRaises(ValueError):
                packs.Reader(self.source, [{**good, key: value}])
        path = self.path.parent
        other = self.folder / "outside"
        path.rename(other)
        path.symlink_to(other)
        with self.assertRaises(OSError):
            packs.Reader(self.source, [good])

    def test_stale_session_and_wrong_peer(self):
        secret = os.urandom(64)
        session = dict(port=41000, pid=32, source="a", ticket=secret.hex())
        self.assertEqual(packs.validate_session(session, 32, "a"), (41000, secret))
        for key, value in (("port", 9), ("port", 65536), ("pid", 12), ("source", "b"), ("ticket", "00")):
            with self.assertRaises(ValueError):
                packs.validate_session({**session, key: value}, 32, "a")
        local, remote = socket.socketpair()
        with local, remote:
            remote.sendall(b"x" * 32)
            with self.assertRaises(ValueError):
                packs.transfer(None, local, secret)

    def test_disconnect_counts_completed_sends_only(self):
        ticket = os.urandom(64)
        request = packs.REQUEST.pack(0, 0)
        link = Mock()
        link.recv.side_effect = [ticket[:32], request[:1], request[1:], request[:1], request[1:]]
        link.sendall.side_effect = [None, None, BrokenPipeError()]
        reader = Mock()
        reader.block.return_value = b"A" * packs.BLOCK
        with contextlib.redirect_stdout(io.StringIO()), self.assertRaisesRegex(ConnectionError, "已发送 1.0 MB"):
            packs.transfer(reader, link, ticket)
        self.assertEqual(reader.block.call_count, 2)

    def test_bad_request_releases_no_data(self):
        for request, error in ((b"123", ConnectionError), (packs.REQUEST.pack(65, 0), ValueError)):
            local, remote = socket.socketpair()
            ticket = os.urandom(64)
            with local, remote, packs.Reader(self.source, [packs.record(self.path, NAME)]) as reader:
                remote.sendall(ticket[:32] + request)
                remote.shutdown(socket.SHUT_WR)
                with contextlib.redirect_stdout(io.StringIO()), self.assertRaises(error):
                    packs.transfer(reader, local, ticket)
                self.assertEqual(reader.bytes, 0)


@unittest.skipUnless(sys.platform == "darwin", "requires Apple SDK")
class NativePackTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        tmp = tempfile.TemporaryDirectory()
        cls.addClassCleanup(tmp.cleanup)
        cls.folder = Path(tmp.name).resolve()
        cls.exe = cls.folder / "reader"
        cls.source = cls.folder / "source"
        cls.entries = fixture(cls.source)
        subprocess.run(["xcrun", "clang", "-fobjc-arc", "-Wall", "-Werror", "-DDECK_PACK_TESTING=1",
                        "-I", "Runtime/MacLab",
                        "-framework", "Foundation", "-framework", "Security", "Runtime/MacLab/DeckPacks.m",
                        "Tests/Runtime/MacPacks.m", "-o", str(cls.exe)], cwd=ROOT, check=True)

    def setUp(self):
        self.target = Path(tempfile.mkdtemp(dir=self.folder))
        (self.target / NAME).parent.mkdir(parents=True)
        (self.target / "Index.json").write_text(json.dumps(self.entries))

    def execute(self, scenario):
        session = self.target / packs.SESSION
        session.unlink(missing_ok=True)
        with subprocess.Popen([self.exe, self.target, scenario], stderr=subprocess.PIPE) as job:
            try:
                if scenario not in ("existing", "cached", "low-before"):
                    for _ in range(100):
                        if session.exists() or job.poll() is not None:
                            break
                        time.sleep(0.03)
                    if not session.exists():
                        self.fail(job.communicate(timeout=2)[1].decode())
                    info = json.loads(session.read_bytes())
                    port, ticket = packs.validate_session(info, job.pid, "fixture")
                    with socket.create_connection(("127.0.0.1", port), timeout=5) as link:
                        if scenario in ("corrupt", "short", "interrupt"):
                            self.assertEqual(packs.receive(link, 32), ticket[:32])
                            link.sendall(ticket[32:])
                            self.assertEqual(packs.receive(link, 8), packs.REQUEST.pack(0, 0))
                            if scenario == "interrupt":
                                link.sendall(b"A" * packs.BLOCK)
                                self.assertEqual(packs.receive(link, 8), packs.REQUEST.pack(0, 1))
                            link.sendall(b"!" * (packs.BLOCK if scenario == "corrupt" else 17))
                        else:
                            with packs.Reader(self.source, self.entries) as reader, contextlib.redirect_stdout(io.StringIO()):
                                packs.transfer(reader, link, ticket)
                                expected = {"repair": packs.BLOCK, "low-after": packs.BLOCK,
                                            "resume": 3 * packs.BLOCK + 23}
                                self.assertEqual(reader.bytes, expected.get(scenario, 4 * packs.BLOCK + 23))
                stderr = job.communicate(timeout=4)[1].decode()
                self.assertEqual(job.returncode, 0, stderr)
            finally:
                if job.poll() is None:
                    job.kill()
                    job.wait(timeout=2)

    def test_ranges_cache_and_integrity(self):
        self.execute("normal")
        self.execute("cached")
        with (self.target / NAME).open("r+b") as damaged:
            damaged.write(b"bad")
        self.execute("repair")

    def test_real_file_preserved(self):
        path = self.target / NAME
        path.write_bytes(b"original")
        self.execute("existing")
        self.assertEqual(path.read_bytes(), b"original")

    def test_no_silent_zeros_after_disconnect(self):
        self.execute("short")
        self.execute("corrupt")

    def test_partial_transfer_preserves_only_complete_blocks(self):
        self.execute("interrupt")
        with (self.target / NAME).open("rb") as cache:
            self.assertEqual(cache.read(packs.BLOCK), b"A" * packs.BLOCK)
            self.assertEqual(cache.read(packs.BLOCK), bytes(packs.BLOCK))
        self.execute("resume")
        self.execute("cached")

    def test_space_rechecked_after_transfer(self):
        for when in ("low-before", "low-after"):
            self.execute(when)
            with (self.target / NAME).open("rb") as cache:
                self.assertEqual(cache.read(packs.BLOCK), bytes(packs.BLOCK))
        self.execute("normal")


if __name__ == "__main__":
    unittest.main()
