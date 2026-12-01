"""Put the captured AU messages into a Type 1 MIDI file with one lane per channel."""
import argparse
import struct
from pathlib import Path

def vlq(value):
    parts = [value & 127]
    while value > 127:
        value >>= 7
        parts.insert(0, (value & 127) | 128)
    return bytes(parts)

def track(name, messages, end):
    title = name.encode("ascii")
    content = bytearray(b"\x00\xff\x03" + vlq(len(title)) + title)
    previous = 0
    for tick, event in messages:
        content.extend(vlq(tick - previous) + event)
        previous = tick
    content.extend(vlq(max(0, end - previous)) + b"\xff\x2f\x00")
    return b"MTrk" + struct.pack(">I", len(content)) + content

def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("capture", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--title", default="Relay Study", help="ASCII name of the conductor track")
    args = parser.parse_args()
    ppq = 960
    tempo = round(60_000_000 / 112)
    names = ["Bass", "Pulse", "Glass", "Signal", "Kick", "Snare", "Hats", "Wood"]
    events = [[] for _ in names]
    for line in args.capture.read_text().splitlines():
        sample, status, a, b = map(int, line.split())
        tick = round(sample / 48000 * 112 / 60 * ppq)
        events[status & 15].append((tick, bytes((status, a, b))))
    end = ppq * 48
    conductor = [(0, b"\xff\x51\x03" + tempo.to_bytes(3, "big")),
                 (0, b"\xff\x58\x04\x04\x02\x18\x08")]
    chunks = [track(args.title, conductor, end)]
    chunks += [track(name, lane, end) for name, lane in zip(names, events)]
    args.output.write_bytes(b"MThd" + struct.pack(">IHHH", 6, 1, len(chunks), ppq) + b"".join(chunks))

if __name__ == "__main__":
    main()
