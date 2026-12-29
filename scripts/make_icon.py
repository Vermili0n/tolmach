"""Draws the app icon: 1024x1024, no transparency (App Store Connect refuses an alpha channel)."""
import sys

from PIL import Image, ImageDraw

SIZE = 1024
SCALE = 2  # draw larger, then shrink: smooth edges


def main(path: str) -> None:
    side = SIZE * SCALE
    image = Image.new("RGB", (side, side))
    pixels = image.load()
    top, bottom = (38, 86, 214), (112, 54, 190)
    for y in range(side):
        t = y / (side - 1)
        row = tuple(round(top[i] + (bottom[i] - top[i]) * t) for i in range(3))
        for x in range(side):
            pixels[x, y] = row

    draw = ImageDraw.Draw(image)
    # Sound bars: quiet - loud - quiet, as a voice coming in.
    heights = [0.18, 0.34, 0.56, 0.40, 0.62, 0.30, 0.16]
    bar = side * 0.062
    gap = side * 0.042
    total = len(heights) * bar + (len(heights) - 1) * gap
    x = (side - total) / 2
    for h in heights:
        half = side * h / 2
        draw.rounded_rectangle([x, side / 2 - half, x + bar, side / 2 + half], radius=bar / 2, fill=(255, 255, 255))
        x += bar + gap

    image.resize((SIZE, SIZE), Image.LANCZOS).save(path, "PNG")


if __name__ == "__main__":
    main(sys.argv[1])
