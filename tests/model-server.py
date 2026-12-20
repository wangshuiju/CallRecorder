#!/usr/bin/env python3
"""模型下载测试用的本地服务器。用法：model-server.py <放着 tokens.txt 和 model.int8.onnx 的目录> <端口>
地址第一段是行为：good 正常（支持续传）、norange 不支持续传、slow 限速、bad 大小对但内容坏、short 少一半、drop 每次传 50 MB 就断开、html 返回网页、e500 报错。"""
import http.server, os, sys, time
root, port = sys.argv[1], int(sys.argv[2])

class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, f, *a):
        print(self.path, self.headers.get('Range', '-'), a[1] if len(a) > 1 else '', flush=True)
    def do_GET(self):
        mode, name = self.path.strip('/').split('/')
        if mode == 'e500': return self.send_error(500)
        if mode == 'html':
            b = b'<html>please login</html>'
            self.send_response(200); self.send_header('Content-Length', str(len(b))); self.end_headers(); return self.wfile.write(b)
        path = os.path.join(root, name)
        size = os.path.getsize(path)
        if mode == 'short': size //= 2
        start = 0
        if self.headers.get('Range') and mode != 'norange':
            start = int(self.headers['Range'].split('=')[1].split('-')[0])
            self.send_response(206); self.send_header('Content-Range', f'bytes {start}-{size-1}/{size}')
        else: self.send_response(200)
        self.send_header('Content-Length', str(size - start)); self.end_headers()
        with open(path, 'rb') as f:
            f.seek(start); left = size - start
            while left > 0:
                if mode == 'drop' and f.tell() - start >= 50_000_000: return
                d = f.read(min(1 << 20, left)); left -= len(d)
                if mode == 'bad': d = bytes([d[0] ^ 1]) + d[1:]
                try: self.wfile.write(d)
                except OSError: return
                if mode == 'slow': time.sleep(0.05)

http.server.ThreadingHTTPServer(('127.0.0.1', port), H).serve_forever()
