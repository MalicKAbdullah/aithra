"""Draws the eval's pictures, so their answers are known: python pictures.py DIR"""

import os
import sys

from PIL import Image, ImageDraw, ImageFont

W, H = 1024, 768


def font(size):
    # Pillow's own scalable font, so the pictures are the same on any computer.
    return ImageFont.load_default(size)


def canvas(color="white", size=(W, H)):
    image = Image.new("RGB", size, color)
    return image, ImageDraw.Draw(image)


def lines(draw, rows, x=70, y=60, size=44, step=70, fill="black"):
    for i, row in enumerate(rows):
        draw.text((x, y + i * step), row, fill=fill, font=font(size))


def invoice():
    im, d = canvas()
    lines(d, ["NORTHWIND SUPPLIES", "Invoice no. 48291", "Date: 14 March 2026",
              "Printer paper   x4     $36.00", "Ink cartridge   x2     $81.45",
              "Desk lamp       x1     $42.10", "TOTAL DUE          $159.55"])
    return im


def receipt():
    im, d = canvas("#f7f4ea", (640, 900))
    lines(d, ["CORNER CAFE", "Table 7", "2 Cappuccino     9.00", "1 Blueberry muffin 3.75",
              "1 Lentil soup    7.50", "Subtotal   20.25", "Tax         1.62", "Total      21.87"], size=38)
    return im


def circles():
    im, d = canvas()
    for x, y in [(150, 180), (480, 140), (820, 220), (260, 540), (700, 560)]:
        d.ellipse((x - 80, y - 80, x + 80, y + 80), fill="#1f6fd6")
    return im


def shapes():
    im, d = canvas()
    d.polygon([(60, 640), (200, 380), (340, 640)], fill="green")
    d.rectangle((410, 380, 640, 640), fill="red")
    d.ellipse((720, 380, 970, 640), fill="yellow", outline="black", width=4)
    return im


def bars():
    im, d = canvas()
    d.text((330, 30), "Rainfall by month (mm)", fill="black", font=font(38))
    for i, (name, v) in enumerate([("Jan", 42), ("Feb", 65), ("Mar", 118), ("Apr", 80), ("May", 27)]):
        x = 110 + i * 175
        d.rectangle((x, 660 - v * 4, x + 110, 660), fill="#c0562b")
        d.text((x + 22, 675), name, fill="black", font=font(38))
        d.text((x + 25, 660 - v * 4 - 48), str(v), fill="black", font=font(36))
    return im


def sign():
    im, d = canvas("#7fb2dd")
    d.rectangle((490, 480, 534, 768), fill="#777777")
    d.rectangle((160, 170, 864, 480), fill="#0b6b3a", outline="white", width=10)
    d.text((215, 215), "Harbour Road", fill="white", font=font(84))
    d.text((330, 340), "Exit 27B", fill="white", font=font(84))
    return im


def menu():
    im, d = canvas("#22302b")
    lines(d, ["TODAY'S MENU", "Margherita pizza      11", "Mushroom risotto     14",
              "Grilled salmon        19", "Chocolate tart          6"], size=56, step=120, fill="white")
    return im


def sheet():
    im, d = canvas()
    rows = [["Name", "City", "Score"], ["Amina", "Lahore", "87"], ["Diego", "Lima", "92"],
            ["Hana", "Osaka", "78"], ["Piotr", "Gdansk", "95"]]
    for r, row in enumerate(rows):
        for c, cell in enumerate(row):
            x, y = 80 + c * 290, 90 + r * 115
            d.rectangle((x, y, x + 290, y + 115), outline="black", width=3)
            d.text((x + 25, y + 30), cell, fill="black", font=font(46))
    return im


def sum_():
    im, d = canvas()
    d.text((180, 300), "3x + 7 = 28", fill="black", font=font(120))
    return im


def note():
    im, d = canvas("#fff3a6", (800, 800))
    lines(d, ["Wi-Fi", "network: Bluebird-5G", "password: tulip-4471-moss"], y=200, size=52, step=130)
    return im


def door():
    im, d = canvas("#dddddd", (768, 1024))
    d.rectangle((150, 120, 620, 1000), fill="#8b1e1e")
    d.text((330, 260), "214", fill="white", font=font(110))
    d.ellipse((540, 560, 590, 610), fill="gold")
    return im


def card(color, word):
    im, d = canvas(color, (640, 480))
    d.text((120, 180), word, fill="white", font=font(100))
    return im


PICTURES = {
    "invoice": invoice, "receipt": receipt, "circles": circles, "shapes": shapes, "bars": bars,
    "sign": sign, "menu": menu, "sheet": sheet, "sum": sum_, "note": note, "door": door,
    "falcon": lambda: card("#7a1fa2", "FALCON"),
    "river": lambda: card("#00695c", "RIVER"),
    "candle": lambda: card("#b23c17", "CANDLE"),
}

if __name__ == "__main__":
    out = sys.argv[1]
    os.makedirs(out, exist_ok=True)
    for name, draw in PICTURES.items():
        # As the app stores a picked photo (Media.normalizeImage).
        draw().save(os.path.join(out, f"{name}.jpg"), "JPEG", quality=88)
