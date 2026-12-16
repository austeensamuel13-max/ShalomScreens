#!/usr/bin/env python3
"""A stand-in playback app for Churchfront Sync.

Plays a song's sections against the clock and tells CueScreens about it
the way a playback app would: hello, song, section, and transport four times
a second.

  python3 Tools/dev/playback_sim.py "Sample Song"            # sections from the library copy
  python3 Tools/dev/playback_sim.py "Sample Song" --speed 8  # eight times as fast
  python3 Tools/dev/playback_sim.py "Song" --sections "Intro:0,Verse 1:8,Chorus:40" --length 180
  --udp sends datagrams instead of a TCP stream; --host and --port pick the target.

With no --sections, each group in the library's copy (in play order) gets
eight seconds a slide, numbered the way a playback app numbers repeats.
"""
import argparse, glob, json, os, socket, sys, time

ap = argparse.ArgumentParser()
ap.add_argument("song")
ap.add_argument("--sections")
ap.add_argument("--length", type=float)
ap.add_argument("--speed", type=float, default=1.0)
ap.add_argument("--bpm", type=float, default=72)
ap.add_argument("--key")
ap.add_argument("--host", default="127.0.0.1")
ap.add_argument("--port", type=int, default=57134)
ap.add_argument("--udp", action="store_true")
_docs = os.path.expanduser("~/Documents")
ap.add_argument("--library", default=next((os.path.join(_docs, n) for n in ("CueScreens", "Churchfront Screens")
                                            if os.path.isdir(os.path.join(_docs, n))), os.path.join(_docs, "Churchfront Screens")))
ap.add_argument("--no-index", action="store_true", help="don't number repeated sections")
ap.add_argument("--map", action="store_true", help="send the whole song map first (sections, times, lyrics)")
ap.add_argument("--mapfile", help="a JSON song map to play: {title, length, sections:[{name,start,end,lyrics}]}")
ap.add_argument("--jumps", help="jump the playhead: 'at:to,at:to' in track seconds, e.g. 40:150,170:20")
ap.add_argument("--no-sections", action="store_true", help="send only the map and the playhead, no section messages")
a = ap.parse_args()

def loose(s):
    out, depth = "", 0
    for ch in s:
        if ch in "([": depth += 1; continue
        if ch in ")]": depth = max(0, depth - 1); continue
        if depth == 0 and ch.isalnum(): out += ch.lower()
    return out

sections = []
lyrics = {}
if a.mapfile:
    m = json.load(open(a.mapfile))
    a.song = m["title"]; a.length = m.get("length")
    for sec in m["sections"]:
        sections.append([sec["name"], float(sec["start"])])
        if sec.get("lyrics"): lyrics.setdefault(sec["name"], sec["lyrics"])
elif a.sections:
    for part in a.sections.split(","):
        name, t = part.rsplit(":", 1)
        sections.append([name.strip(), float(t)])
else:
    want = loose(a.song)
    pres = None
    for f in glob.glob(os.path.join(a.library, "Presentations", "*.json")):
        d = json.load(open(f))
        if loose(d.get("name", "")) == want: pres = d; break
    if not pres: sys.exit(f"No {a.song} in {a.library}; give --sections")
    groups = {g["id"]: g for g in pres["groups"]}
    order = pres["groups"]
    arr = next((x for x in pres.get("arrangements", []) if x["id"] == pres.get("arrangementID")), None)
    if arr: order = [groups[g] for g in arr["groupIDs"] if g in groups]
    t = 0.0
    for g in order:
        sections.append([g["name"], t])
        t += 8.0 * max(1, len(g["slides"]))
    a.length = a.length or t
    a.song = pres["name"]
length = a.length or (sections[-1][1] + 30)

# Number repeats as their index among sections of that name (0 based).
seen = {}
spec = []
for i, (name, start) in enumerate(sections):
    end = sections[i + 1][1] if i + 1 < len(sections) else length
    n = seen.get(name, 0); seen[name] = n + 1
    spec.append({"name": name, "start": start, "end": end, "index": n})

if a.udp:
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    send = lambda o: sock.sendto(json.dumps(o).encode(), (a.host, a.port))
else:
    sock = socket.create_connection((a.host, a.port), timeout=5)
    send = lambda o: sock.sendall((json.dumps(o) + "\n").encode())

import threading
state = {"pos": 0.0}
def listen():
    buf = b""
    while True:
        try: d = sock.recv(65536)
        except OSError: return
        if not d: return
        buf += d
        while b"\n" in buf:
            line, buf = buf.split(b"\n", 1)
            try: m = json.loads(line)
            except ValueError: continue
            if m.get("type") == "slide":
                pos = state["pos"]
                print(f"{pos:7.1f}    -> slide {m.get('slide')} ({m.get('group')}): {m.get('text','').splitlines()[0] if m.get('text') else ''}", flush=True)
if not a.udp: threading.Thread(target=listen, daemon=True).start()

send({"v": 1, "type": "hello", "app": "Playback Simulator", "role": "playback"})
song = {"type": "song", "title": a.song, "bpm": a.bpm, "length": length}
if a.key: song["key"] = a.key
send(song)
if a.map or a.mapfile:
    send({"type": "map", "title": a.song, "length": length,
          "sections": [dict(name=x["name"], start=x["start"], end=x["end"], **({"lyrics": lyrics[x["name"]]} if x["name"] in lyrics else {})) for x in spec]})
print(f"{a.song}: {len(spec)} sections, {length:.0f} s, at {a.speed}x")

t0 = time.time()
current = -1
jumps = [tuple(float(v) for v in j.split(":")) for j in a.jumps.split(",")] if a.jumps else []
offset = 0.0
send({"type": "transport", "state": "playing", "position": 0.0, "song": a.song})
while True:
    clock = (time.time() - t0) * a.speed
    pos = clock + offset
    for j in list(jumps):
        if pos >= j[0]:
            jumps.remove(j); offset += j[1] - pos; pos = j[1]
            print(f"  jump to {pos:.1f}", flush=True)
    if pos >= length or clock > length * 3: break
    state["pos"] = pos
    i = max((k for k, s in enumerate(spec) if s["start"] <= pos), default=-1)
    if i != current and i >= 0 and not a.no_sections:
        current = i
        s = spec[i]
        msg = {"type": "section", "song": a.song, "name": s["name"], "start": s["start"], "end": s["end"], "position": round(pos, 2)}
        if not a.no_index: msg["index"] = s["index"]
        send(msg)
        print(f"{pos:7.1f}  {s['name']}", flush=True)
    send({"type": "transport", "state": "playing", "position": round(pos, 2), "song": a.song})
    time.sleep(0.25 / max(1.0, a.speed) if a.speed > 1 else 0.25)
send({"type": "transport", "state": "stopped", "position": round(length, 2), "song": a.song})
print("stopped")
time.sleep(0.5)
