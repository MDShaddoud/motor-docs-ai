import json
import time
import os

import psycopg

DB_URL = os.environ.get("SUPABASE_DB_URL")
if not DB_URL:
    print("SUPABASE_DB_URL is not set, stop ")
    raise SystemExit(1)

with open("eval/case_scenarios.json", encoding="utf-8") as f:
    scenarios = json.load(f)

run_id = int(time.time())
correct = 0
false_complete = []
wrong = []

with psycopg.connect(DB_URL, autocommit=True) as conn:

    try:

        for i, sc in enumerate(scenarios, start=1):
            chat_id = f"eval-{run_id}-{i}"
            row = conn.execute(
                "select process_documents(%s, %s, %s::jsonb)",
                (chat_id, "Telegram", json.dumps(sc["docs"])),
            ).fetchone()
            status = row[0]["status"]
            ok = status == sc["expected"]
            mark = "OK" if ok else "WRONG"
            print(f"{sc["name"]:38s} expected: {sc["expected"]:13s} got : {status:13s} {mark} ")
            if ok :
                correct +=1
            else:
                wrong.append(sc["name"])
                if status == "Complete":
                    false_complete.append(sc["name"])

    finally:
        conn.execute("delete from cases where customer_chat_id like %s", (f"eval-{run_id}-%",))
        print("Test cases delete from the database")

total = len(scenarios)
print("----------case-result----------")
print(f"Correct cases:{correct}/{total}")
print(f"False-complete:{len(false_complete)} / {total}", false_complete )
print("Wrong:", wrong)
