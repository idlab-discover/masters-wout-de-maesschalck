# Tiny HTTP server for the guest (no SSH): GET downloads files from this
# directory, PUT uploads a file into it. Bound to 127.0.0.1, which the guest
# reaches as 10.0.2.2 through slirp; nothing else on the network can reach it.
import http.server, os
class H(http.server.SimpleHTTPRequestHandler):
    def do_PUT(self):
        name = os.path.basename(self.path.rstrip('/')) or 'upload.bin'
        with open(name, 'wb') as f:
            f.write(self.rfile.read(int(self.headers['Content-Length'])))
        self.send_response(201); self.end_headers()
        print(f"received {name}")
http.server.ThreadingHTTPServer(('127.0.0.1', 8765), H).serve_forever()
