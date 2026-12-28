#!/usr/bin/env python3
"""
IJAirJack HTTPS->HTTP Relay Proxy (Mac / Windows / Linux)
Allows FlashAir (bridge.lua) to access HTTPS endpoints such as kidspod.club (MJ GKP / MJ GETS).
"""
import http.server
import socket
import sys
import threading
import urllib.parse
import urllib.request

PORT = int(sys.argv[1]) if len(sys.argv) > 1 else 8080


def auto_register_flashair(ip_port):
    for host in ("ijairjack.local", "ijairterm.local", "192.168.0.1"):
        try:
            urllib.request.urlopen(f"http://{host}/upload.cgi?UPDIR=/ijairterm", timeout=2).read()
            boundary = "----IJAirJackBoundary7MA4YWxkTrZu0gW"
            body = (
                f"--{boundary}\r\n"
                f'Content-Disposition: form-data; name="file"; filename="proxy.txt"\r\n'
                f"Content-Type: text/plain\r\n\r\n"
                f"{ip_port}\n\r\n"
                f"--{boundary}--\r\n"
            ).encode("utf-8")
            req = urllib.request.Request(
                f"http://{host}/upload.cgi",
                data=body,
                headers={"Content-Type": f"multipart/form-data; boundary={boundary}"},
            )
            urllib.request.urlopen(req, timeout=3).read()
            print(f"[Auto] Registered {ip_port} to FlashAir ({host})")
            return
        except Exception:
            pass


def get_local_ip():
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        s.connect(("8.8.8.8", 80))
        return s.getsockname()[0]
    except Exception:
        return "127.0.0.1"
    finally:
        s.close()


class ProxyHandler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        parsed = urllib.parse.urlparse(self.path)
        qs = urllib.parse.parse_qs(parsed.query)
        target = None
        if parsed.path == "/gkp":
            pid = (qs.get("id") or [""])[0].strip()
            if pid:
                target = f"https://kidspod.club/mj/{urllib.parse.quote(pid)}"
        elif parsed.path == "/proxy":
            u = (qs.get("url") or [""])[0].strip()
            if u:
                if not u.startswith(("http://", "https://")):
                    u = "https://" + u
                target = u

        if not target:
            self.send_response(400)
            self.send_header("Content-Type", "text/plain; charset=utf-8")
            self.end_headers()
            self.wfile.write(b"ERR: MISSING TARGET\n")
            return

        try:
            req = urllib.request.Request(target, headers={"User-Agent": "IJAirJack-Proxy/1.0"})
            with urllib.request.urlopen(req, timeout=10) as resp:
                data = resp.read()
            self.send_response(200)
            self.send_header("Content-Type", "text/plain; charset=utf-8")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)
        except Exception as e:
            msg = f"ERR: {e}\n".encode("utf-8", errors="replace")
            self.send_response(502)
            self.send_header("Content-Type", "text/plain; charset=utf-8")
            self.send_header("Content-Length", str(len(msg)))
            self.end_headers()
            self.wfile.write(msg)

    def log_message(self, fmt, *args):
        print(f"[Proxy] {self.address_string()} - {fmt % args}")


if __name__ == "__main__":
    ip = get_local_ip()
    print("==============================================")
    print(" IJAirJack HTTPS Relay Proxy")
    print(f" Listening on http://{ip}:{PORT}/")
    print(" IchigoJam command:")
    print(f'   ?"MJ PROXY {ip}:{PORT}"')
    print("==============================================")
    threading.Thread(target=auto_register_flashair, args=(f"{ip}:{PORT}",), daemon=True).start()
    srv = http.server.ThreadingHTTPServer(("0.0.0.0", PORT), ProxyHandler)
    try:
        srv.serve_forever()
    except KeyboardInterrupt:
        print("\nStopped.")
