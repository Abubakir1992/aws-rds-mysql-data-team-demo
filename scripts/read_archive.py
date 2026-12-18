"""Turn downloaded CloudWatch Firehose archive envelopes into JSON lines."""
import argparse
import gzip
import json
from pathlib import Path
p = argparse.ArgumentParser(description=__doc__)
p.add_argument("archive", type=Path)
a = p.parse_args()
raw = a.archive.read_bytes()
if raw.startswith(b"\x1f\x8b"):
    raw = gzip.decompress(raw)
s = raw.decode()
decoder = json.JSONDecoder()
while s.strip():
    obj, consumed = decoder.raw_decode(s.lstrip())
    s = s.lstrip()[consumed:]
    for entry in obj.get("logEvents", []):
        print(json.dumps({"group":obj.get("logGroup"),"stream":obj.get("logStream"),**entry}))
