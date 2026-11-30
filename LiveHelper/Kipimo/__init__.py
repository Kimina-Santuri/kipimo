# Kipimo helper for Ableton Live.
#
# A tiny control-surface script: it tells the Kipimo meter bar where Live's song is (beat position, tempo,
# time signature, playing or not), where the locators are (name and position) and how much delay the set's
# plugins add (Live's delay compensation), so Kipimo's waveform grid can show Live's own bars, beats and locators
# lined up with what is heard.
# It reads nothing else, changes nothing in Live, and only sends to this Mac (127.0.0.1, UDP port 47811).
#
# Install: copy this "Kipimo" folder to ~/Music/Ableton/User Library/Remote Scripts/, restart Live, then in
# Live's Settings > Link, Tempo & MIDI choose "Kipimo" as a Control Surface (Input and Output: None).

import json
import socket

PORT = 47811


def create_instance(c_instance):
    return Kipimo(c_instance)


class Kipimo(object):
    def __init__(self, c_instance):
        self._c = c_instance
        self._song = c_instance.song()
        self._sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self._sock.setblocking(False)
        self._ticks = 0
        self._watched = []
        try:
            self._song.add_current_song_time_listener(self._send)
            self._song.add_is_playing_listener(self._send)
            self._song.add_tempo_listener(self._send)
            self._song.add_cue_points_listener(self._cues_changed)
        except Exception:
            pass
        self._cues_changed()
        self._send()

    def _send(self):
        s = self._song
        try:
            msg = '{"beat":%.6f,"bpm":%.4f,"num":%d,"den":%d,"play":%d}' % (
                s.current_song_time, s.tempo, s.signature_numerator, s.signature_denominator,
                1 if s.is_playing else 0)
            self._sock.sendto(msg.encode("ascii"), ("127.0.0.1", PORT))
        except Exception:
            pass

    # Locators: sent when they change, and every ~2 s (in case Kipimo started after Live).
    def _cues_changed(self):
        self._unwatch()
        try:
            for c in self._song.cue_points:
                c.add_name_listener(self._send_cues)
                c.add_time_listener(self._send_cues)
                self._watched.append(c)
        except Exception:
            pass
        self._send_cues()

    def _unwatch(self):
        for c in self._watched:
            try:
                c.remove_name_listener(self._send_cues)
                c.remove_time_listener(self._send_cues)
            except Exception:
                pass
        self._watched = []

    def _send_cues(self):
        try:
            cues = [[float(c.time), c.name] for c in self._song.cue_points]
            msg = json.dumps({"cues": cues})
            self._sock.sendto(msg.encode("utf-8"), ("127.0.0.1", PORT))
        except Exception:
            pass

    # Plugin delay: Live delays every track to match the slowest path (track chain, its groups' chains, a return,
    # then the master chain). Device.latency_in_ms is read where Live offers it.
    def _chain_ms(self, track):
        total = 0.0
        found = False
        try:
            for d in track.devices:
                v = getattr(d, "latency_in_ms", None)
                if v is not None:
                    found = True
                    total += float(v)
        except Exception:
            pass
        return total, found

    def _send_latency(self):
        s = self._song
        try:
            any_found = False
            worst = 0.0
            for t in s.tracks:
                ms, f = self._chain_ms(t)
                any_found = any_found or f
                g = getattr(t, "group_track", None) if getattr(t, "is_grouped", False) else None
                while g is not None:
                    gms, gf = self._chain_ms(g)
                    ms += gms
                    any_found = any_found or gf
                    g = getattr(g, "group_track", None) if getattr(g, "is_grouped", False) else None
                worst = max(worst, ms)
            for r in s.return_tracks:
                ms, f = self._chain_ms(r)
                any_found = any_found or f
                worst = max(worst, ms)
            master, f = self._chain_ms(s.master_track)
            any_found = any_found or f
            msg = json.dumps({"latency": worst + master, "tracks": worst, "master": master, "known": 1 if any_found else 0})
            self._sock.sendto(msg.encode("ascii"), ("127.0.0.1", PORT))
        except Exception:
            pass

    # Called by Live about every 100 ms: keeps Kipimo up to date even when nothing changes.
    def update_display(self):
        self._send()
        self._ticks += 1
        if self._ticks % 20 == 0:
            self._send_cues()
        if self._ticks % 10 == 5:
            self._send_latency()

    def disconnect(self):
        self._unwatch()
        try:
            self._song.remove_cue_points_listener(self._cues_changed)
        except Exception:
            pass
        for remove in ("remove_current_song_time_listener", "remove_is_playing_listener", "remove_tempo_listener"):
            try:
                getattr(self._song, remove)(self._send)
            except Exception:
                pass
        try:
            self._sock.close()
        except Exception:
            pass

    # The rest of the control-surface interface Live expects; Kipimo uses no MIDI.
    def connect_script_instances(self, instanciated_scripts):
        pass

    def refresh_state(self):
        pass

    def build_midi_map(self, midi_map_handle):
        pass

    def receive_midi(self, midi_bytes):
        pass

    def can_lock_to_devices(self):
        return False

    def lock_to_device(self, device):
        pass

    def unlock_from_device(self, device):
        pass

    def toggle_lock(self):
        pass

    def set_appointed_device(self, device):
        pass

    def suggest_input_port(self):
        return ""

    def suggest_output_port(self):
        return ""

    def suggest_map_mode(self, cc_no, channel):
        return -1

    def port_settings_changed(self):
        pass

    def instance_identifier(self):
        return self._c.instance_identifier()
