#standardSQL
WITH adult_icu_admissions AS (
  SELECT DISTINCT i.subject_id, i.hadm_id
  FROM `physionet-data.mimiciv_3_1_icu.icustays` i
  JOIN `physionet-data.mimiciv_3_1_hosp.patients` p USING (subject_id)
  WHERE p.anchor_age + EXTRACT(YEAR FROM i.intime) - p.anchor_year >= 18
),
micro AS (
  SELECT micro_specimen_id AS specimen_id, subject_id, hadm_id, charttime, storetime,
    org_itemid AS organism_code, isolate_num AS isolate_number, NULLIF(UPPER(TRIM(org_name)), '') AS organism_name,
    ab_itemid AS test_code, NULLIF(UPPER(TRIM(ab_name)), '') AS test,
    UPPER(TRIM(interpretation)) AS sir
  FROM `physionet-data.mimiciv_3_1_hosp.microbiologyevents`
  WHERE spec_itemid = 70012 AND micro_specimen_id IS NOT NULL
),
specimens AS (
  SELECT m.specimen_id, MIN(m.subject_id) AS subject_id, MIN(m.hadm_id) AS hadm_id
  FROM micro m GROUP BY m.specimen_id
  HAVING COUNT(DISTINCT m.subject_id)=1 AND COUNT(DISTINCT m.hadm_id)=1
     AND COUNT(DISTINCT m.charttime)=1
),
target_organism_rows AS (
  SELECT m.*
  FROM micro m
  JOIN specimens b ON b.specimen_id = m.specimen_id
  JOIN adult_icu_admissions i ON i.subject_id = b.subject_id AND i.hadm_id = b.hadm_id
  WHERE m.organism_code IN (80002,80004) AND m.isolate_number IS NOT NULL
    AND NOT REGEXP_CONTAINS(COALESCE(m.organism_name,''),
      '^(NEGATIVE|NO GROWTH|NO ORGANISMS|CANCELLED|CANCELED)($|[^A-Z])')
),
isolates AS (
  SELECT m.specimen_id, m.organism_code, m.isolate_number
  FROM target_organism_rows m GROUP BY m.specimen_id, m.organism_code, m.isolate_number
  HAVING MIN(m.organism_name) = MAX(m.organism_name)
     AND MIN(m.organism_name) = CASE m.organism_code WHEN 80002 THEN 'ESCHERICHIA COLI'
                                       WHEN 80004 THEN 'KLEBSIELLA PNEUMONIAE' END
),
tests AS (
  SELECT m.specimen_id, m.organism_code, m.isolate_number, m.test_code, m.test,
    MIN(IF(m.storetime >= m.charttime, m.storetime, NULL)) AS first_valid_test_time
  FROM target_organism_rows m
  JOIN isolates z USING (specimen_id, organism_code, isolate_number)
  WHERE m.sir IN ('S','I','R') AND m.test IS NOT NULL
  GROUP BY m.specimen_id, m.organism_code, m.isolate_number, m.test_code, m.test
),
index_times AS (
  SELECT t.*, MIN(first_valid_test_time) OVER (PARTITION BY specimen_id, organism_code, isolate_number) AS first_sir_time
  FROM tests t
)
SELECT test_code, test, COUNT(*) AS n_isolates,
  COUNTIF(first_valid_test_time = first_sir_time) AS n_isolates_tested_at_first_sir,
  COUNTIF(first_valid_test_time > first_sir_time) AS n_isolates_first_tested_later,
  COUNTIF(first_valid_test_time IS NULL) AS n_isolates_without_valid_test_time
FROM index_times
GROUP BY test_code, test
ORDER BY n_isolates DESC, test, test_code;
