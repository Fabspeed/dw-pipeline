"""Read-only API clients for the review sources. They only ever send GET requests."""

from __future__ import annotations

import logging
import time
from collections.abc import Iterator

import requests

log = logging.getLogger(__name__)

MAX_ATTEMPTS = 6
USER_AGENT = "fabspeed-dw-ingest"


def _get_json(session: requests.Session, url: str, params: dict, *, what: str, auth_hint: str):
    for attempt in range(1, MAX_ATTEMPTS + 1):
        resp = session.get(url, params=params, timeout=120)
        if resp.status_code == 429 or resp.status_code >= 500:
            wait = min(2**attempt, 60)
            log.warning("%s: HTTP %s, retrying in %ss", what, resp.status_code, wait)
            time.sleep(wait)
            continue
        if resp.status_code in (401, 403):
            raise RuntimeError(f"{what} refused the request (HTTP {resp.status_code}). {auth_hint}")
        resp.raise_for_status()
        return resp.json()
    raise RuntimeError(f"{what}: gave up after {MAX_ATTEMPTS} attempts")


# --- Google Business Profile reviews, through the Windsor.ai Connectors API -----------------------

WINDSOR_URL = "https://connectors.windsor.ai/google_my_business"
GOOGLE_REVIEW_FIELDS = [
    "account_id", "review_id", "review_create_time", "review_update_time", "review_star_rating",
    "review_reviewer", "review_comment", "review_reply_comment", "review_reply_update_time",
    "review_media_urls", "review_total_count", "review_average_rating_total",
]
# Windsor filters review rows by creation date. Asking from this date returns every review the
# location has ever had (the oldest is from 2015), so edits, new owner replies and deletions on old
# reviews are all picked up. Windsor's scheduled BigQuery exports cap a run at 30 days, which is
# why this job exists instead of an export task.
GOOGLE_HISTORY_START = "2008-01-01"


class WindsorClient:
    def __init__(self, api_key: str, session: requests.Session | None = None):
        self.api_key = api_key
        self.session = session or requests.Session()
        self.session.headers.update({"Accept": "application/json", "User-Agent": USER_AGENT})

    def google_reviews(self, location_id: str, date_to: str) -> list[dict]:
        body = _get_json(
            self.session, WINDSOR_URL,
            {
                "api_key": self.api_key,  # the Connectors API accepts the key only as a query parameter
                "fields": ",".join(GOOGLE_REVIEW_FIELDS),
                "date_from": GOOGLE_HISTORY_START,
                "date_to": date_to,
                "select_accounts": location_id,
            },
            what="Windsor google_my_business",
            auth_hint="Check the windsor-api-key secret and that the Google Business Profile account is still connected in Windsor.",
        )
        if isinstance(body, dict) and body.get("status") == "pending":
            raise RuntimeError("Windsor returned 'pending' (report still building); the run will retry.")
        rows = body.get("data", []) if isinstance(body, dict) else body
        return [r for r in rows if r.get("review_id")]


# --- REVIEWS.io ------------------------------------------------------------------------------------

REVIEWSIO_URL = "https://api.reviews.io"
REVIEWSIO_TYPES = ("product_review", "store_review", "store_third_party_review")
REVIEWSIO_PAGE_SIZE = 100


class ReviewsIoClient:
    def __init__(self, store: str, api_key: str, session: requests.Session | None = None):
        self.store, self.api_key = store, api_key
        self.session = session or requests.Session()
        self.session.headers.update({"Accept": "application/json", "User-Agent": USER_AGENT})

    def _get(self, path: str, params: dict) -> dict:
        return _get_json(
            self.session, f"{REVIEWSIO_URL}{path}",
            {"store": self.store, "apikey": self.api_key, **params},
            what=f"REVIEWS.io {path}",
            auth_hint="Check the reviewsio-api-key secret (Integrations > API in the REVIEWS.io dashboard).",
        )

    def reviews(self, review_type: str) -> Iterator[dict]:
        """Every review of one type, oldest first so a review added mid-run can't shift a page."""
        page, seen = 1, 0
        while True:
            body = self._get("/reviews", {
                "type": review_type, "per_page": REVIEWSIO_PAGE_SIZE, "page": page, "sort": "date_asc",
            })
            items = body.get("reviews") or []
            yield from items
            seen += len(items)
            total = int(body.get("results_count") or body.get("review_count") or 0)
            if not items or len(items) < REVIEWSIO_PAGE_SIZE or (total and seen >= total):
                return
            page += 1

    def stats(self) -> dict:
        return self._get("/stats/all", {})
