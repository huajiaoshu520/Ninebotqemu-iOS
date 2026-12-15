#!/usr/bin/env python3
"""Make an offline preview TTF with no prebuilt ROM or local font dependency."""
import argparse
import hashlib
import io
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
GOOGLE = "https://raw.githubusercontent.com/google/fonts/a85815a42757630ce188fdad368c2dfc444d4773/ofl/notosanssc/"
VERSION = "4.60.1"
TOOLS = f"fonttools-{VERSION}"
INPUTS = {
    "NotoSansSC.ttf": (GOOGLE+"NotoSansSC%5Bwght%5D.ttf",
        "a3041811a78c361b1de50f953c805e0244951c21c5bd412f7232ef0d899af0da"),
    "OFL.txt": (GOOGLE+"OFL.txt",
        "1c05c68c34f9708415aada51f17e1b0092d2cea709bf4a94cd38114f9e73d7d9"),
    TOOLS+".zip": ("https://codeload.github.com/fonttools/fonttools/zip/refs/tags/"+VERSION,
        "a18e718175e8900d663b38ca68b79dddd9bda216417dde4f24618b903586e8b8"),
}

def digest(data):
    return hashlib.sha256(data).hexdigest()

def atomic_write(path, data):
    with tempfile.NamedTemporaryFile(dir=path.parent,delete=False) as f:
        f.write(data)
    Path(f.name).replace(path)

def ensure_input(cache, name, offline):
    path = cache/name
    url, expected = INPUTS[name]
    if path.exists():
        if digest(path.read_bytes()) != expected:
            raise SystemExit(f"SHA-256 mismatch: {path}. Remove the incorrect cache file and retry.")
    else:
        if offline:
            raise SystemExit(f"Offline build needs {path}")
        print(f"Downloading {name}", flush=True)
        data = subprocess.check_output(["curl","-q","--fail","--silent","--show-error",
            "--location","--proto","=https","--retry","2","--connect-timeout","20","--max-time","180",url])
        if digest(data) != expected:
            raise SystemExit(f"Unexpected SHA-256 for {url}")
        atomic_write(path, data)
    return path

def build(ttf):
    from fontTools.ttLib import TTFont
    from fontTools import subset
    from fontTools.varLib.instancer import instantiateVariableFont
    font = TTFont(ttf, recalcTimestamp=False)
    chars = set(range(32,127)) | {ord(c) for c in '°℃℉−·•…↔↕↑↓←→▶◀▲▼⚠×²³'}
    for lead in range(0xa1,0xf8):
        for trail in range(0xa1,0xff):
            c = bytes([lead,trail]).decode("gb2312","ignore")
            if c:
                chars.add(ord(c))
    options = subset.Options()
    options.hinting = False
    options.layout_features = []
    options.drop_tables += ['BASE','GPOS','GSUB','GDEF','vhea','vmtx','VORG']
    sub = subset.Subsetter(options=options)
    sub.populate(unicodes=chars)
    sub.subset(font)
    instantiateVariableFont(font, {"wght":600}, inplace=True)
    for name_id, value in [(1,"TFT Preview"), (2,"Regular"), (3,"TFT Preview 1.0"),
                           (4,"TFT Preview"), (6,"TFTPreview-Regular"),(16,"TFT Preview"), (17,"Regular")]:
        font["name"].removeNames(nameID=name_id)
        font["name"].setName(value,name_id,3,1,0x409)
    buf = io.BytesIO()
    font.save(buf)
    return buf.getvalue()

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--offline", action="store_true")
    parser.add_argument("--out", type=Path, default=ROOT/"Build"/"Font")
    parser.add_argument("--cache", type=Path)
    args = parser.parse_args()
    out = args.out
    out.mkdir(parents=True,exist_ok=True)
    cache = args.cache or out/"downloads"
    cache.mkdir(parents=True,exist_ok=True)
    ttf, license_file, tools = [ensure_input(cache, k,args.offline) for k in INPUTS]
    target = out/"Preview.ttf"
    notice = out/"Preview-OFL.txt"
    stamp = out/"stamp.sha256"
    key = digest(Path(__file__).read_bytes())
    if target.exists() and notice.exists() and stamp.exists():
        if stamp.read_text() == key + " " + digest(target.read_bytes()) + " " + digest(notice.read_bytes()):
            return
    sys.path.insert(0, str(tools.resolve()/TOOLS/"Lib"))
    data = build(ttf)
    credit = b"TFT Preview is a 600-weight subset of Noto Sans SC.\n" + GOOGLE.encode() + b"\n\n"
    text = credit + license_file.read_bytes()
    atomic_write(target, data)
    atomic_write(notice, text)
    atomic_write(stamp, (key+" "+digest(data)+" "+digest(text)).encode("ascii"))
    print(f"{target}: {len(data)} bytes")

if __name__ == '__main__':
    main()
