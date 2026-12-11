"""Local test pages for the memory measurement.
Every host name (pb1.test, pb2.test, ...) is served the same medium-sized page, so each one is its own site
and gets its own content process. Hits are appended to the log file (one host name per line)."""
import sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PAGE = """<!doctype html><meta charset="utf-8"><title>{host}</title>
<body style="font:14px sans-serif"><h1>{host}</h1>
<script>
const frag = document.createDocumentFragment();
for (let i = 0; i < 3000; i++) {
  const d = document.createElement('div');
  d.innerHTML = '<b>' + i + '</b> <span>Строка текста для проверки памяти, ' + (i * 7919 % 1000) + '</span> <a href="#' + i + '">ссылка</a>';
  frag.appendChild(d);
}
document.body.appendChild(frag);
const c = document.createElement('canvas');
c.width = 1200; c.height = 800;
document.body.appendChild(c);
const g = c.getContext('2d');
for (let i = 0; i < 300; i++) { g.fillStyle = 'hsl(' + (i * 13 % 360) + ',60%,50%)'; g.fillRect(i * 3 % 1100, i * 5 % 700, 100, 60); }
window.data = new Float64Array(250000).map((_, i) => Math.sin(i));
</script>
"""

class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        host = (self.headers.get('Host') or '').split(':')[0]
        if self.path != '/':
            self.send_response(204)
            self.end_headers()
            return
        with open(LOG, 'a', encoding='utf-8') as f:
            f.write(host + '\n')
        body = PAGE.replace('{host}', host).encode('utf-8')
        self.send_response(200)
        self.send_header('Content-Type', 'text/html; charset=utf-8')
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass

if __name__ == '__main__':
    LOG = sys.argv[2]
    ThreadingHTTPServer(('127.0.0.1', int(sys.argv[1])), Handler).serve_forever()
