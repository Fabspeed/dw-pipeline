import json
from pathlib import Path

import pytest

from rep_ingest import extract as X
from rep_ingest.clients import ReviewsIoClient, WindsorClient
from rep_ingest.monitor_state import rows_from_state, to_number

HERE = Path(__file__).parent
LOADED = "2026-12-21T15:00:00+00:00"


class FakeResp:
    def __init__(self, body, status=200):
        self.body, self.status_code = body, status

    def json(self):
        return self.body

    def raise_for_status(self):
        if self.status_code >= 400:
            raise RuntimeError(self.status_code)


class FakeSession:
    def __init__(self, responses):
        self.responses, self.headers, self.calls = list(responses), {}, []

    def get(self, url, params, timeout):
        self.calls.append((url, dict(params)))
        return self.responses.pop(0)

    def post(self, *a, **k):  # the clients must never write
        raise AssertionError("write request")


# --- Google via Windsor -----------------------------------------------------------------------------

GOOGLE_ROWS = [
    {"account_id": "locations/1", "review_id": "A", "review_create_time": "2015-12-15T20:30:05.274Z",
     "review_update_time": "2015-12-15T20:30:41.469Z", "review_star_rating": "FIVE", "review_reviewer": "x",
     "review_comment": None, "review_reply_comment": None, "review_reply_update_time": None,
     "review_media_urls": "", "review_total_count": 393.0, "review_average_rating_total": 4.6},
    {"account_id": "locations/1", "review_id": "B", "review_create_time": "2026-12-08T21:25:51.604930Z",
     "review_update_time": "2026-12-08T22:27:44.371963Z", "review_star_rating": "ONE", "review_reviewer": "y",
     "review_comment": "text", "review_reply_comment": "thanks", "review_reply_update_time": "2026-12-09T10:00:00Z",
     "review_media_urls": "", "review_total_count": 393.0, "review_average_rating_total": 4.6},
]


def test_google_rows_dedupes_and_splits_location_totals():
    reviews, location = X.google_rows(GOOGLE_ROWS + [GOOGLE_ROWS[0]], "2026-12-21", LOADED)
    assert [r["review_id"] for r in reviews] == ["A", "B"]
    assert reviews[0]["review_media_urls"] is None and reviews[0]["review_star_rating"] == "FIVE"
    assert location == [{"snapshot_date": "2026-12-21", "loaded_at": LOADED, "account_id": "locations/1",
                         "review_total_count": 393, "review_average_rating_total": 4.6, "reviews_returned": 2}]
    assert set(reviews[0]) == {f.name for f in X.GOOGLE_REVIEWS.schema}


def test_windsor_asks_for_full_history_and_drops_placeholder_rows():
    s = FakeSession([FakeResp({"data": GOOGLE_ROWS + [{"review_id": None, "review_comment": "plan limit"}]})])
    rows = WindsorClient("k", session=s).google_reviews("locations/1", "2026-12-21")
    assert len(rows) == 2
    params = s.calls[0][1]
    assert params["date_from"] == "2008-01-01" and params["date_to"] == "2026-12-21"
    assert params["select_accounts"] == "locations/1" and "review_reply_comment" in params["fields"]


def test_windsor_auth_error_is_explicit():
    s = FakeSession([FakeResp({}, status=401)])
    with pytest.raises(RuntimeError, match="windsor-api-key"):
        WindsorClient("bad", session=s).google_reviews("locations/1", "2026-12-21")


# --- REVIEWS.io ------------------------------------------------------------------------------------

def review(i, **kw):
    return {"id": i, "type": "product_review", "rating": 5, "comments": "ok", "date_created": "2026-10-01 10:00:00",
            "sku": "FS.POR.981.DLTXX", "author": {"name": "A"}, "replies": [], "photos": ["p"], **kw}


def test_reviewsio_paginates_until_short_page(monkeypatch):
    monkeypatch.setattr("rep_ingest.clients.REVIEWSIO_PAGE_SIZE", 2)
    s = FakeSession([
        FakeResp({"reviews": [review(1), review(2)], "results_count": 3}),
        FakeResp({"reviews": [review(3)], "results_count": 3}),
    ])
    got = list(ReviewsIoClient("fabspeed.com", "key", session=s).reviews("product_review"))
    assert [r["id"] for r in got] == [1, 2, 3]
    assert [c[1]["page"] for c in s.calls] == [1, 2]
    assert all(c[1]["store"] == "fabspeed.com" and c[1]["sort"] == "date_asc" for c in s.calls)


def test_reviewsio_rows():
    rows = X.reviewsio_rows([("product_review", review(7, replies=[{"comments": "thanks"}]))], "2026-12-21", LOADED)
    r = rows[0]
    assert r["id"] == "7" and r["rating"] == 5.0 and r["photo_count"] == 1
    assert r["replies"] == [{"comments": "thanks"}] and r["payload"]["sku"] == "FS.POR.981.DLTXX"
    assert set(r) == {f.name for f in X.REVIEWSIO_REVIEWS.schema}


def test_reviewsio_stats_rows():
    body = {"product_review_stats": {"average_rating": "4.8774", "total_reviews": 889},
            "company_review_stats": {"average_rating": "0.00", "total_reviews": 0},
            "third_party_review_stats": {"average_rating": "4.9826", "total_reviews": 345}}
    rows = {r["review_kind"]: r for r in X.reviewsio_stats_rows(body, "2026-12-21", LOADED)}
    assert rows["product"]["total_reviews"] == 889 and rows["third_party"]["average_rating"] == 4.9826


# --- monitor state files ---------------------------------------------------------------------------

def test_to_number():
    assert to_number("143K") == 143000 and to_number("18.7K") == 18700 and to_number(True) == 1.0
    assert to_number("B-") is None and to_number(4.6) == 4.6


def test_rows_from_real_state_file():
    state = json.loads((HERE / "state_2026-12-21.json").read_text())
    rows = {(r["platform"], r["metric"]): r for r in rows_from_state(state, "f.json", LOADED)}
    assert all(r["snapshot_date"] == "2026-12-21" for r in rows.values())
    g = rows[("google", "review_count")]
    assert g["value_num"] == 392 and g["read_status"] == "fresh"
    assert rows[("yelp", "rating")]["read_status"] == "fresh"           # deep run read it today
    bbb = rows[("bbb", "letter_rating")]
    assert bbb["value_text"] == "B-" and bbb["value_num"] is None
    assert bbb["read_status"] == "stale_copy" and bbb["last_read_date"] == "2026-12-11"
    assert rows[("facebook", "followers")]["value_num"] == 143000
    assert rows[("trustpilot", "rating")]["read_status"] == "stale_copy"


def test_state_without_run_is_skipped():
    assert rows_from_state({"baselines": {"google": {"total_count": 1}}}, "f", LOADED) == []
