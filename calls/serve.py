import http.server, json, os, pathlib, ssl, subprocess, threading, urllib.parse

if os.environ.get("RECALL_CLOUD_JOB") != "1" or os.environ.get("GITHUB_ACTIONS") != "true" or os.environ.get("RUNNER_ENVIRONMENT") != "github-hosted":
    raise SystemExit("Only for GitHub's Macs.")
HERE = pathlib.Path(__file__).resolve().parent
TYPES = {".html": "text/html; charset=utf-8", ".js": "text/javascript; charset=utf-8", ".wav": "audio/wav"}
PORT = 8443


def make_certificate(hosts, work):
    key, certificate = work / "key.pem", work / "certificate.pem"
    subprocess.run(["/usr/bin/openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "2", "-subj", "/CN=made-up", "-addext", "subjectAltName=" + ",".join(f"DNS:{host}" for host in hosts), "-keyout", str(key), "-out", str(certificate)], check=True, capture_output=True, timeout=60)
    public = subprocess.run(["/usr/bin/openssl", "x509", "-in", str(certificate), "-pubkey", "-noout"], check=True, capture_output=True, timeout=60).stdout
    der = subprocess.run(["/usr/bin/openssl", "pkey", "-pubin", "-outform", "der"], input=public, check=True, capture_output=True, timeout=60).stdout
    import base64, hashlib
    return key, certificate, base64.b64encode(hashlib.sha256(der).digest()).decode()


def browser_arguments(hosts, pin, profile):
    rules = ",".join([f"MAP {host} 127.0.0.1:{PORT}" for host in hosts] + ["MAP * ~NOTFOUND"])
    return [f"--user-data-dir={profile}", f"--host-resolver-rules={rules}", f"--ignore-certificate-errors-spki-list={pin}", "--use-fake-ui-for-media-stream", "--autoplay-policy=no-user-gesture-required", "--no-first-run", "--no-default-browser-check", "--disable-sync", "--disable-background-networking", "--use-mock-keychain", "--disable-features=WebRtcHideLocalIpsWithMdns"]


class Pages:
    """Answers for whichever page the current scene opened. One server for all scenes."""

    def __init__(self, work, key, certificate):
        self.work, self.pages, self.orders, self.events, self.fetched = work, {}, [], [], []
        self.lock = threading.Lock()
        self.server = http.server.ThreadingHTTPServer(("127.0.0.1", PORT), self.handler())
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.load_cert_chain(certificate, key)
        self.server.socket = context.wrap_socket(self.server.socket, server_side=True, do_handshake_on_connect=False)
        threading.Thread(target=self.server.serve_forever, daemon=True).start()

    def show(self, address, setup):
        parts = urllib.parse.urlsplit(address)
        with self.lock:
            self.pages[(parts.hostname, parts.path)] = setup
            self.latest, self.orders, self.events = (parts.hostname, parts.path), [], []

    def order(self, name):
        with self.lock:
            self.orders.append(name)

    def seen(self, event, **wanted):
        with self.lock:
            return [one for one in self.events if one["event"] == event and all(one.get(k) == v for k, v in wanted.items())]

    def handler(pages):
        class Handler(http.server.BaseHTTPRequestHandler):
            def reply(self, body, kind, status=200):
                self.send_response(status)
                self.send_header("Content-Type", kind)
                self.send_header("Content-Length", str(len(body)))
                self.send_header("Cache-Control", "no-store")
                self.end_headers()
                self.wfile.write(body)

            def do_GET(self):
                wanted = urllib.parse.urlsplit(self.path).path
                if wanted != "/made-up/next":
                    pages.fetched.append(wanted)
                if wanted == "/made-up/setup.json":
                    return self.reply(json.dumps(pages.setup_for(self.headers)).encode(), "application/json")
                if wanted == "/made-up/next":
                    with pages.lock:
                        orders, pages.orders = pages.orders, []
                    return self.reply(json.dumps(orders).encode(), "application/json")
                if wanted == "/made-up/call.js":
                    file = HERE / "pages/call.js"
                elif wanted.startswith("/made-up/voice/"):
                    file = pages.work / "voices" / pathlib.PurePosixPath(wanted).name
                elif setup := pages.pages.get(((self.headers.get("Host") or "").split(":")[0], wanted)):
                    file = HERE / "pages" / setup["page"]
                else:
                    return self.reply(b"", "text/plain", 404)
                if not file.is_file():
                    return self.reply(b"", "text/plain", 404)
                self.reply(file.read_bytes(), TYPES[file.suffix])

            def do_POST(self):
                body = self.rfile.read(min(int(self.headers.get("Content-Length") or 0), 10_000))
                if self.path != "/made-up/log":
                    return self.reply(b"", "text/plain", 404)
                with pages.lock:
                    pages.events.append(json.loads(body))
                self.reply(b"", "text/plain")

            def log_message(self, *parts):
                pass

        return Handler

    def setup_for(self, headers):
        address = urllib.parse.urlsplit(headers.get("Referer") or "")
        with self.lock:
            return self.pages.get((address.hostname, address.path)) or self.pages[self.latest]
