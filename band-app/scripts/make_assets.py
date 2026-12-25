#!/usr/bin/env python3
"""Draws the band app's pictures. Change the colours here, run it, then rebuild the .rpk.

    pip install cairosvg pillow && python3 scripts/make_assets.py
"""
import io
import json
import math
from pathlib import Path

import cairosvg
from PIL import Image, ImageDraw, ImageFont

ACCENT, LIGHT, GREY, TRACK = '#7DB5A8', '#E4E7E8', '#A9AFB8', '#23262B'
AMBER, RED = '#D9A35B', '#C4554D'
HERE = Path(__file__).resolve().parent
OUT = HERE.parent / 'src' / 'common'


def save(im, path):
    path = OUT / path
    path.parent.mkdir(parents=True, exist_ok=True)
    im.quantize(64, method=Image.Quantize.FASTOCTREE).save(path)


def svg(body, w, h, view=None):
    view = view or f'0 0 {w} {h}'
    data = cairosvg.svg2png(
        f'<svg xmlns="http://www.w3.org/2000/svg" width="{w}" height="{h}" viewBox="{view}">{body}</svg>'.encode(),
        output_width=w * 4, output_height=h * 4)
    return Image.open(io.BytesIO(data)).convert('RGBA').resize((w, h), Image.LANCZOS)


# --- arrows, on a 100 x 100 grid -------------------------------------------------------------
MIRROR = '<g transform="translate(100 0) scale(-1 1)">%s</g>'
LEFT = '<path d="M76 88 V52 Q76 37 61 37 H15 M38 14 L15 37 L38 60"/>'
SLIGHT = '<path d="M66 88 V62 Q66 56 62 52 L24 14 M24 44 V14 H54"/>'
ARROWS = {
    'left': LEFT, 'right': MIRROR % LEFT,
    'slight_left': SLIGHT, 'slight_right': MIRROR % SLIGHT,
    'straight': '<path d="M50 88 V14 M24 40 L50 14 L76 40"/>',
    'uturn': '<path d="M78 88 V38 Q78 14 54 14 Q30 14 30 38 V80 M10 60 L30 80 L50 60"/>',
}


def pin(color):
    return (f'<path fill="{color}" d="M50 8 C30 8 16 23 16 41 C16 65 50 94 50 94 C50 94 84 65 84 41 C84 23 70 8 50 8 Z"/>'
            '<path fill="none" stroke="#000" stroke-width="9" stroke-linecap="round" stroke-linejoin="round" d="M36 42 L46 52 L65 32"/>')


for name, path in ARROWS.items():
    def draw(color, size):
        return svg(f'<g fill="none" stroke="{color}" stroke-width="15" stroke-linecap="round" stroke-linejoin="round">{path}</g>',
                   size, size, '0 0 100 100')
    save(draw(ACCENT, 92), f'arrows/{name}.png')
    save(draw(LIGHT, 164), f'arrows_big/{name}.png')
    save(draw(ACCENT, 92).rotate(-90), f'arrows_land/{name}.png')
save(svg(pin(ACCENT), 92, 92, '0 0 100 100'), 'arrows/arrive.png')
save(svg(pin(ACCENT), 92, 92, '0 0 100 100').rotate(-90), 'arrows_land/arrive.png')
save(svg(pin(ACCENT), 128, 128, '0 0 100 100'), 'pin.png')
save(svg(f'<path fill="{ACCENT}" stroke="{ACCENT}" stroke-width="4" stroke-linejoin="round" d="M22 4 L40 43 L22 34 L4 43 Z"/>', 44, 48), 'logo.png')

# --- digits ----------------------------------------------------------------------------------
glyphs = {}


def digits(prefix, size, height, base, color, units=()):
    font = ImageFont.truetype(str(HERE / 'BarlowCondensed-SemiBold.ttf'), size)
    items = [(c, c, font, color) for c in '0123456789']
    if units:
        small = ImageFont.truetype(str(HERE / 'BarlowCondensed-SemiBold.ttf'), round(size * 0.42))
        items += [('dot', '.', font, color)] + [(u, u, small, units[1]) for u in units[0]]
    table = {}
    for key, text, f, c in items:
        gap = 6 if text in ('m', 'km') else 0
        w = math.ceil(f.getlength(text)) + gap
        im = Image.new('RGBA', (w, height), c + '00')
        ImageDraw.Draw(im).text((gap, base), text, font=f, fill=c, anchor='ls')
        save(im, f'digits/{prefix}_{key}.png')
        table[key] = w
    glyphs[prefix] = {'h': height, 'w': table}


digits('n', 84, 64, 61, LIGHT, (('m', 'km'), GREY))
digits('t', 128, 96, 93, LIGHT, (('m',), LIGHT))
digits('h', 156, 116, 112, LIGHT)
digits('a', 156, 116, 112, ACCENT)
(OUT / 'glyphs.js').write_text('// Written by scripts/make_assets.py\nexport default ' + json.dumps(glyphs) + '\n')

# --- progress rim: four corner arcs in quarter steps; the straight sides are plain boxes --------
C, R = 106, 101
CORNERS = {'tr': (-90, 106, 0), 'br': (0, 106, 414), 'bl': (90, 0, 414), 'tl': (180, 0, 0)}
for name, (start, x, y) in CORNERS.items():
    cy = 106 if y == 0 else 414

    def arc(deg):
        a, b = math.radians(start), math.radians(start + deg)
        return (f'M{C + R * math.cos(a):.2f} {cy + R * math.sin(a):.2f} '
                f'A{R} {R} 0 0 1 {C + R * math.cos(b):.2f} {cy + R * math.sin(b):.2f}')
    for step in range(5):
        body = f'<path fill="none" stroke="{TRACK}" stroke-width="6" d="{arc(90)}"/>'
        if step:
            body += f'<path fill="none" stroke="{ACCENT}" stroke-width="6" d="{arc(90 * step / 4)}"/>'
        save(svg(body, 106, 106, f'{x} {y} 106 106'), f'rim/{name}_{step}.png')

# --- road signs ------------------------------------------------------------------------------
sign_font = {n: ImageFont.truetype(str(HERE / 'BarlowCondensed-SemiBold.ttf'), s * 4) for n, s in ((2, 29), (3, 24))}
for limit in range(10, 121, 10):
    im = Image.new('RGBA', (184, 184), RED + '00')
    d = ImageDraw.Draw(im)
    d.ellipse((2, 2, 181, 181), fill=RED)
    d.ellipse((24, 24, 159, 159), fill=LIGHT)
    d.text((92, 92), str(limit), font=sign_font[len(str(limit))], fill='#000000', anchor='mm')
    save(im.resize((46, 46), Image.LANCZOS), f'signs/limit_{limit}.png')
save(svg(f'<path fill="{AMBER}" d="M3 8 h5 l2 -3 h8 l2 3 h5 a2 2 0 0 1 2 2 v11 a2 2 0 0 1 -2 2 h-22 a2 2 0 0 1 -2 -2 v-11 a2 2 0 0 1 2 -2 Z"/>'
         '<circle cx="14" cy="15" r="4.500" fill="none" stroke="#17191C" stroke-width="2.500"/>', 28, 28), 'signs/cam.png')
save(svg(f'<rect x="8" y="1" width="12" height="26" rx="6" fill="{GREY}"/>'
         f'<circle cx="14" cy="7" r="3" fill="{RED}"/><circle cx="14" cy="14" r="3" fill="{AMBER}"/><circle cx="14" cy="21" r="3" fill="#3F7F70"/>', 28, 28), 'signs/sig.png')
