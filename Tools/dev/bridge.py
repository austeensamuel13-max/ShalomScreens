#!/usr/bin/env python3
"""Call a tool in the running CueScreens through its local bridge.

  python3 Tools/dev/bridge.py get_show
  python3 Tools/dev/bridge.py playback '{"action":"status"}'
"""
import json, os, socket, sys
b = json.load(open(os.path.expanduser("~/Library/Application Support/CueScreens/bridge.json")))
req = {"token": b["token"], "op": "call", "name": sys.argv[1], "input": json.loads(sys.argv[2]) if len(sys.argv) > 2 else {}}
s = socket.create_connection(("127.0.0.1", b["port"]), timeout=120)
s.sendall((json.dumps(req) + "\n").encode())
data = b""
while not data.endswith(b"\n"):
    c = s.recv(1 << 20)
    if not c: break
    data += c
r = json.loads(data)
print(r.get("text", r))
sys.exit(1 if r.get("isError") else 0)
