"""Films the code a computer shows, a little turned and blurred, for the pretend camera in together.js."""
import json, math, sys
from PIL import Image, ImageDraw, ImageFilter
rows = json.load(open(sys.argv[1])); n = len(rows); d = 12; side = int((n + 7) * d); mid = side / 2
paper = Image.new("RGB", (side, side), "#f4effd"); pen = ImageDraw.Draw(paper)
for y in range(n):
    for x in range(n):
        px, py = (x + 4) * d, (y + 4) * d
        eye = x < 7 and y < 7 or x >= n - 7 and y < 7 or x < 7 and y >= n - 7
        if rows[y][x] == "1" and (eye or math.hypot(px - mid, py - mid) >= d * 5.6):
            r = d / 2
            (pen.rectangle if eye else pen.ellipse)((px - r, py - r, px + r, py + r), fill="#43208c")
r = d * 3.2; pen.ellipse((mid - r, mid - r, mid + r, mid + r), fill="#07030f")
view = Image.new("RGB", (1280, 720), "#15131a")
shot = paper.resize((470, 470), Image.LANCZOS).rotate(7, expand=True, resample=Image.BICUBIC, fillcolor="#15131a")
view.paste(shot, (370, 90)); view = view.filter(ImageFilter.GaussianBlur(1))
with open(sys.argv[2], "wb") as f:
    for _ in range(10): view.save(f, "JPEG", quality=85)
