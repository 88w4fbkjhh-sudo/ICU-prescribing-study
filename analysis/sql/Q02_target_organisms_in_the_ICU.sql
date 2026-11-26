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
    UPPER(TRIM(interpretation)) IN ('S','I','R') AND NULLIF(TRIM(ab_name),'') IS NOT NULL AS sir,
    (org_itemid IS NOT NULL OR NULLIF(TRIM(org_name),'') IS NOT NULL)
      AND COALESCE(org_itemid,-1)<>90856
      AND NOT REGEXP_CONTAINS(UPPER(TRIM(COALESCE(org_name,''))),
        '^(NEGATIVE|NO GROWTH|NO ORGANISMS|CANCELLED|CANCELED)($|[^A-Z])') AS organism
  FROM `physionet-data.mimiciv_3_1_hosp.microbiologyevents`
  WHERE spec_itemid = 70012 AND micro_specimen_id IS NOT NULL
),
specimens AS (
  SELECT m.specimen_id, MIN(m.subject_id) AS subject_id, MIN(m.hadm_id) AS hadm_id,
    COUNT(DISTINCT IF(m.organism, m.organism_code, NULL)) AS n_organism_codes
  FROM micro m GROUP BY m.specimen_id
  HAVING COUNT(DISTINCT m.subject_id)=1 AND COUNT(DISTINCT m.hadm_id)=1
     AND COUNT(DISTINCT m.charttime)=1
),
isolates AS (
  SELECT m.specimen_id, m.organism_code, m.isolate_number,
    STRING_AGG(DISTINCT m.organism_name, ' | ' ORDER BY m.organism_name) AS organism_labels,
    MIN(IF(m.sir AND m.storetime >= m.charttime, m.storetime, NULL)) AS first_valid_sir_time
  FROM micro m
  WHERE m.organism
  GROUP BY m.specimen_id, m.organism_code, m.isolate_number
  HAVING COUNTIF(m.sir)>0
),
targets AS (
  SELECT z.*,
    CASE WHEN organism_labels='ESCHERICHIA COLI' THEN 'E. coli'
         WHEN organism_labels='KLEBSIELLA PNEUMONIAE' THEN 'K. pneumoniae' END AS species
  FROM isolates z
  WHERE REGEXP_CONTAINS(organism_labels,
    '(^|[^A-Z])((ESCHERICHIA|E)[^A-Z]+COLI|(KLEBSIELLA|K)[^A-Z]+PNEUMONIAE)([^A-Z]|$)')
),
icu_stay_assignment AS (
  SELECT z.specimen_id, z.organism_code, z.isolate_number, z.organism_labels, z.species, b.subject_id, b.n_organism_codes,
    COUNT(DISTINCT IF(z.first_valid_sir_time>=i.intime AND (z.first_valid_sir_time<i.outtime OR i.outtime IS NULL),
                      i.stay_id, NULL)) AS n_candidate_icu_stays,
    MIN(IF(z.first_valid_sir_time>=i.intime AND z.first_valid_sir_time<i.outtime, i.stay_id, NULL)) AS assigned_stay_id
  FROM targets z
  JOIN specimens b ON b.specimen_id=z.specimen_id
  JOIN adult_icu_stays i ON i.subject_id=b.subject_id AND i.hadm_id=b.hadm_id
  GROUP BY z.specimen_id, z.organism_code, z.isolate_number, z.organism_labels, z.species, b.subject_id, b.n_organism_codes
),
baseline AS (
  SELECT a.*, organism_code IS NOT NULL AND isolate_number IS NOT NULL
    AND n_candidate_icu_stays=1 AND assigned_stay_id IS NOT NULL AS in_icu
  FROM icu_stay_assignment a
),
study_groups AS (
  SELECT b.*, 'laboratory_code' AS aggregation_level, organism_labels AS group_label, organism_code AS laboratory_code FROM baseline b
  UNION ALL
  SELECT b.*, 'species', species, NULL FROM baseline b WHERE species IS NOT NULL
  UNION ALL
  SELECT b.*, 'distinct_total', 'Both species', NULL FROM baseline b WHERE species IS NOT NULL
)
SELECT aggregation_level, group_label, laboratory_code,
  COUNT(DISTINCT specimen_id) AS specimens_with_sir_in_icu_admissions,
  COUNT(DISTINCT IF(organism_code IS NULL OR isolate_number IS NULL, specimen_id, NULL)) AS specimens_with_incomplete_isolate_key,
  COUNTIF(in_icu) AS isolates_in_icu,
  COUNT(DISTINCT IF(in_icu, specimen_id, NULL)) AS specimens_in_icu,
  COUNT(DISTINCT IF(in_icu, assigned_stay_id, NULL)) AS icu_stays,
  COUNT(DISTINCT IF(in_icu, subject_id, NULL)) AS patients_in_icu,
  COUNT(DISTINCT IF(in_icu AND n_organism_codes>1, specimen_id, NULL)) AS icu_specimens_with_multiple_organism_codes
FROM study_groups
GROUP BY aggregation_level, group_label, laboratory_code
ORDER BY CASE aggregation_level WHEN 'distinct_total' THEN 1 WHEN 'species' THEN 2 ELSE 3 END,
         group_label, laboratory_code;
