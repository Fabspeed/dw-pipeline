import importlib.util
from pathlib import Path

import pandas as pd

spec = importlib.util.spec_from_file_location("npc", Path(__file__).parents[1] / "normalize_product_catalog.py")
npc = importlib.util.module_from_spec(spec)
spec.loader.exec_module(npc)


def frame(rows, columns):
    df = pd.DataFrame(rows, columns=list(columns)).astype(object).rename(columns=columns)
    df["source_row"] = range(2, len(df) + 2)
    return df


def sku_row(item, sku, cat="Exhaust"):
    return [item, sku, cat, "Cat and Exhaust", "Sport Cat", "FALSE", "TRUE", "FALSE"]


def fit_row(pid, code, make="Porsche", model="911", gen="992.1", years="2019-2024"):
    return [pid, code, "Fabspeed Motorsport", make, model, gen, years, "Carrera, Carrera S"]


def test_variants_get_their_product_sku():
    df = frame([sku_row("Product", "FS.POR.992.SC"), sku_row("SKU", "fs.por.992.scx"),
                sku_row("Non SKU Product", "023-0992-001-00")], npc.SKU_COLUMNS)
    out, issues = npc.normalize_skus(df)
    assert out["product_sku"].tolist() == ["FS.POR.992.SC", "FS.POR.992.SC", "023-0992-001-00"]
    assert not issues


def test_sku_tab_issues():
    df = frame([sku_row("Product", None), sku_row("SKU", "FS.A.B.C"), sku_row("Product", "FS.X.Y.Z"),
                sku_row("SKU", "FS.X.Y.Z"), sku_row("Product", "FS.Q.R.S", cat="#REF!")], npc.SKU_COLUMNS)
    _, issues = npc.normalize_skus(df)
    assert {i[1] for i in issues} == {"missing_sku", "orphan_variant", "duplicate_sku", "formula_error"}


def test_fitment_one_to_many_years_and_universal():
    df = frame([fit_row("1", "FS.POR.992.SC"), fit_row("1", "FS.POR.992.SC", gen="992.2", years="2024-present"),
                fit_row("2", "FS.BMCCK", make=None, model=None, gen=None, years=None),
                fit_row("3", "FS.ALF.KEY", make="Alfa Romeo", model=None, gen=None, years=None)], npc.FITMENT_COLUMNS)
    out, issues = npc.normalize_fitment(df)
    assert out.loc[0, "year_end"] == 2024 and pd.isna(out.loc[1, "year_end"]) and out.loc[1, "is_current_generation"]
    assert out.loc[2, ["make", "model", "generation"]].tolist() == ["Universal"] * 3 and out.loc[2, "is_universal"]
    assert out.loc[3, ["model", "generation"]].tolist() == ["All / Unspecified"] * 2
    assert out["fitment_rows_for_product"].tolist() == [2, 2, 1, 1] and not issues


def test_fitment_issues():
    df = frame([fit_row("1", "FS.MER.M278.ECU"), fit_row("2", "FS.MER.M278.ECU"), fit_row("3", "X"), fit_row("3", "X"),
                fit_row("4", "Y", years="2019 to 2021")], npc.FITMENT_COLUMNS)
    out, issues = npc.normalize_fitment(df)
    assert {i[1] for i in issues} == {"product_code_reused", "duplicate_fitment", "bad_years"}
    assert len(out) == 4
