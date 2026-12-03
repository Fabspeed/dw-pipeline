# Ads and calls via Windsor.ai (`raw_ads`)

Windsor.ai (Standard plan, account kabeer@llamacapital.partners) exports ad and call data into `fabspeed-dw-prod.raw_ads`. It's configured in the Windsor dashboard under **Destinations → BigQuery**. There is no code for this in the repository; this page is the record of how it's set up.

## Connection

- Authentication: **Service Account** using a JSON key for `sa-windsor-loader`. That account can write only to `raw_ads`.
- If the key is rotated, edit each task in Windsor and upload the new file.

## Tasks

All three tasks use the same settings:

| Setting | Value |
|---|---|
| Schedule | daily, 10:00 UTC (5 or 6 AM Eastern) |
| Date range | `date_preset=last_30d`: each run re-pulls the last 30 days |
| Columns to match | `date`: rows for each re-pulled date are replaced |
| First run | 2-year backfill |
| Partitioning | `date`, daily |

| Task ID | Table | Source and account | One row per | Clustered by |
|---|---|---|---|---|
| 55675 | `google_ads_campaign_daily` | `google_ads` 644-371-3113 | campaign per day | `campaign_id` |
| 55678 | `meta_ads_campaign_daily` | `facebook` 431032237813330 | campaign per day | `campaign_id` |
| 55679 | `callrail_calls` | `callrail` 1514 | call | `calls__source` |

Why 30 days are re-pulled each run: Google and Meta keep updating conversions for weeks after the click, and CallRail call values are entered by hand later.

## Fields

**Google Ads (19 fields):** date, account_id, account_name, currency, campaign_id, campaign, campaign_type, campaign_status, spend, impressions, clicks, interactions, conversions, conversion_value, all_conversions, all_conversions_value, view_through_conversions, phone_calls, search_impression_share

**Meta Ads (18 fields):** date, account_id, account_name, account_currency, campaign_id, campaign, campaign_objective, spend, impressions, reach, clicks, link_clicks, actions_add_to_cart, actions_initiate_checkout, actions_purchase, action_values_purchase, actions_lead, actions_click_to_call_call_confirm

**CallRail (26 fields selected; the table has 27 columns):** date, calls__id, calls__start_time, calls__direction, calls__call_type, calls__answered, calls__voicemail, calls__first_call, calls__duration, calls__source, calls__source_name, calls__medium, calls__campaign, calls__utm_source, calls__utm_medium, calls__utm_campaign, calls__gclid, calls__fbclid, calls__msclkid, calls__landing_page_url, calls__lead_status, calls__value, calls__tags, calls__agent_email, calls__customer_state, calls__customer_phone_number

To change fields, edit the task's Connector URL in Windsor (the `fields=` parameter). New columns are added to the table on the next run.

## Decisions (Kabeer)

- **Caller phone numbers are stored** in `callrail_calls` (2026-12-02), so "phone_paid" orders can be matched to Odoo in the warehouse. Only engineers should have access to `raw_ads`.
- Windsor's custom fields (`wcf__calls`, `wcf__call_conversion`) are not exported. Those calculations belong in staging.
- **GA4 does not go through Windsor.** It uses GA4's own BigQuery export, daily only.
- Microsoft Ads isn't connected in Windsor yet. When it is, add `microsoft_ads_campaign_daily` with the same fields and settings as Google Ads.

## Notes for staging

- `reach` (Meta) and `search_impression_share` (Google) can't be summed across days or campaigns.
- `calls__value` arrives as text. Cast it to a number.
- A "converted call" is a call whose `calls__value` is greater than 0. Values are typed in by hand, so only tagged calls count.
