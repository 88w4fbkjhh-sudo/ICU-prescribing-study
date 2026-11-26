prescription_rows AS (
  SELECT {{cohort_projection}}, {{has_prescription_row}} AS has_prescription_row,
    p.starttime AS order_start, p.stoptime AS order_stop,
    UPPER(TRIM(p.formulary_drug_cd)) AS formulary_code,
    UPPER(TRIM(p.route)) AS route_code, UPPER(TRIM(p.drug_type)) AS order_type,
    UPPER(TRIM(p.drug)) AS drug_name
  FROM cohort c {{admission_prescription_join}}
)
