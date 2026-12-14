import sys
from pathlib import Path

from PIL import Image, ImageFilter, ImageStat, ImageOps

THRESHOLD = 600 # below this brightness, the image is considered "dark"

def sharpness_score(image_path):
    img = Image.open(image_path).convert("L")  # convert to grayscale

    width = 1000
    height = int(img.height * width / img.width)
    img = img.resize((width, height))


    img = ImageOps.autocontrast(img, cutoff=1)  # enhance contrast to make edges more pronounced

    edges = img.filter(ImageFilter.FIND_EDGES)
    return ImageStat.Stat(edges).var[0]  # variance of pixel values as sharpness score

folder  = Path(sys.argv[1]) if len(sys.argv) > 1 else Path("eval/docs_hard")

for image_path in sorted(folder.glob("*.png")):
    score = sharpness_score(image_path)
    verdict = "OK" if score > THRESHOLD else "TOO UNCLEAR"
    print(f"{image_path.name:45s} {score:8.1f} {verdict}")
