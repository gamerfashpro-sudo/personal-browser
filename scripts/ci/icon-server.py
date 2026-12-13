"""Tiny page server for the site icon diagnostics: one page with a <link rel=icon>, one without (browser asks /favicon.ico)."""
import base64, sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

# 16x16 solid teal PNG
PNG = base64.b64decode('iVBORw0KGgoAAAANSUhEUgAAABAAAAAQCAYAAAAf8/9hAAAAGUlEQVR4nGPgqyn+TwlmGDVg1IBRA4aLAQC7avwQ4o0faQAAAABJRU5ErkJggg==')

class H(BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def do_GET(self):
        if self.path in ('/i.png', '/favicon.ico'):
            self.send_response(200); self.send_header('Content-Type', 'image/png'); self.send_header('Content-Length', str(len(PNG))); self.end_headers(); self.wfile.write(PNG); return
        head = '<link rel="icon" href="/i.png">' if self.path == '/' else ''
        body = f'<!doctype html><meta charset=utf-8><title>icon test {self.path}</title>{head}<p>test</p>'.encode()
        self.send_response(200); self.send_header('Content-Type', 'text/html; charset=utf-8'); self.send_header('Content-Length', str(len(body))); self.end_headers(); self.wfile.write(body)

ThreadingHTTPServer(('127.0.0.1', int(sys.argv[1])), H).serve_forever()
