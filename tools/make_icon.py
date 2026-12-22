"""Generate a 1024x1024 SportzX app icon (no transparency; iOS rounds corners).
Run: python tools/make_icon.py  ->  SportzX/Assets.xcassets/AppIcon.appiconset/icon-1024.png
"""
from pathlib import Path
from PIL import Image, ImageDraw, ImageFont

S = 1024
out = Path(__file__).resolve().parents[1] / "SportzX/Assets.xcassets/AppIcon.appiconset/icon-1024.png"
out.parent.mkdir(parents=True, exist_ok=True)

img = Image.new("RGB", (S, S), "#0B1020")
d = ImageDraw.Draw(img)

# vertical brand gradient (deep navy -> green)
top, bot = (11, 16, 32), (16, 60, 34)
for y in range(S):
    t = y / S
    d.line([(0, y), (S, y)], fill=tuple(int(top[i] + (bot[i] - top[i]) * t) for i in range(3)))

# green "play / pitch" ring
cx = cy = S // 2
r = int(S * 0.34)
d.ellipse([cx - r, cy - r, cx + r, cy + r], outline="#2ee06a", width=int(S * 0.035))
# centre line + spot (football-pitch motif)
d.line([(cx, cy - r), (cx, cy + r)], fill="#2ee06a", width=int(S * 0.02))
d.ellipse([cx - int(S*0.05), cy - int(S*0.05), cx + int(S*0.05), cy + int(S*0.05)],
          outline="#2ee06a", width=int(S * 0.02))

# "SX" monogram
def load_font(sz):
    for name in ("arialbd.ttf", "Arial Bold.ttf", "DejaVuSans-Bold.ttf", "seguisb.ttf", "arial.ttf"):
        try:
            return ImageFont.truetype(name, sz)
        except OSError:
            continue
    return ImageFont.load_default()

font = load_font(int(S * 0.30))
text = "SX"
tb = d.textbbox((0, 0), text, font=font)
tw, th = tb[2] - tb[0], tb[3] - tb[1]
d.text(((S - tw) / 2 - tb[0], (S - th) / 2 - tb[1]), text, font=font, fill="#FFFFFF")

img.save(out, "PNG")
print("wrote", out, img.size)
