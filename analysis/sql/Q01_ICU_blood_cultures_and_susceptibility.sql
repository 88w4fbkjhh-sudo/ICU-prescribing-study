#standardSQL
-- One aggregate row covers standard blood culture specimens from admissions with at least one adult ICU stay.
-- The specimen result time is the earliest valid storetime across all its S/I/R rows, regardless of location.
WITH adult_icu_stays AS (
  SELECT i.subject_id, i.hadm_id, i.stay_id, i.intime, i.outtime
  FROM `physionet-data.mimiciv_3_1_icu.icustays` i
  JOIN `physionet-data.mimiciv_3_1_hosp.patients` p USING (subject_id)
  WHERE p.anchor_age + EXTRACT(YEAR FROM i.intime) - p.anchor_year >= 18
),
micro AS (
  SELECT micro_specimen_id, subject_id, hadm_id, charttime, storetime, isolate_num,
    UPPER(TRIM(interpretation)) IN ('S','I','R') AND NULLIF(TRIM(ab_name),'') IS NOT NULL
      AND (org_itemid IS NOT NULL OR NULLIF(TRIM(org_name),'') IS NOT NULL)
      AND COALESCE(org_itemid,-1)<>90856
      AND NOT REGEXP_CONTAINS(UPPER(TRIM(COALESCE(org_name,''))),
        '^(NEGATIVE|NO GROWTH|NO ORGANISMS|CANCELLED|CANCELED)($|[^A-Z])') AS sir
  FROM `physionet-data.mimiciv_3_1_hosp.microbiologyevents`
  WHERE spec_itemid = 70012 AND micro_specimen_id IS NOT NULL
),
specimens AS (
  SELECT m.micro_specimen_id, MIN(m.subject_id) AS subject_id, MIN(m.hadm_id) AS hadm_id,
    COUNTIF(m.sir) AS n_sir_rows, COUNTIF(m.sir AND m.isolate_num IS NOT NULL) AS n_sir_rows_with_isolate_number,
    MIN(IF(m.sir AND m.storetime >= m.charttime, m.storetime, NULL)) AS first_valid_sir_time
  FROM micro AS m
  GROUP BY m.micro_specimen_id
  HAVING COUNT(DISTINCT m.subject_id)=1 AND COUNT(DISTINCT m.hadm_id)=1
     AND COUNT(DISTINCT m.charttime)=1
),
icu_stay_assignment AS (
  SELECT b.micro_specimen_id, b.subject_id, b.n_sir_rows, b.n_sir_rows_with_isolate_number, b.first_valid_sir_time,
    COUNT(DISTINCT IF(b.first_valid_sir_time>=i.intime AND (b.first_valid_sir_time<i.outtime OR i.outtime IS NULL),
                      i.stay_id, NULL)) AS n_candidate_icu_stays,
    MIN(IF(b.first_valid_sir_time>=i.intime AND b.first_valid_sir_time<i.outtime, i.stay_id, NULL)) AS assigned_stay_with_known_exit
  FROM specimens AS b
  JOIN adult_icu_stays AS i ON b.subject_id = i.subject_id AND b.hadm_id = i.hadm_id
  GROUP BY b.micro_specimen_id, b.subject_id, b.n_sir_rows, b.n_sir_rows_with_isolate_number, b.first_valid_sir_time
)
SELECT COUNT(*) AS specimens_from_icu_admissions,
  COUNTIF(n_sir_rows > 0) AS specimens_with_sir,
  COUNTIF(n_sir_rows > 0 AND n_sir_rows_with_isolate_number = 0) AS sir_specimens_without_isolate_number,
  COUNTIF(n_sir_rows > 0 AND first_valid_sir_time IS NULL) AS sir_specimens_without_valid_result_time,
  COUNTIF(first_valid_sir_time IS NOT NULL AND n_candidate_icu_stays = 0) AS first_sir_outside_icu,
  COUNTIF(n_candidate_icu_stays > 1 OR (n_candidate_icu_stays = 1 AND assigned_stay_with_known_exit IS NULL)) AS uncertain_icu_stay_assignment,
  COUNTIF(n_candidate_icu_stays = 1 AND assigned_stay_with_known_exit IS NOT NULL) AS first_sir_in_icu,
  COUNT(DISTINCT IF(n_candidate_icu_stays = 1 AND assigned_stay_with_known_exit IS NOT NULL, subject_id, NULL)) AS patients_in_icu,
  COUNT(DISTINCT IF(n_candidate_icu_stays = 1, assigned_stay_with_known_exit, NULL)) AS icu_stays
FROM icu_stay_assignment;
