"""Create clearly FAKE test documents for Motor Docs AI evaluation.

Every card is stamped "SAMPLE - NOT A REAL DOCUMENT", uses invented
names, numbers and dates, and copies no real logo or official design.
It also writes eval/labels.json (the ground truth) automatically.
Then it makes a HARD copy of every card (blur, rotate, dark, low_res,
cut_off, glare) in eval/docs_hard with eval/labels_hard.json.
"""
import io
import json
import random
from datetime import date, timedelta
from pathlib import Path

from PIL import Image, ImageDraw, ImageEnhance, ImageFilter, ImageFont


OUT_DIR = Path("eval/docs")
LABELS_FILE = Path("eval/labels.json")
HARD_DIR = Path("eval/docs_hard")
HARD_LABELS_FILE = Path("eval/labels_hard.json")
EFFECTS = ["blur", "rotate", "dark", "low_res", "cut_off", "glare"]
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


# ---------- hard cases: simulate real phone photos ----------

# Effect strengths. "hard" was used to choose the quality threshold;
# "holdout" uses DIFFERENT values and is only for testing that threshold.
PROFILES = {
    "hard":    {"blur": (3.0, 4.5), "rotate": (12, 25), "dark": (0.25, 0.4),
                "shrink": 4, "jpeg": (10, 20), "seed": 7},
    "holdout": {"blur": (2.0, 5.5), "rotate": (6, 32), "dark": (0.18, 0.5),
                "shrink": 3, "jpeg": (6, 30), "seed": 2026},
}
P = PROFILES["hard"]


def blur(img, rng):
    return img.filter(ImageFilter.GaussianBlur(radius=rng.uniform(*P["blur"])))


def rotate(img, rng):
    angle = rng.choice([-1, 1]) * rng.uniform(*P["rotate"])
    return img.rotate(angle, expand=True, fillcolor=(120, 110, 100))


def dark(img, rng):
    return ImageEnhance.Brightness(img).enhance(rng.uniform(*P["dark"]))


def low_res(img, rng):
    small = img.resize((img.width // P["shrink"], img.height // P["shrink"]))
    buf = io.BytesIO()
    small.save(buf, "JPEG", quality=rng.randint(*P["jpeg"]))  # heavy compression
    buf.seek(0)
    return Image.open(buf).convert("RGB").resize(img.size)


def cut_off(img, expiry_y):
    # the photo misses the bottom of the card, so the expiry row is NOT visible
    return img.crop((0, 0, img.width, expiry_y - 8))


def glare(img, rng):
    over = Image.new("RGBA", img.size, (0, 0, 0, 0))
    cx, cy = rng.randint(400, 650), rng.randint(180, 300)
    ImageDraw.Draw(over).ellipse([cx - 260, cy - 120, cx + 260, cy + 120],
                                 fill=(255, 255, 255, 215))
    over = over.filter(ImageFilter.GaussianBlur(40))
    out = img.convert("RGBA")
    out.alpha_composite(over)
    return out.convert("RGB")


def make_hard_set(cards, out_dir=None, labels_file=None):
    """cards: list of (filename, image, truth, expiry_y). One effect per card."""
    out_dir = out_dir or HARD_DIR
    labels_file = labels_file or HARD_LABELS_FILE
    rng = random.Random(P["seed"])  # separate generator, so the clean set never changes
    out_dir.mkdir(parents=True, exist_ok=True)
    labels = {}
    for i, (filename, img, truth, expiry_y) in enumerate(cards):
        effect = EFFECTS[i % len(EFFECTS)]
        truth = dict(truth, effect=effect)
        if effect == "cut_off":
            out = cut_off(img, expiry_y)
            truth.pop("expiry_date")  # not on the photo -> the AI must NOT return one
        else:
            out = {"blur": blur, "rotate": rotate, "dark": dark,
                   "low_res": low_res, "glare": glare}[effect](img, rng)
        name = filename.replace(".png", f"_{effect}.png")
        out.save(out_dir / name)
        labels[name] = truth
    labels_file.write_text(json.dumps(labels, indent=2), encoding="utf-8")
    print(f"Created {len(labels)} documents in {out_dir} and wrote {labels_file}")


def main(seed=42, out_dir=OUT_DIR, labels_file=LABELS_FILE):
    random.seed(seed)
    out_dir.mkdir(parents=True, exist_ok=True)
    labels = {}
    cards = []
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
            card = make_card(DOC_TYPES[doc_type], rows)
            card.save(out_dir / filename)
            labels[filename] = truth
            expiry_y = 140 + 70 * (len(rows) - 1)  # expiry is always the last row
            cards.append((filename, card, truth, expiry_y))

    labels_file.write_text(json.dumps(labels, indent=2), encoding="utf-8")
    print(f"Created {n} sample documents in {out_dir} and wrote {labels_file}")
    return cards


if __name__ == "__main__":
    import sys

    if len(sys.argv) > 1 and sys.argv[1] == "holdout":
        # New names/dates/plates (seed 2026) AND new effect strengths.
        # Never use this set to tune the threshold - only to test it.
        P = PROFILES["holdout"]
        cards = main(seed=2026, out_dir=Path("eval/holdout_clean"),
                     labels_file=Path("eval/labels_holdout_clean.json"))
        make_hard_set(cards, Path("eval/docs_holdout"), Path("eval/labels_holdout.json"))
    else:
        make_hard_set(main())