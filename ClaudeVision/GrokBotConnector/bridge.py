"""Local, write-authenticated Grok Bot MCP reply server. No conversation logging."""
import hashlib
import json
import os
from pathlib import Path
import re
import secrets
import subprocess
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

FOLDER = Path.home() / "Library/Application Support/OpenVisionConnector"
KEY = FOLDER / "connector.key"
TOOL = {"name": "openvision_reply",
        "description": "Return a short spoken answer to a pending OpenVision webhook request. Use its exact request_id. Never include secrets or verification codes.",
        "inputSchema": {"type": "object", "required": ["request_id", "answer"], "additionalProperties": False,
                        "properties": {"request_id": {"type":"string","pattern":"^[0-9a-f]{64}$"},
                                       "answer": {"type":"string","minLength":1,"maxLength":2000}}}}

def key():
    FOLDER.mkdir(parents=True, exist_ok=True, mode=0o700)
    if not KEY.exists():
        with os.fdopen(os.open(KEY, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), "w") as f:
            f.write(secrets.token_hex(32))
    value = KEY.read_text().strip()
    if not re.fullmatch("[0-9a-f]{64}", value):
        raise ValueError("Invalid connector key")
    return value

class Server(ThreadingHTTPServer):
    def __init__(self, port, secret):
        self.secret = secret
        self.replies = {}
        self.lock = threading.Lock()
        super().__init__(("127.0.0.1", port), Handler)

    def service_actions(self):
        with self.lock:
            now = time.monotonic()
            for k in list(self.replies):
                if self.replies[k][0] <= now:
                    del self.replies[k]

    def handle_error(self, *args):
        pass

class Handler(BaseHTTPRequestHandler):
    timeout = 8
    def log_message(self, *args):
        pass

    def output(self, status, obj=None):
        data = b"" if obj is None else json.dumps(obj).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        if self.path == "/health":
            return self.output(200, {"service":"OpenVision","version":1})
        self.output(405)

    def do_POST(self):
        if self.path not in ("/mcp","/reply") or self.headers.get("Origin"):
            return self.output(403)
        header = self.headers.get("Authorization", "")
        if self.path == "/reply":
            if not re.fullmatch("Bearer [a-f0-9]{64}", header):
                return self.output(401)
            rid = hashlib.sha256(header[7:].encode()).hexdigest()
            with self.server.lock:
                entry = self.server.replies.pop(rid, None)
            if entry and entry[0] > time.monotonic():
                return self.output(200, {"answer": entry[1]})
            return self.output(204)
        if not secrets.compare_digest(header.encode(), ("Bearer "+self.server.secret).encode()):
            return self.output(401)
        if self.headers.get_content_type() != "application/json":
            return self.output(415)
        try:
            length = int(self.headers.get("Content-Length","0"))
            if not 0 < length <= 32768:
                return self.output(413)
            req = json.loads(self.rfile.read(length))
            if not isinstance(req, dict) or req.get("jsonrpc") != "2.0":
                return self.output(400)
        except (ValueError,RecursionError):
            return self.output(400)
        method = req.get("method")
        if "id" not in req:
            return self.output(202)
        response = {"jsonrpc":"2.0","id":req["id"]}
        params = req.get("params",{})
        if not isinstance(params,dict):
            return self.output(400)
        if method == "initialize":
            v = params.get("protocolVersion")
            result = {"protocolVersion": v if v in ("2025-11-25","2025-06-18","2025-03-26","2024-11-05") else "2025-06-18",
                      "capabilities":{"tools":{}},"serverInfo":{"name":"OpenVision","version":"1.0.0"}}
        elif method == "ping":
            result = {}
        elif method == "tools/list":
            result = {"tools":[TOOL]}
        elif method == "tools/call" and params.get("name")==TOOL["name"]:
            args = params.get("arguments")
            if not isinstance(args,dict):
                return self.output(400)
            rid, answer = args.get("request_id"),args.get("answer")
            valid = isinstance(rid,str) and re.fullmatch("[a-f0-9]{64}",rid) and isinstance(answer,str) and 0<len(answer.strip())<=2000
            with self.server.lock:
                if valid and len(self.server.replies)<128 and rid not in self.server.replies:
                    self.server.replies[rid] = (time.monotonic()+120, answer.strip())
                    message = "Reply queued for OpenVision."
                else:
                    valid = False
                    message = "Invalid, duplicate, or full queue."
            result = {"isError":not valid,"content":[{"type":"text","text":message}]}
        else:
            response["error"]={"code":-32601,"message":"Method not found"}
            return self.output(200,response)
        response["result"]=result
        return self.output(200,response)

if __name__ == "__main__":
    if sys.argv[1:] == ["--copy-header"]:
        subprocess.run(["/usr/bin/pbcopy"],input=("Bearer "+key()).encode(),check=True)
        print("Authorization value copied. Paste only into the connector header field.")
    else:
        Server(8787,key()).serve_forever()
