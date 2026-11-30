import socket, time, json
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
t0 = time.time()
while time.time() < t0 + 14:
    beat = 64 + (time.time() - t0) * 2
    s.sendto(('{"beat":%.6f,"bpm":120,"num":4,"den":4,"play":1}' % beat).encode(), ("127.0.0.1", 47811))
    lat = 100.0 if time.time() < t0 + 7 else 237.0
    s.sendto(json.dumps({"latency": lat, "tracks": lat - 30, "master": 30, "known": 1}).encode(), ("127.0.0.1", 47811))
    time.sleep(0.08)
