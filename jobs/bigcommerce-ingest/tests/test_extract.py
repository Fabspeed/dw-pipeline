from bc_ingest.client import BigCommerceClient
from bc_ingest.extract import flatten_products, text_length

PRODUCT = {
    "id": 101, "name": "Porsche 992 Maxflo", "sku": "FS.POR.992.MAX", "type": "physical",
    "is_visible": True, "brand_id": 0, "categories": [12, 40], "price": "2995.00", "weight": 18,
    "width": 0, "height": None, "depth": "", "description": "<p>Stainless&nbsp;<b>steel</b></p>",
    "page_title": "", "custom_url": {"url": "/porsche-992-maxflo/"},
    "variants": [{"id": 9001, "sku": "FS.POR.992.MAX-SB", "price": None, "calculated_price": 2995,
                  "option_values": [{"option_display_name": "Tips", "label": "Black"}]}],
    "images": [{"id": 5, "url_standard": "https://cdn/x.jpg", "is_thumbnail": True, "sort_order": 0}],
    "custom_fields": [{"id": 7, "name": "Material", "value": "304 stainless"}],
}


def test_flatten_products():
    out = flatten_products([PRODUCT], "2026-12-08T00:00:00+00:00")
    p = out["products"][0]
    assert p["brand_id"] is None and p["page_title"] is None  # 0 / "" mean missing in BigCommerce
    assert p["price"] == 2995.0 and p["width"] == 0.0 and p["height"] is None and p["depth"] is None
    assert p["category_ids"] == [12, 40] and p["url"] == "/porsche-992-maxflo/"
    assert p["variant_count"] == 1 and p["image_count"] == 1
    assert p["description_text_length"] == len("Stainless steel")
    v = out["product_variants"][0]
    assert v["product_id"] == 101 and v["options"] == "Tips: Black" and v["price"] is None
    assert out["product_images"][0]["url"] == "https://cdn/x.jpg"
    assert out["product_custom_fields"][0]["value"] == "304 stainless"


def test_text_length_empty_html():
    assert text_length(None) == 0 and text_length("<p> </p><br/>") == 0


class FakeResp:
    def __init__(self, body, status=200, headers=None):
        self.body, self.status_code, self.headers = body, status, headers or {}

    def json(self):
        return self.body

    def raise_for_status(self):
        pass


class FakeSession:
    def __init__(self, pages):
        self.pages, self.headers, self.calls = pages, {}, []

    def get(self, url, params, timeout):
        self.calls.append(params["page"])
        return self.pages.pop(0)

    def post(self, *a, **k):  # the client must never call this
        raise AssertionError("write request")


def test_paginates_and_retries(monkeypatch):
    monkeypatch.setattr("time.sleep", lambda s: None)
    pages = [
        FakeResp({}, status=429, headers={"X-Rate-Limit-Time-Reset-Ms": "10"}),
        FakeResp({"data": [{"id": 1}], "meta": {"pagination": {"total_pages": 2}}}),
        FakeResp({"data": [{"id": 2}], "meta": {"pagination": {"total_pages": 2}}}),
    ]
    s = FakeSession(pages)
    got = list(BigCommerceClient("abc", "t", session=s).brands())
    assert [b["id"] for b in got] == [1, 2] and s.calls == [1, 1, 2]
    assert s.headers["X-Auth-Token"] == "t"
