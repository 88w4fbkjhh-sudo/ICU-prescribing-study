#standardSQL
WITH adult_icu_stays AS (
  SELECT i.subject_id, i.hadm_id, i.stay_id, i.intime, i.outtime
  FROM `physionet-data.mimiciv_3_1_icu.icustays` i
  JOIN `physionet-data.mimiciv_3_1_hosp.patients` p USING (subject_id)
  WHERE p.anchor_age + EXTRACT(YEAR FROM i.intime) - p.anchor_year >= 18
),
micro AS (
  SELECT micro_specimen_id AS specimen_id, subject_id, hadm_id, charttime, storetime,
    org_itemid AS organism_code, isolate_num AS isolate_number, NULLIF(UPPER(TRIM(org_name)), '') AS organism_name,
    ab_itemid AS test_code, UPPER(TRIM(ab_name)) AS test, UPPER(TRIM(interpretation)) AS sir
  FROM `physionet-data.mimiciv_3_1_hosp.microbiologyevents`
  WHERE spec_itemid = 70012 AND micro_specimen_id IS NOT NULL
),
specimens AS (
  SELECT m.specimen_id, MIN(m.subject_id) AS subject_id, MIN(m.hadm_id) AS hadm_id,
    MIN(m.charttime) AS collection_time
  FROM micro m GROUP BY m.specimen_id
  HAVING COUNT(DISTINCT m.subject_id)=1 AND COUNT(DISTINCT m.hadm_id)=1
     AND COUNT(DISTINCT m.charttime)=1
),
target_rows AS (
  SELECT m.*
  FROM micro m
  WHERE m.organism_code IN (80002,80004) AND m.isolate_number IS NOT NULL
    AND NOT REGEXP_CONTAINS(COALESCE(m.organism_name,''),
      '^(NEGATIVE|NO GROWTH|NO ORGANISMS|CANCELLED|CANCELED)($|[^A-Z])')
  QUALIFY MIN(m.organism_name) OVER w = MAX(m.organism_name) OVER w
    AND MIN(m.organism_name) OVER w = CASE m.organism_code WHEN 80002 THEN 'ESCHERICHIA COLI'
                                       WHEN 80004 THEN 'KLEBSIELLA PNEUMONIAE' END
  WINDOW w AS (PARTITION BY m.specimen_id, m.organism_code, m.isolate_number)
),
direct_tests AS (
  SELECT t.specimen_id, t.organism_code, t.isolate_number, t.test_code, t.sir,
    IF(t.storetime >= t.charttime, t.storetime, NULL) AS test_update_time
  FROM target_rows t
  WHERE t.sir IN ('S','I','R') AND CONCAT(CAST(t.test_code AS STRING), ' ', t.test) IN (
    '90022 AMPICILLIN/SULBACTAM','90028 CEFEPIME','90017 CEFTAZIDIME',
    '90018 CEFTRIAXONE','90019 CIPROFLOXACIN','90012 GENTAMICIN','90013 TOBRAMYCIN',
    '90005 CEFAZOLIN','90008 TRIMETHOPRIM/SULFA','90029 MEROPENEM','90026 PIPERACILLIN/TAZO',
    '90004 AMPICILLIN','90014 AMIKACIN','90023 CEFUROXIME','90021 PIPERACILLIN',
    '90011 TETRACYCLINE','90957 ERTAPENEM','90020 IMIPENEM','90949 FOSFOMYCIN','90025 LEVOFLOXACIN')
),
index_times AS (
  SELECT specimen_id, organism_code, isolate_number, MIN(test_update_time) AS index_time
  FROM direct_tests GROUP BY specimen_id, organism_code, isolate_number
),
in_icu AS (
  SELECT b.subject_id, b.hadm_id, z.specimen_id, z.organism_code, z.isolate_number, z.index_time
  FROM index_times z JOIN specimens b USING (specimen_id)
  JOIN adult_icu_stays i ON i.subject_id=b.subject_id AND i.hadm_id=b.hadm_id
    AND z.index_time>=i.intime AND (z.index_time<i.outtime OR i.outtime IS NULL)
  GROUP BY b.subject_id, b.hadm_id, z.specimen_id, z.organism_code, z.isolate_number, z.index_time
  HAVING COUNT(DISTINCT i.stay_id)=1 AND COUNTIF(i.outtime IS NOT NULL)>0
),
earliest_events AS (
  SELECT a.* FROM in_icu a
  QUALIFY DENSE_RANK() OVER (PARTITION BY subject_id ORDER BY index_time)=1
),
cohort AS (
  SELECT subject_id, hadm_id, index_time FROM earliest_events
  QUALIFY COUNT(*) OVER (PARTITION BY subject_id)=1
),
prescription_rows AS (
  SELECT c.subject_id, p.subject_id IS NOT NULL AS has_prescription_row,
    NULLIF(UPPER(TRIM(p.drug)), '') AS drug_name,
    NULLIF(UPPER(TRIM(p.formulary_drug_cd)), '') AS formulary_code,
    NULLIF(UPPER(TRIM(p.route)), '') AS route_code,
    NULLIF(UPPER(TRIM(p.drug_type)), '') AS prescription_row_type,
    p.starttime<=c.index_time AND c.index_time<p.stoptime AS covers_index_time,
    p.subject_id IS NOT NULL AND
      (p.starttime IS NULL OR p.stoptime IS NULL OR p.stoptime<=p.starttime) AS atypical_timing
  FROM cohort c
  LEFT JOIN `physionet-data.mimiciv_3_1_hosp.prescriptions` p
    ON p.subject_id=c.subject_id AND p.hadm_id=c.hadm_id
),
study_groups AS (
  SELECT '0_CONTROL' AS aggregation_level, subject_id, has_prescription_row, covers_index_time, atypical_timing,
    CAST(NULL AS STRING) AS drug_name, CAST(NULL AS STRING) AS formulary_code,
    CAST(NULL AS STRING) AS route_code, CAST(NULL AS STRING) AS prescription_row_type FROM prescription_rows
  UNION ALL
  SELECT '1_PRODUCT', subject_id, has_prescription_row, covers_index_time, atypical_timing,
    drug_name, formulary_code, route_code, prescription_row_type FROM prescription_rows WHERE has_prescription_row
)
SELECT aggregation_level, drug_name, formulary_code, route_code, prescription_row_type,
  COUNT(DISTINCT subject_id) AS n_patients,
  COUNT(DISTINCT IF(has_prescription_row,subject_id,NULL)) AS n_patients_with_prescription_rows,
  COUNTIF(has_prescription_row) AS n_prescription_rows,
  COUNT(DISTINCT IF(covers_index_time,subject_id,NULL)) AS n_patients_with_order_covering_index,
  COUNTIF(covers_index_time) AS n_order_rows_covering_index,
  COUNTIF(atypical_timing) AS n_order_rows_with_atypical_timing
FROM study_groups
GROUP BY aggregation_level, drug_name, formulary_code, route_code, prescription_row_type
ORDER BY aggregation_level, n_patients_with_order_covering_index DESC, n_prescription_rows DESC, drug_name, formulary_code, route_code, prescription_row_type;
