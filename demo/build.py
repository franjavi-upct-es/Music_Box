#!/usr/bin/env python3
"""Builds the clickable screens demo (build/demo) from the design export.

    python3 demo/build.py [design.html] [out]

The export (demo/design.html) packs each screen as a page of its own, with
React and the design runtime. The demo doesn't use either: it takes each
screen's template and its small Component class and writes them all into
one screens.js, which demo/app.js renders in a single page. Output:

    index.html  app.js  screens.js  fonts/*.woff2

Static files only; nothing is fetched from a CDN.
"""

import base64
import gzip
import html
import json
import re
import shutil
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
SRC = Path(sys.argv[1]) if len(sys.argv) > 1 else HERE / "design.html"
OUT = Path(sys.argv[2]) if len(sys.argv) > 2 else HERE.parent / "build" / "demo"

# Board title in the export → the name the screens link to (X.dc.html).
NAMES = {
    "Dashboard — online": "Main",
    "Dashboard — offline, pending": "MainOffline",
    "Library overview": "Library",
    "Category detail — Music": "Category",
    "Audio detail": "AudioDetail",
    "Messages overview": "Messages",
    "Record message": "Record",
    "Message preview": "Preview",
    "Message delivery": "Delivery",
    "Welcome": "Welcome",
    "Create account": "CreateAccount",
    "Create elderly profile": "CreateProfile",
    "Connect device (BLE)": "ConnectDevice",
    "Setup completed": "SetupDone",
    "Routine overview": "Routines",
    "Create routine (scrolling)": "CreateRoutine",
    "Routine detail": "RoutineDetail",
    "More": "More",
    "Family members": "Family",
    "Invite member": "Invite",
    "Permissions": "Permissions",
    "Device overview": "Device",
    "NFC card management": "NfcCards",
    "Dial configuration": "Dial",
    "Device settings (scrolling)": "DeviceSettings",
    "Connection settings": "Connection",
}
FONTS = {"DM Sans": "fonts/dm-sans-latin.woff2", "Fraunces": "fonts/fraunces-latin.woff2"}

# Mistakes in the export where a placeholder was pasted instead of its value:
# list rows end in their label plus "R" where a chevron belongs, and icon
# tiles / chips have "background:G" (or the row border pasted before it).
CHEVRON = (
    '<svg width="18" height="18" viewBox="0 0 24 24" fill="none" stroke="#8C7D70" '
    'stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true" '
    'style="flex:none"><path d="M9 5l7 7-7 7"></path></svg>'
)
TILE = "background:#EDE6DC;"  # the design's own icon-tile colour

STATIC_LOGIC = re.compile(r"^\s*class Component extends DCLogic \{\s*renderVals\(\) \{\s*return \{\};\s*\}\s*\}\s*$")


def bundle(text: str, kind: str):
    m = re.search(r'<script type="__bundler/' + kind + r'">\s*(.*?)\s*</script>', text, re.S)
    return json.loads(m.group(1)) if m else None


def unpack(entry) -> bytes:
    data = base64.b64decode(entry["data"])
    return gzip.decompress(data) if entry.get("compressed") else data


def write(path: str, data: bytes) -> None:
    target = OUT / path
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_bytes(data)


def repair(name: str, template: str) -> str:
    template, rows = re.subn(r"(</span></span>)[^<>]{1,40}R(</a>)", r"\1" + CHEVRON + r"\2", template)
    template, tiles = re.subn(r"background:(?:border-top:1px solid #EFE6DA)?G;", TILE, template)
    if rows or tiles:
        print(f"  {name}: repaired {rows} chevron(s) and {tiles} background(s) from the export")
    return template


def fonts(page: str, manifest: dict) -> None:
    """The latin subsets are packed in each screen; keep one copy of each."""
    for block in re.findall(r"@font-face\s*\{[^}]*\}", page):
        family = re.search(r"font-family:\s*'([^']+)'", block).group(1)
        src = re.search(r'src:\s*url\("?([^")]+)"?\)', block).group(1)
        if src in manifest and family in FONTS and not (OUT / FONTS[family]).exists():
            write(FONTS[family], unpack(manifest[src]))


def screen(name: str, page: str) -> dict:
    manifest = bundle(page, "manifest")
    template = bundle(page, "template")
    fonts(template, manifest)

    body = template.split("<x-dc>", 1)[1].rsplit("</x-dc>", 1)[0]
    body = re.sub(r"<helmet>.*?</helmet>", "", body, flags=re.S).strip()
    # The runtime's spellings → plain HTML the browser parses itself (the
    # parser restores viewBox's capital B inside <svg>).
    body = (
        body.replace("sc-camel-view-box=", "viewBox=")
        .replace("sc-camel-read-only=", "readonly=")
        .replace("sc-camel-on-click=", "data-on-click=")
        .replace("sc-camel-on-change=", "data-on-change=")
        .replace("<sc-raw-select", "<select")
        .replace("</sc-raw-select>", "</select>")
    )
    body = re.sub(r'\s+hint-placeholder-[\w-]+="[^"]*"', "", body)
    body = repair(name, body)

    logic = re.search(r'<script type="text/x-dc"[^>]*>(.*?)</script>', template, re.S)
    code = logic.group(1).strip() if logic else ""
    return {"html": body, "logic": None if not code or STATIC_LOGIC.match(code) else code}


def main() -> None:
    if not SRC.is_file():
        sys.exit(f"Design export not found: {SRC}")
    outer = SRC.read_text(encoding="utf-8")
    manifest = bundle(outer, "manifest")
    board = bundle(outer, "template")
    titles = {u: html.unescape(t) for u, t in re.findall(r'about:blank#([0-9a-f-]{36})" title="([^"]+)"', board)}

    missing = set(NAMES) - set(titles.values())
    if missing:
        sys.exit(f"Screens not found in the export: {', '.join(sorted(missing))}")

    shutil.rmtree(OUT, ignore_errors=True)
    screens = {}
    for uuid, title in titles.items():
        name = NAMES.get(title)
        if not name:
            print(f"  skipped a screen the demo doesn't know: {title}")
            continue
        screens[name] = screen(name, unpack(manifest[uuid]).decode("utf-8"))

    # Each Component class becomes a function that receives DCLogic, so
    # the browser parses it once with the rest of the file (no eval).
    parts = ["// Generated by demo/build.py from the design export. Do not edit.", "window.MB_SCREENS = {"]
    for name, s in screens.items():
        logic = f"(DCLogic) => {{\n{s['logic']}\nreturn Component;\n}}" if s["logic"] else "null"
        parts.append(f"{json.dumps(name)}: {{ html: {json.dumps(s['html'], ensure_ascii=False)}, logic: {logic} }},")
    parts.append("};")
    write("screens.js", "\n".join(parts).encode("utf-8"))

    for f in ("index.html", "app.js"):
        write(f, (HERE / f).read_bytes())
    for family, path in FONTS.items():
        if not (OUT / path).exists():
            sys.exit(f"Font not found in the export: {family}")
    print(f"Demo built in {OUT} ({len(screens)} screens)")


if __name__ == "__main__":
    main()
