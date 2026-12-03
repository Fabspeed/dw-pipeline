"""Minimal Odoo 17 external API client (JSON-RPC at /jsonrpc).

Odoo 17 has no JSON-2 API; that arrives in Odoo 19. Every Odoo call in this
project goes through OdooClient.call_kw, so moving to JSON-2 later means
changing only this file.
"""

from __future__ import annotations

import itertools
import logging
import random
import time
from typing import Any, Iterable, Iterator

import requests

log = logging.getLogger(__name__)

# Read archived records too (archived partners, products, pricelists), and
# return display names in English with datetimes in UTC.
DEFAULT_CONTEXT = {"active_test": False, "lang": "en_US", "tz": "UTC"}

RETRYABLE_STATUS = {429, 500, 502, 503, 504}


class OdooError(RuntimeError):
    pass


class OdooClient:
    def __init__(
        self,
        url: str,
        db: str,
        login: str,
        api_key: str,
        *,
        timeout: float = 120,
        max_attempts: int = 6,
        session: requests.Session | None = None,
    ) -> None:
        self.url = url.rstrip("/")
        self.db = db
        self.login = login
        self._api_key = api_key
        self.timeout = timeout
        self.max_attempts = max_attempts
        self.session = session or requests.Session()
        self._ids = itertools.count(1)
        self.uid: int | None = None

    # -- transport -----------------------------------------------------------

    def _rpc(self, service: str, method: str, args: list) -> Any:
        payload = {
            "jsonrpc": "2.0",
            "method": "call",
            "params": {"service": service, "method": method, "args": args},
            "id": next(self._ids),
        }
        for attempt in range(1, self.max_attempts + 1):
            try:
                resp = self.session.post(
                    f"{self.url}/jsonrpc", json=payload, timeout=self.timeout
                )
                if resp.status_code in RETRYABLE_STATUS:
                    raise _Retryable(f"HTTP {resp.status_code}")
                resp.raise_for_status()
                body = resp.json()
            except (_Retryable, requests.ConnectionError, requests.Timeout) as exc:
                if attempt == self.max_attempts:
                    raise OdooError(f"Odoo unreachable after {attempt} attempts: {exc}")
                delay = min(60, 2**attempt) + random.random()
                log.warning("Odoo call failed (%s); retrying in %.0fs", exc, delay)
                time.sleep(delay)
                continue
            if "error" in body:
                err = body["error"]
                data = err.get("data") or {}
                raise OdooError(
                    f"{data.get('name') or err.get('message')}: "
                    f"{data.get('message') or err}"
                )
            return body.get("result")
        raise AssertionError("unreachable")

    # -- API -----------------------------------------------------------------

    def authenticate(self) -> int:
        uid = self._rpc(
            "common", "authenticate", [self.db, self.login, self._api_key, {}]
        )
        if not uid:
            raise OdooError(
                "Odoo login failed: check ODOO_DB, ODOO_LOGIN and the API key"
            )
        self.uid = uid
        return uid

    def version(self) -> dict:
        return self._rpc("common", "version", [])

    def call_kw(self, model: str, method: str, args: list, kwargs: dict | None = None):
        if self.uid is None:
            self.authenticate()
        kwargs = dict(kwargs or {})
        kwargs.setdefault("context", DEFAULT_CONTEXT)
        return self._rpc(
            "object",
            "execute_kw",
            [self.db, self.uid, self._api_key, model, method, args, kwargs],
        )

    def fields_get(self, model: str) -> dict[str, dict]:
        return self.call_kw(
            model,
            "fields_get",
            [],
            {"attributes": ["type", "store", "string", "relation"]},
        )

    def search_ids(self, model: str, domain: list) -> list[int]:
        return self.call_kw(model, "search", [domain], {"order": "id"})

    def read(self, model: str, ids: list[int], fields: list[str]) -> list[dict]:
        return self.call_kw(model, "read", [ids], {"fields": fields})

    def read_in_batches(
        self, model: str, ids: Iterable[int], fields: list[str], batch_size: int
    ) -> Iterator[list[dict]]:
        ids = list(ids)
        for start in range(0, len(ids), batch_size):
            yield self.read(model, ids[start : start + batch_size], fields)


class _Retryable(Exception):
    pass
