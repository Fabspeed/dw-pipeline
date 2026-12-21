FROM python:3.12-slim

ENV PYTHONUNBUFFERED=1 PIP_NO_CACHE_DIR=1
WORKDIR /app
COPY requirements.txt .
RUN pip install -r requirements.txt
COPY rep_ingest ./rep_ingest

ENTRYPOINT ["python", "-m", "rep_ingest"]
