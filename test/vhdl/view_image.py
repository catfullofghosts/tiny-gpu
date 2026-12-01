#!/usr/bin/env python3
"""Render the tb_image.vhd dump (image_dump.txt) as an HTML page and open it.

Shows input / blurred / thresholded images as enlarged greyscale grids with the
pixel values printed on top, next to the expected (reference) images, plus a
diff panel marking every pixel where the GPU result differs from the reference.
Standard library only.

usage: view_image.py [image_dump.txt] [-o out.html] [--no-open]
"""
import argparse
import html
import os
import re
import sys
import webbrowser

CELL = 56  # px per image pixel


def load(path):
    w = h = None
    rows = []
    with open(path) as f:
        for line in f:
            line = line.strip()
            if line.startswith("#"):
                m = re.search(r"W=(\d+) H=(\d+)", line)
                if m:
                    w, h = int(m[1]), int(m[2])
            elif line:
                rows.append([int(x) for x in line.split()])
    if not w or not rows:
        sys.exit(f"{path}: no image data (did the simulation reach the dump?)")
    return w, h, rows


def grid(title, vals, w, h, ref=None):
    """SVG greyscale grid; if ref is given, pixels differing from it get a red frame."""
    out = [f'<div class="panel"><h3>{html.escape(title)}</h3>'
           f'<svg width="{w*CELL}" height="{h*CELL}" font-family="monospace" font-size="14">']
    for i, v in enumerate(vals):
        x, y = (i % w) * CELL, (i // w) * CELL
        fg = "#000" if v > 127 else "#fff"
        out.append(f'<rect x="{x}" y="{y}" width="{CELL}" height="{CELL}" fill="rgb({v},{v},{v})" '
                   f'stroke="#444" stroke-width="1"/>')
        out.append(f'<text x="{x+CELL/2}" y="{y+CELL/2+5}" text-anchor="middle" fill="{fg}">{v}</text>')
        if ref is not None and ref[i] != v:
            out.append(f'<rect x="{x+2}" y="{y+2}" width="{CELL-4}" height="{CELL-4}" fill="none" '
                       f'stroke="red" stroke-width="4"><title>pixel {i}: got {v}, expected {ref[i]}</title></rect>')
    out.append("</svg></div>")
    return "".join(out)


def main():
    here = os.path.dirname(os.path.abspath(__file__))
    ap = argparse.ArgumentParser()
    ap.add_argument("dump", nargs="?", default="image_dump.txt")
    ap.add_argument("-o", "--out", default=None)
    ap.add_argument("--no-open", action="store_true")
    a = ap.parse_args()

    w, h, rows = load(a.dump)
    rows.sort()
    col = lambda k: [r[k] for r in rows]
    src, blur, thr, blur_ref, thr_ref = (col(k) for k in range(1, 6))
    bad_b = sum(1 for g, e in zip(blur, blur_ref) if g != e)
    bad_t = sum(1 for g, e in zip(thr, thr_ref) if g != e)
    ok = bad_b == 0 and bad_t == 0

    body = [
        f'<h1>tb_image &mdash; <span style="color:{"#2a2" if ok else "#d22"}">'
        f'{"PASS" if ok else "FAIL"}</span></h1>',
        f'<p>{w}x{h} image, blur mismatches: <b>{bad_b}</b>, threshold mismatches: <b>{bad_t}</b>. '
        f'Red frames mark pixels where the GPU differs from the reference.</p>',
        '<div class="row">', grid("1. Input", src, w, h), '</div>',
        '<h2>Blur (horizontal 1-2-1)</h2><div class="row">',
        grid("GPU result", blur, w, h, blur_ref), grid("Reference", blur_ref, w, h), '</div>',
        '<h2>Threshold (&ge;128 &rarr; 255)</h2><div class="row">',
        grid("GPU result", thr, w, h, thr_ref), grid("Reference", thr_ref, w, h), '</div>',
    ]
    page = ("<!doctype html><meta charset=utf-8><title>tb_image</title><style>"
            "body{font-family:sans-serif;margin:20px;background:#eee}"
            ".row{display:flex;gap:30px;flex-wrap:wrap}.panel h3{margin:4px 0}</style>" + "".join(body))

    out = a.out or os.path.join(os.path.dirname(os.path.abspath(a.dump)), "image_view.html")
    with open(out, "w", encoding="utf-8") as f:
        f.write(page)
    print(f"{'PASS' if ok else 'FAIL'}: wrote {out}")
    if not a.no_open:
        webbrowser.open("file:///" + os.path.abspath(out).replace("\\", "/"))
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
