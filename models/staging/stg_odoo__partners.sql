-- Contacts (customers, ship-to addresses) with the company they belong to, customer type and tag flags.
-- Contact tags (res.partner.category ids): 923 Brand Ambassador, 667 Employee, 924 NPD, 909 SEMA,
-- 900 Vendor, 629 Ft. Washington Precision. Customer type and tags fall back to the company's.
CREATE OR REPLACE VIEW staging.stg_odoo__partners
OPTIONS (description = 'Odoo contacts with commercial partner, customer type, tag flags and address') AS
SELECT
  p.id AS partner_id,
  p.name AS partner_name,
  p.commercial_partner_id,
  cp.name AS customer_name,
  cp.is_company AS customer_is_company,
  COALESCE(NULLIF(p.x_studio_customer_type, ''), NULLIF(cp.x_studio_customer_type, '')) AS customer_type,
  ARRAY(SELECT DISTINCT t FROM UNNEST(ARRAY_CONCAT(IFNULL(p.category_id, []), IFNULL(cp.category_id, []))) AS t) AS tag_ids,
  923 IN UNNEST(ARRAY_CONCAT(IFNULL(p.category_id, []), IFNULL(cp.category_id, []))) AS is_brand_ambassador,
  667 IN UNNEST(ARRAY_CONCAT(IFNULL(p.category_id, []), IFNULL(cp.category_id, []))) AS is_employee,
  924 IN UNNEST(ARRAY_CONCAT(IFNULL(p.category_id, []), IFNULL(cp.category_id, []))) AS is_npd,
  909 IN UNNEST(ARRAY_CONCAT(IFNULL(p.category_id, []), IFNULL(cp.category_id, []))) AS is_sema,
  900 IN UNNEST(ARRAY_CONCAT(IFNULL(p.category_id, []), IFNULL(cp.category_id, []))) AS is_vendor,
  629 IN UNNEST(ARRAY_CONCAT(IFNULL(p.category_id, []), IFNULL(cp.category_id, []))) AS is_precision,
  p.country_id__display AS country,
  p.state_id__display AS state,
  NULLIF(TRIM(p.city), '') AS city,
  NULLIF(TRIM(p.zip), '') AS zip,
  CASE WHEN p.country_id__display IS NULL THEN 'Unknown'
       WHEN p.country_id__display IN ('United States', 'Puerto Rico') THEN 'United States'
       WHEN p.country_id__display = 'Canada' THEN 'Canada'
       ELSE 'International' END AS market,
  p.email,
  p.active,
  p.create_date AS created_at
FROM raw_odoo.res_partner p
LEFT JOIN raw_odoo.res_partner cp ON cp.id = p.commercial_partner_id;
