import socket, time, sys
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
t0 = time.time(); bpm = float(sys.argv[2]) if len(sys.argv) > 2 else 124.0; start = 64.0   # bar 17
end = t0 + float(sys.argv[1])
while time.time() < end:
    beat = start + (time.time() - t0) * bpm / 60
    s.sendto(('{"beat":%.6f,"bpm":%.4f,"num":4,"den":4,"play":1}' % (beat, bpm)).encode(), ("127.0.0.1", 47811))
    time.sleep(0.08)
