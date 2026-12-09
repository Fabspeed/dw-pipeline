"""Normalize the product classification workbook for BigQuery.

Two tabs, two tables:

  SKU tab ("Name Extraction Cleaned")   -> ref.product_catalog   one row per SKU
      Item Type, Product SKU, Main Category, Product Category, Product Sub-Category, Track Only, FS MTO, EO REQ
  Fitment tab ("MMG - Concat")          -> ref.product_fitment   one row per product x make/model/generation
      Product ID, Product Code/SKU, Brand, Makes, Models, Generations, Taxonomy Model Years, Sub-Model(s)

Fitment (make / model / generation / years) is defined per PRODUCT and is one-to-many. A variant
("SKU" row) inherits its product's fitment: product_sku on the SKU tab is the "Product" row above it.
BigQuery pushes fitment down to SKUs (staging.stg_catalog__sku_fitment).

Usage:
    python ops/catalog/normalize_product_catalog.py <sku_tab.csv> <fitment_tab.csv> <out_dir> [--strict]

Writes product_catalog.csv, product_fitment.csv and product_catalog_load_issues.csv to out_dir.
With --strict, exits 1 when error-level issues are found, so a bad sheet is not loaded.

Pre-load checks (more run in BigQuery: quality.product_catalog_issues)
- formula_error        a cell shows #N/A, #REF!, #VALUE! ...                       (error)
- missing_sku          SKU tab row without a SKU                                    (error)
- duplicate_sku        SKU on more than one SKU-tab row                              (error)
- orphan_variant       "SKU" row with no "Product" row above it                      (error)
- product_code_reused  one Product Code/SKU on several BigCommerce Product IDs       (error)
- duplicate_fitment    exact duplicate fitment rows (removed)                        (warning)
- bad_years            Taxonomy Model Years not like 2015-2019 / 2020-present / 2018 (warning)
"""

from __future__ import annotations

import re
import sys
from pathlib import Path

import pandas as pd

SKU_COLUMNS = {
    "Item Type": "item_type",
    "Product SKU": "sku_raw",
    "Main Category": "main_category",
    "Product Category": "product_category",
    "Product Sub-Category": "product_sub_category",
    "Track Only": "track_only",
    "FS MTO": "fs_mto",
    "EO REQ": "eo_req",
}
FITMENT_COLUMNS = {
    "Product ID": "bc_product_id",
    "Product Code/SKU": "product_sku_raw",
    "Brand": "brand",
    "Makes": "make",
    "Models": "model",
    "Generations": "generation",
    "Taxonomy Model Years": "years_label",
    "Sub-Model(s)": "sub_models",
}
UNSPECIFIED_MODELS = {"(model not in file)"}
FORMULA_ERROR = re.compile(r"^#(?:N/A|REF!|VALUE!|DIV/0!|NAME\?|NUM!|NULL!|ERROR!|SPILL!|CALC!)")
INACTIVE = re.compile(r"DO NOT (?:USE|SELL)|\bOLD\b|ARCHIVED|\bHOLD\b|\*{2,}", re.I)
YEARS = re.compile(r"^(\d{4})(?:\s*[-–]\s*(\d{4}|present))?$", re.I)


def clean(v):
    if not isinstance(v, str):
        return None
    v = re.sub(r"\s+", " ", v).strip()
    return v or None


def to_bool(v):
    v = clean(v)
    return None if v is None else v.upper() == "TRUE"


def read(path: Path, columns: dict) -> pd.DataFrame:
    raw = pd.read_excel(path, dtype=str) if path.suffix.lower() in (".xlsx", ".xls") else pd.read_csv(path, dtype=str)
    missing = [c for c in columns if c not in raw.columns]
    if missing:
        raise SystemExit(f"{path.name}: missing columns {missing}")
    df = raw[list(columns)].rename(columns=columns).astype(object)
    df["source_row"] = range(2, len(df) + 2)  # spreadsheet row number (header is row 1)
    for c in columns.values():
        df[c] = [clean(v) for v in df[c]]
    return df


def formula_errors(df: pd.DataFrame, tab: str, cols) -> list:
    out = []
    for c in cols:
        for row, v in zip(df["source_row"], df[c]):
            if isinstance(v, str) and FORMULA_ERROR.match(v):
                out.append(("error", "formula_error", tab, row, None, f"{c} = {v}"))
    return out


def normalize_skus(df: pd.DataFrame) -> tuple[pd.DataFrame, list]:
    issues = formula_errors(df, "sku", SKU_COLUMNS.values())

    # Each "SKU" row belongs to the closest "Product" row above it.
    product_sku, current = [], None
    for t, s in zip(df["item_type"], df["sku_raw"]):
        if t == "Product":
            current = s
            product_sku.append(s)
        elif t == "SKU":
            product_sku.append(current)
        else:  # Non SKU Product: its own product
            product_sku.append(s)
    df["product_sku"] = [s.upper() if isinstance(s, str) else None for s in product_sku]

    for row, t in zip(df.loc[df["sku_raw"].isna(), "source_row"], df.loc[df["sku_raw"].isna(), "item_type"]):
        issues.append(("error", "missing_sku", "sku", row, None, f"{t} row has no SKU"))
    orphan = df[(df["item_type"] == "SKU") & df["product_sku"].isna() & df["sku_raw"].notna()]
    for row, s in zip(orphan["source_row"], orphan["sku_raw"]):
        issues.append(("error", "orphan_variant", "sku", row, s.upper(), "Variant row with no Product row above it"))

    df = df[df["sku_raw"].notna()].copy()
    df["sku"] = df["sku_raw"].str.upper()
    dup = df[df.duplicated("sku", keep=False)]
    for s, grp in dup.groupby("sku"):
        rows = ", ".join(map(str, grp["source_row"]))
        for row in grp["source_row"]:
            issues.append(("error", "duplicate_sku", "sku", row, s, f"SKU on rows {rows}"))
    rank = df["item_type"].map({"Product": 0, "SKU": 1, "Non SKU Product": 2}).fillna(9)
    df = df.assign(_r=rank).sort_values(["sku", "_r", "source_row"]).drop_duplicates("sku").sort_values("source_row")

    for c in ("track_only", "fs_mto", "eo_req"):
        df[c] = [to_bool(v) for v in df[c]]
    df["is_flagged_inactive"] = df["sku_raw"].str.contains(INACTIVE)
    cols = ["sku", "sku_raw", "item_type", "product_sku", "main_category", "product_category",
            "product_sub_category", "track_only", "fs_mto", "eo_req", "is_flagged_inactive", "source_row"]
    return df[cols], issues


def parse_years(label):
    if not isinstance(label, str):
        return None, None, None
    m = YEARS.match(label)
    if not m:
        return None, None, None
    start = int(m.group(1))
    if m.group(2) is None:
        return start, start, False
    if m.group(2).lower() == "present":
        return start, None, True
    return start, int(m.group(2)), False


def normalize_fitment(df: pd.DataFrame) -> tuple[pd.DataFrame, list]:
    issues = formula_errors(df, "fitment", FITMENT_COLUMNS.values())
    df["product_sku"] = df["product_sku_raw"].str.upper()

    ids_per_code = df.groupby("product_sku")["bc_product_id"].nunique()
    for code in ids_per_code[ids_per_code > 1].index:
        ids = ", ".join(sorted(df.loc[df["product_sku"] == code, "bc_product_id"].unique()))
        for row in df.loc[df["product_sku"] == code, "source_row"]:
            issues.append(("error", "product_code_reused", "fitment", row, code,
                           f"Product Code/SKU used by BigCommerce products {ids}"))

    key = ["bc_product_id", "product_sku", "make", "model", "generation", "years_label", "sub_models"]
    dup = df[df.duplicated(key, keep="first")]
    for row, code in zip(dup["source_row"], dup["product_sku"]):
        issues.append(("warning", "duplicate_fitment", "fitment", row, code, "Exact duplicate fitment row (removed)"))
    df = df.drop_duplicates(key, keep="first").copy()

    parsed = [parse_years(v) for v in df["years_label"]]
    df["year_start"] = [p[0] for p in parsed]
    df["year_end"] = [p[1] for p in parsed]
    df["is_current_generation"] = [p[2] for p in parsed]
    bad = df[df["years_label"].notna() & df["year_start"].isna()]
    for row, code, v in zip(bad["source_row"], bad["product_sku"], bad["years_label"]):
        issues.append(("warning", "bad_years", "fitment", row, code, f"Taxonomy Model Years = {v}"))

    # Blank make = universal product; blank or placeholder model/generation = applies to all.
    df["is_universal"] = df["make"].isna()
    df["make"] = df["make"].fillna("Universal")
    df["model"] = [("Universal" if u else "All / Unspecified") if (pd.isna(m) or m in UNSPECIFIED_MODELS) else m
                   for m, u in zip(df["model"], df["is_universal"])]
    df["generation"] = [("Universal" if u else "All / Unspecified") if pd.isna(g) else g
                        for g, u in zip(df["generation"], df["is_universal"])]
    df["sub_model_count"] = [len([x for x in s.split(",") if x.strip()]) if isinstance(s, str) else 0
                             for s in df["sub_models"]]
    df["fitment_rows_for_product"] = df.groupby("bc_product_id")["product_sku"].transform("size")
    cols = ["bc_product_id", "product_sku", "brand", "make", "model", "generation", "years_label",
            "year_start", "year_end", "is_current_generation", "sub_models", "sub_model_count",
            "is_universal", "fitment_rows_for_product", "source_row"]
    out = df[cols].copy()
    out["year_start"] = out["year_start"].astype("Int64")
    out["year_end"] = out["year_end"].astype("Int64")
    return out, issues


def main(argv: list[str]) -> None:
    args = [a for a in argv[1:] if not a.startswith("--")]
    if len(args) != 3:
        raise SystemExit(__doc__)
    sku_path, fit_path, out_dir = Path(args[0]), Path(args[1]), Path(args[2])
    out_dir.mkdir(parents=True, exist_ok=True)

    skus, issues_s = normalize_skus(read(sku_path, SKU_COLUMNS))
    fit, issues_f = normalize_fitment(read(fit_path, FITMENT_COLUMNS))
    issues = pd.DataFrame(issues_s + issues_f, columns=["severity", "check_name", "tab", "sheet_row", "sku", "detail"])

    skus.to_csv(out_dir / "product_catalog.csv", index=False)
    fit.to_csv(out_dir / "product_fitment.csv", index=False)
    issues.to_csv(out_dir / "product_catalog_load_issues.csv", index=False)

    print(f"SKUs: {len(skus)}  by type: {skus['item_type'].value_counts().to_dict()}")
    print(f"Fitment rows: {len(fit)}  products: {fit['bc_product_id'].nunique()}  "
          f"universal: {fit.loc[fit['is_universal'], 'bc_product_id'].nunique()}")
    linked = set(fit["product_sku"]) & set(skus["product_sku"].dropna())
    print(f"Fitment products found on the SKU tab: {len(linked)} of {fit['product_sku'].nunique()}")
    print("Load issues:", issues.groupby(["severity", "check_name"]).size().to_dict() or "none")
    if "--strict" in argv and (issues["severity"] == "error").any():
        raise SystemExit("Errors found - fix the sheet (see product_catalog_load_issues.csv) before loading.")


if __name__ == "__main__":
    main(sys.argv)
