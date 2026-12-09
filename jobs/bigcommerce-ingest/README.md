# BigCommerce catalog ingest

Read-only Cloud Run job that copies the BigCommerce catalog into `raw_bigcommerce` every hour at :15.
It only sends GET requests and uses an API account with **Products: read-only** scope.

Tables (full refresh each run; a run that would drop more than 20% of products stops instead):
`products`, `product_variants`, `product_images`, `product_custom_fields`, `categories`, `brands`, `_load_log`.

`products.description_text_length` is the visible text length of the HTML description, so empty or
tag-only descriptions count as missing. BigCommerce returns 0 / "" for unset brand, SEO title and
similar fields; they are stored as NULL.

Deploy: see the header of `deploy.sh`. The token goes into Secret Manager as `bigcommerce-api-token`
by hand in the console; it is never stored in this repo or passed on a command line.

Tests: `python -m pytest -q tests`
