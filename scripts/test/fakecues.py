import socket, time, json
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
t0 = time.time(); bpm = 120.0; start = 60.0
cues = [[64.0, "Drop"], [72.0, "Break"], [66.0, "Vocal in"]] + [[float(b), "Cue %d" % b] for b in range(40, 80, 1)]
while time.time() < t0 + 14:
    beat = start + (time.time() - t0) * bpm / 60
    s.sendto(('{"beat":%.6f,"bpm":%.4f,"num":4,"den":4,"play":1}' % (beat, bpm)).encode(), ("127.0.0.1", 47811))
    s.sendto(json.dumps({"cues": cues[:3] if time.time() < t0 + 9 else cues}).encode(), ("127.0.0.1", 47811))
    time.sleep(0.08)
