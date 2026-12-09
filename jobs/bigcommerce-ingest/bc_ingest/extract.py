"""Flatten BigCommerce catalog responses into the raw_bigcommerce tables."""

from __future__ import annotations

import re
from dataclasses import dataclass
from html import unescape

from google.cloud.bigquery import SchemaField as F

TAG = re.compile(r"<[^>]+>")
SPACE = re.compile(r"\s+")


def text_length(html: str | None) -> int:
    """Length of the visible text in an HTML description (0 for empty or tag-only)."""
    if not html:
        return 0
    return len(SPACE.sub(" ", unescape(TAG.sub(" ", html))).strip())


def _num(v):
    return None if v in (None, "") else float(v)


@dataclass(frozen=True)
class Table:
    name: str
    schema: list


PRODUCTS = Table("products", [
    F("product_id", "INT64", "REQUIRED"), F("name", "STRING"), F("sku", "STRING"), F("type", "STRING"),
    F("is_visible", "BOOL"), F("availability", "STRING"), F("condition", "STRING"),
    F("brand_id", "INT64"), F("category_ids", "INT64", "REPEATED"),
    F("price", "FLOAT64"), F("sale_price", "FLOAT64"), F("retail_price", "FLOAT64"), F("cost_price", "FLOAT64"),
    F("weight", "FLOAT64"), F("width", "FLOAT64"), F("height", "FLOAT64"), F("depth", "FLOAT64"),
    F("description", "STRING"), F("description_text_length", "INT64"),
    F("page_title", "STRING"), F("meta_description", "STRING"), F("search_keywords", "STRING"),
    F("url", "STRING"), F("upc", "STRING"), F("mpn", "STRING"), F("gtin", "STRING"),
    F("inventory_tracking", "STRING"), F("inventory_level", "INT64"), F("total_sold", "INT64"),
    F("variant_count", "INT64"), F("image_count", "INT64"),
    F("date_created", "TIMESTAMP"), F("date_modified", "TIMESTAMP"), F("loaded_at", "TIMESTAMP"),
])
VARIANTS = Table("product_variants", [
    F("variant_id", "INT64", "REQUIRED"), F("product_id", "INT64"), F("sku", "STRING"),
    F("options", "STRING"), F("price", "FLOAT64"), F("calculated_price", "FLOAT64"), F("sale_price", "FLOAT64"),
    F("cost_price", "FLOAT64"), F("weight", "FLOAT64"), F("calculated_weight", "FLOAT64"),
    F("width", "FLOAT64"), F("height", "FLOAT64"), F("depth", "FLOAT64"),
    F("upc", "STRING"), F("mpn", "STRING"), F("gtin", "STRING"), F("purchasing_disabled", "BOOL"),
    F("inventory_level", "INT64"), F("image_url", "STRING"), F("loaded_at", "TIMESTAMP"),
])
IMAGES = Table("product_images", [
    F("image_id", "INT64", "REQUIRED"), F("product_id", "INT64"), F("url", "STRING"),
    F("is_thumbnail", "BOOL"), F("sort_order", "INT64"), F("description", "STRING"), F("loaded_at", "TIMESTAMP"),
])
CUSTOM_FIELDS = Table("product_custom_fields", [
    F("custom_field_id", "INT64", "REQUIRED"), F("product_id", "INT64"), F("name", "STRING"),
    F("value", "STRING"), F("loaded_at", "TIMESTAMP"),
])
CATEGORIES = Table("categories", [
    F("category_id", "INT64", "REQUIRED"), F("parent_id", "INT64"), F("name", "STRING"),
    F("is_visible", "BOOL"), F("url", "STRING"), F("sort_order", "INT64"), F("loaded_at", "TIMESTAMP"),
])
BRANDS = Table("brands", [
    F("brand_id", "INT64", "REQUIRED"), F("name", "STRING"), F("url", "STRING"), F("loaded_at", "TIMESTAMP"),
])
ALL_TABLES = [PRODUCTS, VARIANTS, IMAGES, CUSTOM_FIELDS, CATEGORIES, BRANDS]


def flatten_products(products, loaded_at: str) -> dict[str, list[dict]]:
    out = {t.name: [] for t in (PRODUCTS, VARIANTS, IMAGES, CUSTOM_FIELDS)}
    for p in products:
        variants = p.get("variants") or []
        images = p.get("images") or []
        out["products"].append({
            "product_id": p["id"], "name": p.get("name"), "sku": p.get("sku") or None, "type": p.get("type"),
            "is_visible": p.get("is_visible"), "availability": p.get("availability"), "condition": p.get("condition"),
            "brand_id": p.get("brand_id") or None, "category_ids": p.get("categories") or [],
            "price": _num(p.get("price")), "sale_price": _num(p.get("sale_price")),
            "retail_price": _num(p.get("retail_price")), "cost_price": _num(p.get("cost_price")),
            "weight": _num(p.get("weight")), "width": _num(p.get("width")),
            "height": _num(p.get("height")), "depth": _num(p.get("depth")),
            "description": p.get("description"), "description_text_length": text_length(p.get("description")),
            "page_title": p.get("page_title") or None, "meta_description": p.get("meta_description") or None,
            "search_keywords": p.get("search_keywords") or None,
            "url": (p.get("custom_url") or {}).get("url"),
            "upc": p.get("upc") or None, "mpn": p.get("mpn") or None, "gtin": p.get("gtin") or None,
            "inventory_tracking": p.get("inventory_tracking"), "inventory_level": p.get("inventory_level"),
            "total_sold": p.get("total_sold"), "variant_count": len(variants), "image_count": len(images),
            "date_created": p.get("date_created"), "date_modified": p.get("date_modified"), "loaded_at": loaded_at,
        })
        for v in variants:
            out["product_variants"].append({
                "variant_id": v["id"], "product_id": p["id"], "sku": v.get("sku") or None,
                "options": " / ".join(
                    f"{o.get('option_display_name')}: {o.get('label')}" for o in v.get("option_values") or []
                ) or None,
                "price": _num(v.get("price")), "calculated_price": _num(v.get("calculated_price")),
                "sale_price": _num(v.get("sale_price")), "cost_price": _num(v.get("cost_price")),
                "weight": _num(v.get("weight")), "calculated_weight": _num(v.get("calculated_weight")),
                "width": _num(v.get("width")), "height": _num(v.get("height")), "depth": _num(v.get("depth")),
                "upc": v.get("upc") or None, "mpn": v.get("mpn") or None, "gtin": v.get("gtin") or None,
                "purchasing_disabled": v.get("purchasing_disabled"), "inventory_level": v.get("inventory_level"),
                "image_url": v.get("image_url") or None, "loaded_at": loaded_at,
            })
        for i in images:
            out["product_images"].append({
                "image_id": i["id"], "product_id": p["id"], "url": i.get("url_standard") or i.get("url_zoom"),
                "is_thumbnail": i.get("is_thumbnail"), "sort_order": i.get("sort_order"),
                "description": i.get("description") or None, "loaded_at": loaded_at,
            })
        for c in p.get("custom_fields") or []:
            out["product_custom_fields"].append({
                "custom_field_id": c["id"], "product_id": p["id"], "name": c.get("name"),
                "value": c.get("value"), "loaded_at": loaded_at,
            })
    return out


def flatten_categories(categories, loaded_at: str) -> list[dict]:
    return [{
        "category_id": c["id"], "parent_id": c.get("parent_id") or None, "name": c.get("name"),
        "is_visible": c.get("is_visible"), "url": (c.get("custom_url") or {}).get("url"),
        "sort_order": c.get("sort_order"), "loaded_at": loaded_at,
    } for c in categories]


def flatten_brands(brands, loaded_at: str) -> list[dict]:
    return [{
        "brand_id": b["id"], "name": b.get("name"), "url": (b.get("custom_url") or {}).get("url"),
        "loaded_at": loaded_at,
    } for b in brands]
