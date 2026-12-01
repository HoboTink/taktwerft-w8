"""Regenerate the original audition icon. Packaging uses the included .icns."""
from pathlib import Path
from PIL import Image, ImageDraw, ImageFilter

side = 1024
base = Image.new("RGBA", (side, side))
shadow = Image.new("RGBA", base.size)
ImageDraw.Draw(shadow).rounded_rectangle((78, 98, 946, 960), radius=195, fill=(0, 0, 0, 95))
base.alpha_composite(shadow.filter(ImageFilter.GaussianBlur(22)))
draw = ImageDraw.Draw(base)
draw.rounded_rectangle((78, 65, 946, 931), radius=196, fill="#939481")
draw.rounded_rectangle((78, 58, 946, 917), radius=196, fill="#d9dac5")
draw.rounded_rectangle((123, 106, 901, 867), radius=157, fill="#26342c")
for i in range(4):
    x = 223 + i * 151
    top = 530 - i * 93
    draw.rounded_rectangle((x, top, x + 102, 715), radius=13, fill="#f1945d")
    draw.rounded_rectangle((x, top - 83, x + 102, top - 44), radius=9, fill="#f1945d")
base.save(Path(__file__).resolve().parents[1] / "host" / "Audition.icns", format="ICNS")
