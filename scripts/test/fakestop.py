import socket, time
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
t0 = time.time(); beat = 64.0
while time.time() < t0 + 15:
    play = time.time() < t0 + 6
    if play: beat = 64 + (time.time() - t0) * 2
    s.sendto(('{"beat":%.6f,"bpm":120,"num":4,"den":4,"play":%d}' % (beat, 1 if play else 0)).encode(), ("127.0.0.1", 47811))
    time.sleep(0.08)
