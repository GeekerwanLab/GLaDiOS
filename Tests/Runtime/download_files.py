"""Exercise the real URLSession delegate against an isolated loopback server."""
import hashlib
import http.server
import subprocess
import sys
import threading
import time

block = bytes(range(256)) * 256
total = len(block) * 64
expected = hashlib.sha256(block * 64).hexdigest()
ranges = []


class Source(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        if self.path == "/partial":
            self.send_response(206)
            self.send_header("Content-Type", "application/octet-stream")
            self.send_header("Content-Range", "bytes 0-2/10")
            self.send_header("Content-Length", "3")
            self.end_headers()
            self.wfile.write(b"abc")
            return
        if self.path in ("/redirect", "/loop"):
            self.send_response(302)
            self.send_header("Location", "/loop" if self.path == "/loop" else "/asset")
            self.end_headers()
            return
        if self.path != "/asset":
            self.send_response(200 if self.path == "/html" else 404)
            self.send_header("Content-type", "text/html")
            self.end_headers()
            self.wfile.write(b"<html>Test</html>")
            return
        start = 0
        if "Range" in self.headers:
            start = int(self.headers["Range"].split("=")[1].split("-")[0])
            ranges.append(start)
        self.send_response(206 if start else 200)
        if start:
            self.send_header("Content-Range", f"bytes {start}-{total - 1}/{total}")
        self.send_header("Content-Length", str(total - start))
        self.send_header("Content-Type", "application/octet-stream")
        self.send_header("Content-Disposition", 'attachment; filename="patch.zip"')
        self.send_header("Accept-Ranges", "bytes")
        self.send_header("ETag", '"ideck-sample"')
        self.end_headers()
        try:
            while start < total:
                piece = block[start % len(block):]
                self.wfile.write(piece)
                start += len(piece)
                time.sleep(0.009)
        except (BrokenPipeError, ConnectionResetError):
            pass


with http.server.ThreadingHTTPServer(("127.0.0.1", 0), Source) as source:
    threading.Thread(target=source.serve_forever, daemon=True).start()
    subprocess.run([sys.argv[1], f"http://127.0.0.1:{source.server_port}/", expected], check=True, timeout=28)
    source.shutdown()
    print("HTTP Range offsets observed:", ranges)
