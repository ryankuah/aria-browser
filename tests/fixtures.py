"""Loopback-only WebKit link targets. No browser data is sent to a live site."""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import subprocess
import sys
import threading


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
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
    threading.Thread(target=server.serve_forever, daemon=True).start()
    result = subprocess.run([sys.argv[1], "http://127.0.0.1:%d/" % server.server_port], timeout=100)
    raise SystemExit(result.returncode)
