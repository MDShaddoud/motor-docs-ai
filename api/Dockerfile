# 1. Base image: Debian + Python 3.12, "slim" = no compilers/docs -> smaller and fewer vulnerabilities
FROM python:3.12-slim

# 2. Python behaviour inside containers: no .pyc files, logs printed immediately (so `docker logs` works)
ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1

WORKDIR /app

# 3. Dependencies FIRST. This layer is cached and only rebuilt when requirements.txt changes.
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

# 4. Application code LAST. Editing main.py only rebuilds from here down: seconds, not minutes.
COPY app/ ./app/

# 5. Don't run as root: if the app is ever compromised, the attacker isn't root in the container.
RUN useradd --create-home appuser
USER appuser

EXPOSE 8000

# 6. Docker marks the container "unhealthy" if /health stops answering.
HEALTHCHECK --interval=30s --timeout=5s --start-period=10s --retries=3 \
  CMD python -c "import urllib.request; urllib.request.urlopen('http://localhost:8000/health')" || exit 1

# 7. Exec form (JSON array): uvicorn is PID 1 and receives stop signals directly -> clean shutdown.
CMD ["uvicorn", "app.main:app", "--host", "0.0.0.0", "--port", "8000"]
