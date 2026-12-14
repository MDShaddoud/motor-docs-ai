import json
import os
import time
import re
import requests
from datetime import datetime
from pathlib import Path


def normalise(field, value):
    if value is None:
        return None


    text = str(value).strip().lower()

    if field == "doc_type":
        text = re.sub(r"[\s\-]+", "_", text)
        aliases = {
            "emirates_id": ["emirates_id", "emirates id", "emirates-id", "emiratesid"],
            "driving_license": ["driving_license", "driving license", "driving-license", "drivinglicense", "drivinglicence", "driving licence", "driving-licence", "driving-licence","driving_licence"],
            "mulkiya": ["mulkiya", "mulkiyah", "mulkiya document", "mulkiya-doc", "mulkiya doc"],
            }
        for official, variants in aliases.items():
            if text == official or text in variants:
                return official
        return text


    if field == "expiry_date":
        for fmt in ("%Y-%m-%d", "%d/%m/%Y", "%d-%m-%Y"):
            try:
                return datetime.strptime(text, fmt).strftime("%Y-%m-%d")
            except ValueError:
                pass

        return text

    if field == "plate_number":
        return re.sub(r"[\s\-]", "", text)

    return " ".join(text.split())



with open('eval/labels.json', encoding='utf-8') as f:
    labels = json.load(f)

print("Documents in the test set :", len(labels))

for filename, truth in labels.items():
    print(filename, "->", truth['doc_type'])




DOCS_DIR = Path("eval/docs")

found = 0
missing = []

for filename in labels:
    file_path = DOCS_DIR / filename
    if file_path.exists():
        found +=1
    else:
        missing.append(filename)

print("Found", found)
print("Missing", missing)



API_URL = "http://localhost:8000/extract"
API_KEY = os.environ.get("API_KEY")


if not API_KEY:
    print("API key is not set. STOP ")
    raise SystemExit(1)

result = {}

for filename in labels:
    file_path = DOCS_DIR / filename
    if not file_path.exists():
        continue

    with open(file_path, 'rb') as doc:
        response = requests.post(
            API_URL,
            headers={"X-Api-Key": API_KEY},
            files={"file": (filename, doc, "image/jpeg")},
            timeout=60

        )

    print(filename, "Status:", response.status_code)
    result[filename] = response.json()
    time.sleep(4)  # avoid hitting the API too fast
    print(result[filename])


FIELDS = ["doc_type", "name_on_doc", "expiry_date", "plate_number"]


correct = {f: 0 for f in FIELDS}
total = {f: 0 for f in FIELDS}
hallucination = 0

for filename, truth in labels.items():
    if filename not in result:
        continue

    docs = result[filename].get("documents", [])
    predicted = docs[0] if docs else {}


    for field in FIELDS:
        true_value = normalise(field, truth.get(field))
        ai_value = normalise(field, predicted.get(field))


        if true_value is None:
            if ai_value is not None:
                hallucination += 1
            continue

        total[field] += 1
        if ai_value == true_value:
            correct[field] += 1

print("--------results ---------")
for field in FIELDS:
    if total[field] == 0:
        print(field, ": no labels")

    else:
        pct = correct[field] / total[field] * 100
        print(f"{field}: {correct[field]}/{total[field]} = {pct:.0f}%")

print("Hallucinations:", hallucination)
