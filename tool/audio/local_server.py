"""Stands in for everyayah.com with the recitations saved on this computer, tells
device_main.dart what to test, and prints what it reports.

  python local_server.py "buttons repair listen:108:4:5" [port] [bad] [web=folder]

listen:<surah>:<speed>:<minutes>. "bad" cuts half of the downloads. While a file
named "offline" lies beside this script, nothing gets an answer."""
import os, random, re, sys, time
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer

PLAN = sys.argv[1]
PORT = next((int(a) for a in sys.argv[2:] if a.isdigit()), 8791)
IS_BAD = 'bad' in sys.argv
WEB = next((a[4:] for a in sys.argv if a.startswith('web=')), os.devnull)
OFFLINE = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'offline')
KEPT = os.path.join(os.environ['APPDATA'], 'com.recitequran', 'the_great_quran',
                    'quran_audio', 'Husary_64kbps')
sent = {}
random.seed(5)


class Handler(SimpleHTTPRequestHandler):
    def __init__(self, *a):
        super().__init__(*a, directory=WEB)

    def log_message(self, *a):
        pass

    def reply(self, body, code=200, kind='text/plain'):
        self.send_response(code)
        self.send_header('Content-Type', kind)
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_POST(self):
        said = self.rfile.read(int(self.headers['Content-Length'])).decode()
        requests = sum(n for n, _, _ in sent.values())
        twice = sum(max(0, b - size) for _, b, size in sent.values())
        print(time.strftime('%H:%M:%S'), said, f'| {requests} requests, {len(sent)} files, '
              f'{twice} bytes twice', flush=True)
        if said.startswith('RESULT'):
            sent.clear()
        self.reply(b'')

    def do_GET(self):
        if self.path == '/plan':
            return self.reply(PLAN.encode())
        if not self.path.startswith('/audio/'):
            return super().do_GET()
        self.close_connection = True
        if os.path.exists(OFFLINE):
            return
        name = os.path.basename(self.path)
        path = os.path.join(KEPT, name)
        # An ayah that is not saved here sounds like another one.
        if not os.path.exists(path):
            path = os.path.join(KEPT, '112001.mp3')
        data = open(path, 'rb').read()
        start = int((re.findall(r'bytes=(\d+)-', self.headers.get('Range', '')) or [0])[0])
        rest = data[start:]
        body = rest[:len(rest) // 2] if IS_BAD and random.random() < .5 else rest
        n, b, _ = sent.get(name, (0, 0, 0))
        sent[name] = (n + 1, b + len(body), len(data))
        self.send_response(206 if start else 200)
        self.send_header('Content-Type', 'audio/mpeg')
        self.send_header('Content-Length', str(len(rest)))
        self.end_headers()
        self.wfile.write(body)


ThreadingHTTPServer(('127.0.0.1', PORT), Handler).serve_forever()
