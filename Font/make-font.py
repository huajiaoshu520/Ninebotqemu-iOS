#!/usr/bin/env python3
"""Make the two offline preview fonts without shipping a prebuilt ROM."""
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

PANEL_CHARS = set(range(32,127)) | {ord(c) for c in '°℃℉−·•…↔↕↑↓←→▶◀▲▼⚠×²³'}

def serialize(font, family):
    for name_id, value in [(1,family), (2,"Regular"), (3,family+" 1.0"),
                           (4,family), (6,family.replace(" ","")+"-Regular"),
                           (16,family), (17,"Regular")]:
        font["name"].removeNames(nameID=name_id)
        font["name"].setName(value,name_id,3,1,0x409)
    buf = io.BytesIO()
    font.save(buf)
    return buf.getvalue()

def build(ttf):
    from fontTools.ttLib import TTFont
    from fontTools import subset
    from fontTools.varLib.instancer import instantiateVariableFont
    font = TTFont(ttf, recalcTimestamp=False)
    chars = PANEL_CHARS.copy()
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
    # The TFT rasterizer measures from the top of each line. Raise the
    # preview baseline by 0.12 em without changing line height or outlines.
    metrics = font["hhea"]
    if (font["head"].unitsPerEm, metrics.ascent, metrics.descent) != (1000, 1160, -288):
        raise ValueError("Preview font metrics changed; review the baseline calibration")
    metrics.ascent, metrics.descent = 1040, -408
    return serialize(font, "TFT Preview")

def build_digits(preview):
    from fontTools.ttLib import TTFont
    from fontTools import subset
    font = TTFont(io.BytesIO(preview), recalcTimestamp=False)
    sub = subset.Subsetter()
    sub.populate(unicodes=PANEL_CHARS)
    sub.subset(font)
    # Factory speed and charge labels use a separate face. The 140 px charge
    # label applies -40 px tracking. Allow ~121 px advance for ~81 px centres.
    # Keep the original line height and centre each outline in its new cell.
    font["hhea"].ascent, font["hhea"].descent = 860, -588
    advance = 862
    cmap = font.getBestCmap()
    for c in "0123456789":
        name = cmap[ord(c)]
        glyph = font["glyf"][name]
        dx = (advance - glyph.xMax - glyph.xMin) // 2
        glyph.coordinates.translate((dx, 0))
        glyph.recalcBounds(font["glyf"])
        font["hmtx"][name] = (advance, glyph.xMin)
    return serialize(font, "TFT Digits")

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
    digits = out/"Digits.ttf"
    notice = out/"Preview-OFL.txt"
    stamp = out/"stamp.sha256"
    key = digest(Path(__file__).read_bytes())
    def cache_stamp():
        return " ".join([key] + [digest(path.read_bytes()) for path in (target,digits,notice)])
    if all(path.exists() for path in (target,digits,notice,stamp)):
        if stamp.read_text() == cache_stamp():
            return
    sys.path.insert(0, str(tools.resolve()/TOOLS/"Lib"))
    data = build(ttf)
    large = build_digits(data)
    credit = b"TFT Preview and TFT Digits are 600-weight subsets of Noto Sans SC.\n" + GOOGLE.encode() + b"\n\n"
    text = credit + license_file.read_bytes()
    atomic_write(target, data)
    atomic_write(digits, large)
    atomic_write(notice, text)
    atomic_write(stamp, cache_stamp().encode("ascii"))
    print(f"{target}: {len(data)} bytes, {digits}: {len(large)} bytes")

if __name__ == '__main__':
    main()
