# Product classification: SKUs, products and fitment

Sales are classified by **SKU**, the only link between Odoo and the workbook. The BigCommerce–Odoo
connector is off, so BigCommerce product ids and names stored in Odoo are not used for matching. The SKU comes from Odoo (variant internal reference, then template
reference, then the product name, where Fabspeed keeps the SKU today), upper-cased and trimmed.

## The workbook (source of truth) and its two tables

| Tab | Grain | BigQuery table |
|---|---|---|
| SKU tab ("Name Extraction Cleaned"): Item Type, Product SKU, Main / Product / Sub-Category, Track Only, FS MTO, EO REQ | one row per SKU | `ref.product_catalog` |
| Fitment tab ("MMG - Concat"): Product ID (BigCommerce), Product Code/SKU, Brand, Makes, Models, Generations, Taxonomy Model Years, Sub-Model(s) | one row per **product x vehicle** | `ref.product_fitment` |

**Item Type** on the SKU tab defines the product hierarchy: a `Product` row is a BigCommerce product,
the `SKU` rows under it are its variants, and a `Non SKU Product` is an Odoo-only item (internal part,
charge) that is its own product. `product_sku` records each row's product.

**Fitment is defined per product and is one-to-many.** A product can fit many vehicles, so the
fitment tab has one row per product per make / model / generation (with years and sub-models).
Every variant inherits all of its product's fitment rows; fitment is never maintained per variant.
Brand is also taken from the fitment tab (product level).

## How fitment reaches each SKU and each sale

```
fitment tab  --(Product Code/SKU = product_sku)-->  product  --(Item Type hierarchy)-->  every SKU of the product
```

| View | What it is |
|---|---|
| `staging.stg_catalog__fitment` | Product x vehicle rows (a product code reused on several BigCommerce products is collapsed) |
| `staging.stg_catalog__fitment_rollup` | One row per product: single make / model / generation, or `Multiple makes` / `Multiple models` / `Multiple generations` |
| `staging.stg_catalog__products` | One row per SKU, with its product's rolled-up fitment |
| `staging.stg_catalog__sku_fitment` | Bridge: SKU x every vehicle its product fits, with `allocation_weight` = 1 / vehicles |
| `staging.stg_odoo__products` | Odoo variants classified: line type, category, rolled-up fitment, `fitment_source` |
| `staging.stg_odoo__product_fitment` | Bridge: Odoo product x every vehicle, weights sum to 1 per product |

Slicing sales by vehicle: join invoice lines to `stg_odoo__product_fitment` and multiply revenue by
`allocation_weight` to split a multi-vehicle product's sales evenly (totals still add up); without the
weight you get "sales of products that fit X" (totals across vehicles then double count).

### Classification order in `stg_odoo__products`

1. **Line type.** Non-product charges are recognised from the Odoo category and well-known SKUs:
   Shipping, Processing fee, Labor and services, Discount, Store credit, Gift card, Warranty,
   Misc charge, Memo, Internal supplies, Sales tax. Everything else is a product line
   (`Product`, or `Manufactured part` for "Semi-Finished Assembly and Labor").
2. **Category.** SKU-tab row for the SKU → row for its parent SKU (suffix stripped, e.g.
   `FS.POR.9972.VES.PSEB` → `FS.POR.9972.VES`) → `Uncategorized`. Charges get `Non-product charges` → line type → Odoo category. (`category_source`)
3. **Fitment.** The SKU's product on the workbook → the parent SKU's product → SKU family learned from the workbook (`FS.CHEVY.C8Z06.*` → Chevrolet /
   Corvette / C8, `staging.int_sku_family_fitment`) → `Uncategorized`. Charges get `Not applicable`.
   (`fitment_source`: sheet, parent_sku, sku_family, sku_family_partial, none)

Fitment tab conventions: blank Make = universal product (`Universal` for make, model and generation);
blank Model / Generation, or "(model not in file)" = `All / Unspecified`; Taxonomy Model Years
"2019-2024", "2024-present" (open-ended, `is_current_generation`) or a single year.

## Keeping the workbook correct

Pre-load checks (`ops/catalog/normalize_product_catalog.py`, refuses to load with `--strict`):

| Check | Severity |
|---|---|
| `formula_error` — a cell shows #N/A, #REF!, #VALUE! … | error |
| `missing_sku` — SKU-tab row without a SKU | error |
| `duplicate_sku` — SKU on more than one SKU-tab row | error |
| `orphan_variant` — `SKU` row with no `Product` row (or a Product row without a SKU) above it | error |
| `product_code_reused` — one Product Code/SKU on several BigCommerce Product IDs | error |
| `duplicate_fitment` — exact duplicate fitment row (removed) | warning |
| `bad_years` — Taxonomy Model Years not in a known format | warning |

BigQuery checks (`quality.product_catalog_issues`; counts in `quality.product_catalog_issue_summary`),
each with the sheet row and 90-day revenue so the biggest problems are fixed first:

| Check | Tab | Severity |
|---|---|---|
| `missing_category` — a category level is blank | SKU | error |
| `product_without_fitment` — Exhaust / Air Intake / Tuning / Packages product with no fitment rows | SKU | error (warning for Non SKU Product) |
| `sku_make_mismatch` — SKU code (e.g. `FS.POR.*`) not among the product's makes | SKU | error |
| `variant_category_differs` — variant's category differs from its product's | SKU | warning |
| `inactive_but_selling` — DO NOT USE / OLD / HOLD SKU sold in the last 90 days | SKU | warning |
| `bad_year_range` — years end before they start | fitment | error |
| `missing_brand`, `missing_years` | fitment | warning |
| `partial_fitment` — make without model or generation | fitment | warning |
| `repeated_vehicle` — same make/model/generation twice for a product | fitment | warning |
| `fitment_product_not_on_sku_tab` — fitment for a product code not on the SKU tab | fitment | warning |
| `sold_not_in_sheet` — invoiced in the last 90 days, not on the SKU tab | Odoo | error |
| `sold_without_fitment` — invoiced, on the SKU tab, but its product has no fitment | Odoo | error |
| `new_product_not_in_sheet` — Odoo product created in the last 45 days, not on the SKU tab (new BigCommerce products) | Odoo | warning |

### Adding a new BigCommerce product

1. Add the `Product` row and its `SKU` rows to the SKU tab (categories on every row).
2. Add one fitment-tab row per vehicle it fits, keyed by the BigCommerce Product ID and the
   product's SKU. Variants need nothing on the fitment tab.
3. Reload; `new_product_not_in_sheet` and `sold_not_in_sheet` drop off the issue list.

### Reloading

```bash
python ops/catalog/normalize_product_catalog.py sku_tab.csv fitment_tab.csv out/ --strict
# load out/product_catalog.csv -> ref.product_catalog and out/product_fitment.csv -> ref.product_fitment (replace)
```
