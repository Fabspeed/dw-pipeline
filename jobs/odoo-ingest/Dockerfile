FROM python:3.12-slim

ENV PYTHONUNBUFFERED=1 PIP_NO_CACHE_DIR=1
WORKDIR /app
COPY requirements.txt .
RUN pip install -r requirements.txt
COPY odoo_ingest ./odoo_ingest

# Cloud Run job args override the mode, e.g. --args=--mode,sweep
ENTRYPOINT ["python", "-m", "odoo_ingest"]
CMD ["--mode", "incremental"]
