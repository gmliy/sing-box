#!/usr/bin/env python3
"""Read-only dual-stack HTTPS subscription server for sing-box, Clash/Mihomo, and Shadowrocket."""

import argparse
import base64
import os
import re
import socket
import socketserver
import ssl
import sys
from http.server import BaseHTTPRequestHandler, HTTPServer
from urllib.parse import urlsplit

TOKEN_PATH_RE = re.compile(r"^/sub/([0-9a-f]{32})(/(singbox|clash|shadowrocket\.conf))?$")

ENDPOINT_MAP = {
    None: ("base64.txt", "text/plain; charset=utf-8", "sing-box-nodes.txt"),
    "/singbox": ("singbox.json", "application/json; charset=utf-8", "sing-box.json"),
    "/clash": ("clash.yaml", "text/yaml; charset=utf-8", "sing-box-clash.yaml"),
    "/shadowrocket.conf": ("shadowrocket.conf", "text/plain; charset=utf-8", "sing-box-shadowrocket.conf"),
}


class ThreadingHTTPSServer(socketserver.ThreadingMixIn, HTTPServer):
    daemon_threads = True
    allow_reuse_address = True
    request_queue_size = 128

    def __init__(self, server_address, RequestHandlerClass, ssl_ctx, sub_root, handshake_timeout=5.0, address_family=socket.AF_INET, profile_title=""):
        self.address_family = address_family
        self.ssl_ctx = ssl_ctx
        self.sub_root = os.path.realpath(sub_root)
        self.handshake_timeout = handshake_timeout
        self.profile_title = profile_title
        super().__init__(server_address, RequestHandlerClass)

    def server_bind(self):
        if self.address_family == socket.AF_INET6:
            try:
                self.socket.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_V6ONLY, 0)
            except OSError:
                pass
        super().server_bind()

    def get_request(self):
        newsock, fromaddr = self.socket.accept()
        # Wrap without immediate handshake so TLS handshake runs in worker thread
        ssock = self.ssl_ctx.wrap_socket(newsock, server_side=True, do_handshake_on_connect=False)
        return ssock, fromaddr

    def handle_error(self, request, client_address):
        # Suppress noisy tracebacks from port scanners / aborted TLS handshakes
        return


class SubHandler(BaseHTTPRequestHandler):
    server_version = "nginx"
    sys_version = ""

    def log_message(self, format, *args):
        # No access logs to avoid leaking subscription tokens
        return

    def setup(self):
        self.request.settimeout(self.server.handshake_timeout)
        self.request.do_handshake()
        super().setup()

    def _send_404(self):
        self.send_response(404)
        self.send_header("Content-Type", "text/plain; charset=utf-8")
        self.send_header("Content-Length", "9")
        self.end_headers()
        self.wfile.write(b"Not Found")

    def _resolve_target(self):
        parsed = urlsplit(self.path)
        m = TOKEN_PATH_RE.match(parsed.path)
        if not m:
            return None, None, None
        token, endpoint = m.group(1), m.group(2)
        if endpoint not in ENDPOINT_MAP:
            return None, None, None
        filename, ctype, dl_name = ENDPOINT_MAP[endpoint]
        target = os.path.realpath(os.path.join(self.server.sub_root, token, filename))
        expected_prefix = self.server.sub_root + os.sep
        if not target.startswith(expected_prefix) or not os.path.isfile(target):
            return None, None, None
        return target, ctype, dl_name

    def _send_sub_headers(self, ctype, content_len, dl_name):
        self.send_response(200)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(content_len))
        self.send_header("Cache-Control", "no-store")
        self.send_header("Profile-Update-Interval", "24")
        title = self.server.profile_title
        title_file = os.path.join(self.server.sub_root, ".profile_title")
        try:
            if os.path.isfile(title_file):
                with open(title_file, "r", encoding="utf-8") as tf:
                    dyn_title = tf.read().strip()
                    if dyn_title:
                        title = dyn_title
        except OSError:
            pass
        if title and title.lower() != "auto":
            b64_title = base64.b64encode(title.encode("utf-8")).decode("ascii")
            self.send_header("profile-title", f"base64:{b64_title}")
        self.send_header("Content-Disposition", f'attachment; filename="{dl_name}"')
        self.end_headers()

    def do_GET(self):
        target, ctype, dl_name = self._resolve_target()
        if not target:
            self._send_404()
            return
        try:
            with open(target, "rb") as f:
                data = f.read()
        except OSError:
            self._send_404()
            return
        self._send_sub_headers(ctype, len(data), dl_name)
        self.wfile.write(data)

    def do_HEAD(self):
        target, ctype, dl_name = self._resolve_target()
        if not target:
            self._send_404()
            return
        try:
            size = os.path.getsize(target)
        except OSError:
            self._send_404()
            return
        self._send_sub_headers(ctype, size, dl_name)

    def do_POST(self):
        self._send_404()


def main():
    parser = argparse.ArgumentParser(description="sing-box read-only HTTPS subscription server")
    parser.add_argument("--bind", default="::")
    parser.add_argument("--port", type=int, default=8446)
    parser.add_argument("--cert", required=True)
    parser.add_argument("--key", required=True)
    parser.add_argument("--root", default="/var/lib/sing-box-sub")
    parser.add_argument("--timeout", type=float, default=5.0)
    parser.add_argument("--title", default="")
    args = parser.parse_args()

    profile_title = args.title.strip() or os.environ.get("SBX_NODE_PREFIX", "").strip() or os.environ.get("SBX_DOMAIN", "").strip() or "sing-box"

    if not os.path.isfile(args.cert) or not os.path.isfile(args.key):
        print("Certificate or key file missing", file=sys.stderr)
        sys.exit(1)

    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    ctx.minimum_version = ssl.TLSVersion.TLSv1_2
    ctx.load_cert_chain(certfile=args.cert, keyfile=args.key)

    af = socket.AF_INET6 if ":" in args.bind else socket.AF_INET
    try:
        srv = ThreadingHTTPSServer((args.bind, args.port), SubHandler, ctx, args.root, args.timeout, af, profile_title)
    except OSError:
        if af == socket.AF_INET6 and args.bind == "::":
            srv = ThreadingHTTPSServer(("0.0.0.0", args.port), SubHandler, ctx, args.root, args.timeout, socket.AF_INET, profile_title)
        else:
            raise
    try:
        srv.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        srv.server_close()


if __name__ == "__main__":
    main()
