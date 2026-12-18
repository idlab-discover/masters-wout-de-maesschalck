# Tiny HTTP server for the guest on 127.0.0.1 (the guest reaches it as 10.0.2.2): GET downloads, PUT uploads.
import http.server, os
# Serves this folder; PUT stores an upload.
class H(http.server.SimpleHTTPRequestHandler):
    # Store the request body under the URL's base name.
    def do_PUT(self):
        name = os.path.basename(self.path.rstrip('/')) or 'upload.bin'
        with open(name, 'wb') as f:
            f.write(self.rfile.read(int(self.headers['Content-Length'])))
        self.send_response(201); self.end_headers()
        print(f"received {name}")
http.server.ThreadingHTTPServer(('127.0.0.1', 8765), H).serve_forever()
