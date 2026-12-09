"""Read-only BigCommerce catalog client (API v3). It only ever sends GET requests."""

from __future__ import annotations

import logging
import time
from collections.abc import Iterator

import requests

log = logging.getLogger(__name__)

API_ROOT = "https://api.bigcommerce.com/stores/{store_hash}/v3"
PAGE_SIZE = 250
MAX_ATTEMPTS = 6


class BigCommerceClient:
    def __init__(self, store_hash: str, token: str, session: requests.Session | None = None):
        self.base = API_ROOT.format(store_hash=store_hash)
        self.session = session or requests.Session()
        self.session.headers.update(
            {"X-Auth-Token": token, "Accept": "application/json", "User-Agent": "fabspeed-dw-ingest"}
        )

    def _get(self, path: str, params: dict) -> dict:
        for attempt in range(1, MAX_ATTEMPTS + 1):
            resp = self.session.get(f"{self.base}{path}", params=params, timeout=60)
            if resp.status_code == 429 or resp.status_code >= 500:
                wait_ms = int(resp.headers.get("X-Rate-Limit-Time-Reset-Ms", 0) or 0)
                wait = max(wait_ms / 1000, min(2**attempt, 30))
                log.warning("%s %s: HTTP %s, retrying in %.1fs", path, params.get("page"), resp.status_code, wait)
                time.sleep(wait)
                continue
            if resp.status_code in (401, 403):
                raise RuntimeError(
                    f"BigCommerce refused {path} (HTTP {resp.status_code}). Check the API account's "
                    "read-only Products scope and the bigcommerce-api-token secret."
                )
            resp.raise_for_status()
            # Slow down before the window runs out rather than after a 429.
            left = resp.headers.get("X-Rate-Limit-Requests-Left")
            if left is not None and int(left) < 3:
                time.sleep(int(resp.headers.get("X-Rate-Limit-Time-Reset-Ms", 1000)) / 1000)
            return resp.json()
        raise RuntimeError(f"{path}: gave up after {MAX_ATTEMPTS} attempts")

    def paginate(self, path: str, **params) -> Iterator[dict]:
        page = 1
        while True:
            body = self._get(path, {**params, "limit": PAGE_SIZE, "page": page})
            yield from body.get("data", [])
            pagination = body.get("meta", {}).get("pagination", {})
            if page >= int(pagination.get("total_pages", 1) or 1):
                return
            page += 1

    def products(self) -> Iterator[dict]:
        return self.paginate(
            "/catalog/products", include="variants,images,custom_fields"
        )

    def categories(self) -> Iterator[dict]:
        return self.paginate("/catalog/categories")

    def brands(self) -> Iterator[dict]:
        return self.paginate("/catalog/brands")
