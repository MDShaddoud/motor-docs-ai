"""Create clearly FAKE test documents for Motor Docs AI evaluation.

Every card is stamped "SAMPLE - NOT A REAL DOCUMENT", uses invented
names, numbers and dates, and copies no real logo or official design.
It also writes eval/labels.json (the ground truth) automatically.
"""
import json
import random
from datetime import date, timedelta
from pathlib import Path

from PIL import Image, ImageDraw, ImageFont

random.seed(42)  # same "random" values every run -> the test set never changes

OUT_DIR = Path("eval/docs")
LABELS_FILE = Path("eval/labels.json")
PER_TYPE = 8  # 8 x 3 document types = 24 test documents

FIRST = ["Ahmed", "Omar", "Khalid", "Yousef", "Rami", "Sara", "Lina", "Huda",
         "Faisal", "Nour", "Tariq", "Maya", "Hassan", "Rana", "Ziad", "Dina"]
LAST = ["Saleh", "Haddad", "Nasser", "Karim", "Mansour", "Fares", "Aziz",
        "Rahman", "Qasim", "Darwish", "Hamdan", "Jaber"]
EMIRATES = ["Dubai", "Sharjah", "Abu Dhabi", "Ajman"]

DOC_TYPES = {
    "emirates_id": "IDENTITY CARD",
    "driving_license": "DRIVING LICENCE",
    "mulkiya": "VEHICLE REGISTRATION (MULKIYA)",
}


def font(size):
    for name in ("arial.ttf", "DejaVuSans.ttf"):
        try:
            return ImageFont.truetype(name, size)
        except OSError:
            pass
    return ImageFont.load_default(size=size)


def random_date(start_year, end_year):
    start = date(start_year, 1, 1)
    days = (date(end_year, 12, 31) - start).days
    return start + timedelta(days=random.randint(0, days))


def make_card(title, rows):
    img = Image.new("RGB", (1000, 630), "white")
    d = ImageDraw.Draw(img)
    d.rectangle([0, 0, 1000, 90], fill=(40, 70, 110))
    d.text((30, 25), f"{title} - TEST SAMPLE", fill="white", font=font(36))
    y = 140
    for label, value in rows:
        d.text((40, y), f"{label}:", fill=(90, 90, 90), font=font(30))
        d.text((360, y), value, fill="black", font=font(34))
        y += 70
    # big diagonal watermark so nobody can mistake it for a real document
    mark = Image.new("RGBA", img.size, (0, 0, 0, 0))
    ImageDraw.Draw(mark).text((120, 280), "SAMPLE - NOT A REAL DOCUMENT",
                              fill=(200, 0, 0, 90), font=font(46))
    mark = mark.rotate(18, center=(500, 315))
    img.paste(mark, (0, 0), mark)
    return img


def main():
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    labels = {}
    n = 0
    for doc_type, title in DOC_TYPES.items():
        for _ in range(PER_TYPE):
            n += 1
            name = f"{random.choice(FIRST)} {random.choice(LAST)}"
            expiry = random_date(2025, 2029)  # some already expired on purpose
            rows = [("Name", name), ("Expiry Date", expiry.strftime("%d/%m/%Y"))]
            truth = {"doc_type": doc_type, "name_on_doc": name,
                     "expiry_date": expiry.isoformat()}

            if doc_type == "emirates_id":
                rows.insert(1, ("ID Number", f"000-{random.randint(1000, 9999)}-"
                                             f"{random.randint(1000000, 9999999)}-0"))
            elif doc_type == "driving_license":
                rows.insert(1, ("Licence No.", str(random.randint(100000, 999999))))
            else:  # mulkiya
                plate = f"{random.choice('ABCDEFGHJK')}{random.randint(10000, 99999)}"
                rows.insert(1, ("Emirate", random.choice(EMIRATES)))
                rows.insert(2, ("Plate No.", f"{plate[0]} {plate[1:]}"))
                truth["plate_number"] = plate

            filename = f"sample_{n:02d}_{doc_type}.png"
            make_card(DOC_TYPES[doc_type], rows).save(OUT_DIR / filename)
            labels[filename] = truth

    LABELS_FILE.write_text(json.dumps(labels, indent=2), encoding="utf-8")
    print(f"Created {n} sample documents in {OUT_DIR} and wrote {LABELS_FILE}")


if __name__ == "__main__":
    main()