#!/usr/bin/env python3
"""在线更新测试用的本地服务器。用法：update-server.py <目录> <端口>
目录里的 mode 文件决定怎么给更新包（每次请求现读）：没有 = 正常；slow = 每秒约 2 MB；cut = 传一半断开；e500 = 报错；down = 清单也报错。
每个请求的路径和全部请求头打到标准输出，用来核对没有带用户信息。"""
import http.server, os, sys, time
root, port = sys.argv[1], int(sys.argv[2])

class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def do_GET(self):
        print(self.path, dict(self.headers), flush=True)
        try: mode = open(os.path.join(root, 'mode')).read().strip()
        except OSError: mode = ''
        path = os.path.join(root, os.path.basename(self.path))
        is_zip = path.endswith('.zip')
        if mode == 'down' or (mode == 'e500' and is_zip): return self.send_error(500)
        if not os.path.isfile(path): return self.send_error(404)
        data = open(path, 'rb').read()
        self.send_response(200); self.send_header('Content-Length', str(len(data))); self.end_headers()
        try:
            if not is_zip or mode not in ('slow', 'cut'): return self.wfile.write(data)
            if mode == 'cut': self.wfile.write(data[:len(data) // 2]); self.wfile.flush(); return self.connection.close()
            for i in range(0, len(data), 200_000): self.wfile.write(data[i:i + 200_000]); time.sleep(0.1)
        except OSError: pass

http.server.ThreadingHTTPServer(('127.0.0.1', port), H).serve_forever()
