# Motor Docs AI

**AI document intake for UAE motor insurance.** Customers send photos or PDFs of their Mulkiya, Emirates ID and driving licence over chat. The system reads each document, checks it against business rules, tells the customer exactly what is still missing, and alerts staff when a file is complete or needs review.

> Built as a working prototype for a real motor-insurance workflow. All documents in this repo and in demos are **fake samples**. No real customer data is stored here.

---

## Why it exists

Collecting renewal documents is manual and slow. Staff chase customers over WhatsApp, open every photo, check names and expiry dates by eye, and keep track of what's missing per customer. Motor Docs AI automates the checking and the chasing, and keeps a human in control of every decision that matters.

**Core principle: the AI extracts, the rules decide.**
The model only reads documents into a validated structure. Whether a case is *complete*, *missing something* or *needs review* is decided by deterministic SQL rules. The result is predictable, testable and auditable.

---

## Architecture

```mermaid
flowchart LR
    C[Customer<br/>Telegram] -->|photo / PDF / text| W[ngrok<br/>public HTTPS]
    W --> N[n8n<br/>orchestration]

    subgraph Docker Compose
      N
      A[Motor Docs API<br/>FastAPI · Python]
    end

    N -->|file + X-API-Key| A
    A -->|vision extraction| G[Gemini]
    A -->|validated JSON| N
    N -->|process_documents RPC| S[(Supabase Postgres<br/>rules engine · RLS)]
    S --> N
    N -->|"what's missing"| C
    N -->|complete / needs review| T[Staff group<br/>Telegram]

    N -.->|text questions| AG[AI agent<br/>tools + RAG]
    AG -.-> S
```

| Component | Role |
|---|---|
| **n8n** | Plumbing: receives messages, downloads files, waits and rechecks, routes replies and staff alerts |
| **Motor Docs API** (`api/`) | The AI step: accepts a file, detects its real type, calls Gemini, validates every document with Pydantic, rejects malformed output |
| **Supabase Postgres** (`sql/`) | Rules engine as SQL functions: required documents per case type, expiry rules, name matching, case status |
| **AI agent** | Answers customer questions in Arabic or English using two tools: the customer's case status and a pgvector RAG knowledge base (`kb/`) |
| **ngrok** | Gives the local stack a fixed public URL for the Telegram webhook (development only) |

---

## Key design decisions

| Decision | Why |
|---|---|
| **n8n calls an API instead of calling the LLM directly** | The model key lives in one place, AI output is validated before anything uses it, and the logic is covered by unit tests |
| **AI extracts, SQL decides** | Decisions are deterministic and auditable. The model never approves a case. |
| **Pydantic validation + `rejected` count** | Malformed AI output (bad dates, out-of-range confidence) is counted and dropped, never passed downstream |
| **File type from magic bytes, not the label** | Telegram labels every file `application/octet-stream`. The API reads the first bytes (`FF D8 FF` = JPEG, `%PDF` = PDF); content wins over the label. |
| **API key auth that fails closed** | No key configured → 500 for everyone. Wrong key → 401. Constant-time comparison (`secrets.compare_digest`). |
| **Advisory lock + debounce** | A customer sending an album of 4 photos gets one consistent reply, not four racing ones |
| **RLS enabled, no policies** | Deny-by-default: only the backend's service role can read or write. The public key has zero access. |
| **Retry, then ask to resend** | Network drops are retried 3×. If a file still fails, the customer is asked to resend it instead of being left in silence. |
| **Model fallback** | Retries on 429/503 with backoff, then falls back to a second Gemini model |

---

## Repository layout

```
motor-docs-ai/
├── api/                    FastAPI service (the AI step)
│   ├── app/main.py         endpoints, auth, file-type detection, validation
│   ├── app/extract.py      Gemini call, retries, model fallback
│   ├── app/models.py       Pydantic schemas
│   ├── tests/              pytest suite (Gemini mocked)
│   └── Dockerfile          non-root image with healthcheck
├── n8n/                    exported workflows (no credentials)
│   ├── motor-docs-intake.json
│   └── kb-ingest.json
├── sql/
│   ├── schema.sql          tables, functions, RLS (structure only)
│   └── seed_rules.sql      required-document rules (configuration)
├── kb/                     demo knowledge base for RAG
├── docker-compose.yml      api + n8n + ngrok
└── .env.example            placeholder settings
```

---

## API

`GET /health` → `{"status": "ok"}`

`POST /extract` (header `X-API-Key`, multipart field `file`, JPEG/PNG/WEBP/HEIC/PDF, max 10 MB)

```json
{
  "file_mime": "image/jpeg",
  "model": "gemini-flash-lite-latest",
  "documents": [
    {
      "doc_type": "Mulkiya",
      "side": "front",
      "name_on_doc": "SAMPLE NAME",
      "expiry_date": "2027-03-01",
      "plate_number": "A 12345",
      "chassis_number": null,
      "confidence": 0.92,
      "readable": true
    }
  ],
  "rejected": 0
}
```

| Status | Meaning |
|---|---|
| 400 | Empty file |
| 401 | Missing or wrong API key |
| 413 | File larger than 10 MB |
| 415 | Not a supported image or PDF |
| 502 | The AI provider failed after retries and fallback |

Interactive docs: `http://localhost:8000/docs`

---

## Run it locally

**You need:** Docker Desktop, a Gemini API key, a Supabase project, a Telegram bot token and a free ngrok account.

```bash
git clone https://github.com/MDShaddoud/motor-docs-ai.git
cd motor-docs-ai

# 1. Settings (never committed)
cp .env.example .env            # add GEMINI_API_KEY and a random API_KEY
echo "NGROK_AUTHTOKEN=..." > ngrok.env

# 2. Database: apply structure and rules to your Supabase project
docker run --rm -v "$PWD/sql:/sql" postgres:17 psql "$DATABASE_URL" -f /sql/schema.sql
docker run --rm -v "$PWD/sql:/sql" postgres:17 psql "$DATABASE_URL" -f /sql/seed_rules.sql

# 3. Start the stack
docker compose up -d --build
docker compose ps               # api should be "healthy"
```

Then in n8n (`http://localhost:5678`): import the two workflows from `n8n/`, add credentials (Header Auth for the API, Telegram, Supabase), and point your bot's webhook at `https://<your-ngrok-domain>/webhook/telegram-intake`.

Set your ngrok domain in `docker-compose.yml` (the `ngrok` service and n8n's `WEBHOOK_URL`).

## Tests

```bash
docker run --rm -v "$PWD/api:/app" -w /app motor-docs-api:0.1.2 \
  sh -c "pip install --user -q pytest && python -m pytest -q"
```

13 tests cover auth (missing/wrong key), file validation (empty, wrong type, magic-byte detection), and AI-output validation (valid documents kept, malformed ones rejected). Gemini is mocked, so the tests are fast, free and deterministic.

---

## Evaluation

The system is tested at two levels: **documents** (does the AI read each document correctly?) and **cases** (does the rules engine reach the right status for a whole application?). All test data is synthetic and every card is stamped "SAMPLE – NOT A REAL DOCUMENT". No real customer data is used.

### Document level: 96 images, 4 test sets

`eval/make_samples.py` generates fake Emirates ID, driving licence and Mulkiya cards, plus "hard" copies that simulate real phone photos: blur, rotation, dark, low resolution, glare, and cut-off (expiry date not visible). `eval/run_eval.py` sends each image to the API, normalises the values (case, spacing, date format) and scores them against the ground truth.

| Test set | Images | Wrong values | Hallucinations | Resend requested | Accuracy on accepted images |
|---|---|---|---|---|---|
| Clean | 24 | 0 | 0 | 0 | 100% |
| Hard (used to choose the threshold) | 24 | 0 | 0 | 8 | 100% |
| Holdout clean (never seen) | 24 | 0 | 0 | 0 | 100% |
| Holdout hard (never seen, different strengths) | 24 | 0 | 0 | 8 | 100% |

**What the evaluation found, and the fix**

- Before the fix, 3–4 values were misread on low-resolution images (dates, a name, a plate), and the model still reported **0.85–0.90 confidence**. Model confidence alone could not be trusted.
- I added an **image quality gate** to the API. It measures text sharpness *before* the AI call. Images below the threshold get `422 – please resend a clearer photo` instead of a guess, and no AI call is paid for.
- The threshold (600) was chosen on the hard set and then tested, unchanged, on a **held-out set** with new values and different effect strengths. Result: 0 wrong values, and no good image wrongly rejected.
- On cut-off cards the model returned *no* expiry date rather than inventing one: **0 hallucinations**.

### Case level: false-Complete rate

The most expensive error is a **false Complete**: a case marked ready when it shouldn't be. `eval/run_cases.py` sends 15 business scenarios through the real `process_documents` rules engine in Postgres and cleans up afterwards. The scenarios cover missing documents, expired documents, an expired Mulkiya at renewal (allowed), name mismatches, word-order and spelling variants, low confidence, unreadable documents and duplicates.

| | Correct status | False-Complete |
|---|---|---|
| Before the fix | 13/15 | **2/15** |
| After the fix | 15/15 | **0/15** |

The 2 bugs were these:
1. An ID with **no readable expiry date** passed as Complete, because expiry was only checked when a date existed.
2. An **expired licence written as `14/05/2024`** passed as Complete, because non-ISO dates were discarded.

The fix has two layers:
- A database trigger (`sql/002_flag_missing_expiry.sql`) sends any ID or licence without a readable expiry date to **Needs review**.
- The API normalises day-first dates (`14/05/2024` → `2024-05-14`) so real dates are never lost. This is covered by a unit test.

### Run it yourself

```bash
python eval/make_samples.py            # clean + hard sets
python eval/make_samples.py holdout    # held-out sets
python eval/run_eval.py clean          # or: hard, holdout, holdout_clean
python eval/run_cases.py               # needs SUPABASE_DB_URL; deletes its test cases afterwards
```

### Limitations



- **Development hosting.** Runs on a laptop behind ngrok. Production deployment (Azure Container Apps) is in progress.
- **Accuracy not yet measured.** An evaluation suite with a labelled set of fake documents (per-field accuracy) is the next milestone.
- **Telegram, not WhatsApp.** The WhatsApp Business API needs business verification. The intake is channel-agnostic, so switching means replacing the intake and reply nodes.
- **Email intake (B2B / fleet clients)** is not built yet.
- **Cloud LLM.** Real customer documents would need a paid tier with data-processing terms, or an on-premise model.

## Roadmap

- [x] FastAPI service with auth, validation and tests, in Docker
- [x] n8n orchestration with retry and error path
- [ ] Evaluation suite (per-field accuracy on fake documents)
- [ ] LangGraph version of the extraction and decision flow
- [ ] Azure Container Apps deployment
- [ ] CI/CD with GitHub Actions

---

**Author:** Mahmoud Shaddoud · [LinkedIn](https://www.linkedin.com/in/mahmoud-shaddoud-3500401b6/)
