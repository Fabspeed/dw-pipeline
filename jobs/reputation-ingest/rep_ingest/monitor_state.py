"""Platform scores from the reputation monitor's state files in Google Drive.

The monitor (two Claude scheduled tasks) writes one JSON state file per run into the Drive folder
"Fabspeed Reputation Monitor". Each file has `run`, `baselines` (the scores per platform) and
`coverage` (which surfaces were actually read, and when). This module turns every state file not yet
loaded into rows of raw_reputation.platform_scores. The monitor itself is not changed.

The same logic produced the 2026-12-21 backfill (rows with source_file 'backfill:monitor-state-files').
"""

from __future__ import annotations

import json
import logging
import re

from google.cloud import bigquery

log = logging.getLogger(__name__)
S = bigquery.SchemaField

PLATFORM_SCORES_SCHEMA = [
    S("snapshot_date", "DATE", mode="REQUIRED"), S("run_id", "STRING", mode="REQUIRED"), S("run_type", "STRING"),
    S("platform", "STRING", mode="REQUIRED"), S("metric", "STRING", mode="REQUIRED"), S("value_num", "FLOAT64"),
    S("value_text", "STRING"), S("read_status", "STRING"), S("last_read_date", "DATE"), S("source_file", "STRING"),
    S("loaded_at", "TIMESTAMP", mode="REQUIRED"),
]

# baselines key -> {field in the state file: metric name in the warehouse}
METRICS = {
    "google": {"total_count": "review_count", "average_rating": "rating",
               "unreplied_count": "unreplied_count", "unreplied_one_star": "unreplied_one_star"},
    "yelp": {"rating": "rating", "count": "review_count", "not_recommended": "not_recommended_count",
             "photos": "photo_count"},
    "bbb": {"letter_rating": "letter_rating", "reviews": "review_count", "review_rating": "rating",
            "complaints_3y": "complaints_3y", "complaints_closed_12m": "complaints_closed_12m",
            "accredited": "accredited"},
    "trustpilot": {"score": "rating", "reviews": "review_count"},
    "facebook": {"recommend_pct": "recommend_pct", "reviews": "review_count", "followers": "followers"},
    "instagram": {"followers": "followers"},
    "ebay": {"positive_pct": "positive_pct", "items_sold": "items_sold", "followers": "followers"},
    "youtube_owned": {"subscribers": "subscribers"},
    "revdex": {"reviews": "review_count", "review_count": "review_count"},
    "indeed": {"rating": "rating", "review_count": "review_count"},
    "glassdoor": {"rating": "rating", "reviews": "review_count", "ratings_count": "ratings_count",
                  "ceo_approval_pct": "ceo_approval_pct", "would_recommend_pct": "would_recommend_pct"},
}
# platform -> the coverage surface names that say when it was really read
COVERAGE_SURFACES = {
    "yelp": ("Yelp",), "facebook": ("Facebook",), "instagram": ("Instagram",),
    "youtube_owned": ("YouTube uploads",), "bbb": ("BBB profile",),
    "ebay": ("eBay store + feedback", "eBay store"), "trustpilot": ("Trustpilot",),
    "revdex": ("RevDex",), "glassdoor": ("Glassdoor",), "indeed": ("Indeed",),
}
# The cloud run reads these with a plain web fetch, which can silently return an old cached page.
# From 2026-12-05 the monitor checks for that and logs such reads as blocked; before then an "ok"
# read of these platforms by the cloud run cannot be trusted.
CACHE_PRONE = {"bbb", "ebay", "trustpilot"}
CACHE_CHECKED_FROM = "2026-12-05"
SKIP_TITLE = re.compile(r"IGNORE|placeholder", re.I)
SKIP_DESCRIPTION = re.compile(r"SUPERSEDED|Disregard|placeholder", re.I)


def to_number(v):
    if isinstance(v, bool):
        return 1.0 if v else 0.0
    if isinstance(v, (int, float)):
        return float(v)
    if isinstance(v, str):
        m = re.fullmatch(r"\s*([\d.,]+)\s*([KkMm]?)\s*", v)
        if m:
            return float(m.group(1).replace(",", "")) * {"k": 1e3, "m": 1e6}.get(m.group(2).lower(), 1)
    return None


def _coverage_entry(coverage: list, names: tuple[str, ...]) -> dict | None:
    for name in names:
        for c in coverage:
            surface = (c or {}).get("surface") or ""
            # "Yelp / Facebook / ... (browser-only)" is a summary line, not the Yelp read itself
            if surface.startswith(name) and " / " not in surface[: len(name) + 3]:
                return c
    return None


def rows_from_state(state: dict, source_file: str, loaded_at: str) -> list[dict]:
    run = state.get("run") or {}
    run_id = run.get("run_id")
    snapshot = (run.get("window_end") or run_id or "")[:10]
    if not run_id or not re.fullmatch(r"\d{4}-\d\d-\d\d", snapshot):
        return []
    run_type = run.get("run_type")
    coverage = state.get("coverage") or []
    out = []
    for platform, fields in METRICS.items():
        b = (state.get("baselines") or {}).get(platform)
        if not isinstance(b, dict):
            continue
        as_of = (b.get("as_of") or "")[:10] or None
        cov = _coverage_entry(coverage, COVERAGE_SURFACES.get(platform, ()))
        if platform == "google":
            last_read, blocked = snapshot, False  # read from the API on every run
        elif cov is not None:
            last_read, blocked = (cov.get("last_read") or None), cov.get("status") == "blocked"
        else:
            last_read, blocked = as_of, False
        if blocked:
            status = "stale_copy"
        elif not last_read:
            status = "unknown"
        elif last_read == snapshot:
            status = ("unverified" if platform in CACHE_PRONE and run_type == "cloud_daily"
                      and snapshot < CACHE_CHECKED_FROM else "fresh")
        else:
            status = "carried"
        seen = set()
        for field, metric in fields.items():
            if metric in seen or b.get(field) is None:
                continue
            seen.add(metric)
            v = b[field]
            out.append({
                "snapshot_date": snapshot, "run_id": run_id, "run_type": run_type, "platform": platform,
                "metric": metric, "value_num": to_number(v) if metric != "letter_rating" else None,
                "value_text": str(v).lower() if isinstance(v, bool) else str(v),
                "read_status": status, "last_read_date": last_read, "source_file": source_file,
                "loaded_at": loaded_at,
            })
    return out


class DriveStateReader:
    """Lists and reads the state files with a read-only Drive client (the job's service account
    needs Viewer on the folder)."""

    def __init__(self, folder_id: str, service=None):
        self.folder_id = folder_id
        if service is None:
            import google.auth
            from googleapiclient.discovery import build

            creds, _ = google.auth.default(scopes=["https://www.googleapis.com/auth/drive.readonly"])
            service = build("drive", "v3", credentials=creds, cache_discovery=False)
        self.service = service

    def list_state_files(self, modified_since: str | None = None) -> list[dict]:
        files, token = [], None
        q = (f"'{self.folder_id}' in parents and trashed = false "
             "and name contains 'fabspeed-monitor-state-' and mimeType = 'application/json'")
        if modified_since:
            q += f" and modifiedTime >= '{modified_since}T00:00:00'"
        while True:
            resp = self.service.files().list(
                q=q, fields="nextPageToken, files(id, name, description, modifiedTime)",
                pageSize=1000, pageToken=token, supportsAllDrives=True, includeItemsFromAllDrives=True,
            ).execute()
            files += resp.get("files", [])
            token = resp.get("nextPageToken")
            if not token:
                break
        return [f for f in files
                if not SKIP_TITLE.search(f["name"]) and not SKIP_DESCRIPTION.search(f.get("description") or "")]

    def read(self, file_id: str) -> dict:
        raw = self.service.files().get_media(fileId=file_id, supportsAllDrives=True).execute()
        return json.loads(raw)
