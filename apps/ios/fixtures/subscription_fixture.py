"""Loopback-only HTTPS fixture for the subscription UI journey."""
import argparse
import base64
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
import ssl


def profile(node, name):
    identity = "389fa2c5-8d43-47fc-a223-1bd35ed2f02b"
    return (f"vless://{identity}@{node}.example.test:443?security=tls&type=tcp"
            f"&sni={node}.example.test&encryption=none&flow=xtls-rprx-vision&fp=chrome#{name}")


class Handler(BaseHTTPRequestHandler):
    state = "initial"
    profiles = {
        "initial": [profile("primary", "Primary"), profile("backup", "Backup")],
        "updated": [profile("primary", "Primary"), profile("extra", "Extra")],
    }

    def do_GET(self):
        if self.path != "/sub/fixture":
            self.send_error(404)
            return
        state = type(self).state
        if state == "unavailable":
            self.send_response(503)
            self.end_headers()
        elif state == "revoked":
            self.send_response(410)
            self.send_header("OVPN-Subscription-State", "disabled")
            self.end_headers()
        else:
            body = base64.b64encode("\n".join(self.profiles[state]).encode())
            self.send_response(200)
            self.send_header("Content-Type", "text/plain")
            self.send_header("Content-Length", str(len(body)))
            self.send_header("OVPN-Subscription-ID", "a" * 32)
            self.end_headers()
            self.wfile.write(body)

    def do_POST(self):
        state = self.path.removeprefix("/state/")
        if self.path == state or state not in (*self.profiles, "unavailable", "revoked"):
            self.send_error(404)
            return
        type(self).state = state
        self.send_response(204)
        self.end_headers()

    def log_message(self, *_):
        pass


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("cert", "key", "ready"):
        parser.add_argument(f"--{name}", type=Path, required=True)
    args = parser.parse_args()
    with HTTPServer(("127.0.0.1", 0), Handler) as server:
        tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        tls.minimum_version = ssl.TLSVersion.TLSv1_2
        tls.load_cert_chain(args.cert, args.key)
        server.socket = tls.wrap_socket(server.socket, server_side=True)
        args.ready.write_text(f"https://127.0.0.1:{server.server_port}/sub/fixture\n")
        server.serve_forever()


if __name__ == "__main__":
    main()
