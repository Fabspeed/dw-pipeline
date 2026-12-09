# Sales and revenue marts

Tables in `marts` are rebuilt from the `staging` views by `models/marts/build_marts.sql`
(about 2 minutes). Run it after each Odoo load: a BigQuery scheduled query at :25 past each hour
(the Odoo ingest runs at :07).

| Table | Grain | Use for |
|---|---|---|
| `marts.fct_revenue_lines` | posted invoice / credit-note line | revenue, net sales, discounts, returns (by invoice date) |
| `marts.fct_order_lines` | sales-order line (confirmed, cancelled, quotes) | bookings and cancels (by order date) |
| `marts.dim_product` | Odoo product variant | SKU, category tree, brand, rolled-up fitment |
| `marts.dim_product_fitment` | product x vehicle | slicing by make / model / generation when a product fits several (multiply by `allocation_weight`) |
| `marts.dim_customer` | customer (commercial partner) | type, flags, address, first / last order |

## Definitions (decided Dec 2026)

- **Revenue basis: invoiced.** Posted customer invoices and credit notes (`out_invoice`, `out_refund`),
  dated by invoice date. Credit notes are **returns** (QuickBooks to follow).
- **Channel** (how sales are split; Kabeer, 2026-12-08): **E-Commerce** = retail price list + BigCommerce
  order id; **Phone** = retail price list, no BigCommerce id; **Partner** = any non-retail price list
  (dealers, promotions; includes dealer orders placed on the website and orders with no price list).
  Invoices with no sales order: `No order`. Note: differs from the BFCM dashboard, where web dealer orders
  count as E-Commerce.
- **Segment.** `order_source` Web (order has a BigCommerce order id) / Direct; `price_segment` Retail
  (Retail / Public or Default price list) / Dealer (Dealer-* and Promotion-* lists); `channel_segment`
  combines them; `dealer_tier` from the price list name.
- **Geography.** Ship-to address of the order (else of the invoice): country, state, city, zip and
  `ship_market` (United States incl. Puerto Rico / Canada / International).
- **Category and fitment.** From the product workbook by SKU (`docs/product-catalog.md`).
- **Discounts.** Odoo books them as DISCOUNT PRODUCT lines. Each is allocated to the product lines that
  point at it (`discount_line_id`), else spread over the invoice's product lines
  (`discount_allocation` = direct / spread / unallocated).
- **Discount split.** `discounts` is the total of all discount types and splits into
  `wholesale_discounts` (dealer pricing: "Wholesale Dealer Discount") and `promo_discounts`
  (Retail Discretionary, Sales Promotion, Performance Package, Wholesale Discretionary).
  Web dealer orders (BigCommerce order on a Dealer / Promotion price list) arrive already at dealer
  price with no discount line; their gross sales are restated at the Odoo retail price (list_price x
  quantity) and the difference is a wholesale discount (`implied_dealer_discount`, part of
  `wholesale_discounts`), so dealer pricing is comparable across channels. Net sales are unchanged.
  Caveat: list_price is today's retail price. (Decision: Kabeer, 2026-12-08.)
- **Gift cards.** Selling a gift card or store credit (a positive STORE CREDIT line, or a gift card SKU) is a
  sale in the order's channel, in gross and net sales, category `Gift cards`. Store credit applied as payment
  (negative STORE CREDIT lines) stays outside revenue (`store_credit_applied`). (Decision: Kabeer, 2026-12-08.)
- **Discounts vs offsets.** Discount types Marketing Offset, R&D Offset, Customer Service Offset,
  Warranty Shipping Offset and Customer Satisfaction are **offsets**, kept out of `discounts`.
- **Non-revenue orders** (`staging.int_odoo__order_purpose`): only orders that are (near) free —
  net goods <= max($0.01, 5% of list) — labelled R&D, Marketing seeding, Dealer POS / merch,
  Warranty / CS replacement or Other $0. Their goods count at what was charged (~$0) with no discounts
  or offsets; their list value is in `non_revenue_list_value`. Orders with a real amount stay revenue
  (`Revenue: R&D`, `Revenue: Partial marketing sponsorship`, `Revenue`).
- **Cancels.** `cancel_type`: Web order cancelled, Confirmed order cancelled (Odoo kept
  `previous_state` = sale; rare), Quote cancelled (all other cancellations; Odoo does not record
  whether they were ever confirmed). `cancel_reason` from Odoo.
- **No margins** until cost data is reliable.

## Measures (`fct_revenue_lines`, revenue sign)

```
gross_sales + discounts + offsets + returns                          = net_sales
discounts                                                            = wholesale_discounts + promo_discounts
net_sales + shipping_revenue + services_revenue + fee_revenue + other_revenue = total_revenue
total_revenue + store_credit_applied                                 = invoice untaxed total (Odoo)
```

Validated Dec 8, 2026: the last identity matches Odoo's `amount_untaxed_signed` to the dollar for
every month of 2025-2026.
