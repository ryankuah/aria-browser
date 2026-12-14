"""Loopback-only WebKit link targets. No browser data is sent to a live site."""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import subprocess
import sys
import threading


class Handler(BaseHTTPRequestHandler):
    def send_result(self, status):
        self.send_response(status)
        self.send_header("Content-Length", "0")
        self.end_headers()

    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        if self.path != "/present" or body != {"host": "research.example.invalid"}:
            self.send_result(400)
            return
        # Stand-in for a user-confirmed desktop companion. Fixed executable and arguments.
        # Never launch a real vault or pass browser input to a command.
        result = subprocess.run([sys.executable, "-I", "-c", "print('presented')"],
                                capture_output=True, timeout=1, check=True)
        self.send_result(204 if result.stdout == b"presented\n" else 503)

    def do_PUT(self):
        payload = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        if self.path != "/history" or self.headers.get("If-Match") != self.server.revision:
            self.send_result(428)
            return
        if self.server.revision == '"one"':
            self.server.revision = '"two"'
            self.server.rows.append({"article": "concurrent", "at": 456})
            self.send_result(412)
            return
        if (len(payload) != 3 or any(set(row) != {"article", "at"} for row in payload)
                or {row["article"] for row in payload} != {"concurrent", "remote", "paper"}):
            self.send_result(422)
            return
        self.server.rows = payload
        self.server.revision = '"three"'
        self.send_response(200)
        self.send_header("ETag", self.server.revision)
        self.send_header("Content-Length", "0")
        self.end_headers()

    def do_GET(self):
        if self.path == "/history":
            body = json.dumps(self.server.rows).encode()
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("ETag", self.server.revision)
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        if self.path == "/download":
            if not getattr(self.server, "started", False):
                self.server.started = True
                self.send_error(503)
                return
            self.send_response(200)
            self.send_header("Content-Type", "text/plain")
            self.send_header("Content-Disposition", 'attachment; filename="probe.txt"')
            self.send_header("Content-Length", "10")
            self.end_headers()
            self.wfile.write(b"aria probe")
            return
        self.send_response(200)
        self.send_header("Content-Type", "text/html")
        self.end_headers()
        body = b"""<style>body{margin:0}a{display:block;height:80px}</style>
            <a href="/same">Same</a><a href="/blank" target="_blank">Blank</a>
            <iframe src="/frame" style="border:0"></iframe>"""
        if self.path == "/frame":
            body = b'<a href="/inside" style="display:block;height:80px">Frame</a>'
        elif self.path != "/":
            body = b"<title>Destination</title>OK"
        self.wfile.write(body)

    def log_message(self, *args):
        pass


with ThreadingHTTPServer(("127.0.0.1", 0), Handler) as server:
    server.rows = [{"article": "remote", "at": 123, "untrusted": "strip this field"}]
    server.revision = '"one"'
    threading.Thread(target=server.serve_forever, daemon=True).start()
    result = subprocess.run([sys.argv[1], "http://127.0.0.1:%d/" % server.server_port], timeout=100)
    raise SystemExit(result.returncode)
