#standardSQL
-- Optional full replay in the authorized MIMIC-IV 3.1 BigQuery environment.
-- Each of the four queries reads its original inputs and stores aggregate rows in a temporary table.
-- Reruns can incur BigQuery processing charges. Review your project billing settings before running.
-- To request a fresh execution, turn off cached results in Query settings if available.
-- The final table compares every reported numeric field, including expected NULLs.
-- Missing, extra and duplicate result keys all fail. Each row key should occur once.

-- Source: Q06_IV_prescription_susceptibility_matching.sql
CREATE TEMP TABLE replay_Q06 AS
-- Q06. Match IV prescriptions to direct susceptibility tests for the index isolate (MIMIC-IV 3.1).
-- The aggregate table uses the categories and feasibility denominator specified in the protocol.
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
  SELECT specimen_id, organism_code, isolate_number, MIN(test_update_time) AS index_time,
    ARRAY_AGG(STRUCT(test_code, sir, test_update_time)) AS results
  FROM direct_tests GROUP BY specimen_id, organism_code, isolate_number
),
in_icu AS (
  SELECT b.subject_id, b.hadm_id, z.specimen_id, z.organism_code, z.isolate_number, z.index_time,
    ANY_VALUE(z.results) AS results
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
  SELECT p.subject_id, p.hadm_id, p.organism_code, p.index_time,
    ARRAY(
      SELECT AS STRUCT r.test_code,
        IF(COUNT(DISTINCT r.sir)=1, MIN(r.sir), 'CONFLICT') AS sir
      FROM UNNEST(p.results) r
      WHERE r.test_update_time <= p.index_time
      GROUP BY r.test_code
    ) AS panel
  FROM earliest_events p
  QUALIFY COUNT(*) OVER (PARTITION BY p.subject_id)=1
),
catalog AS (
  SELECT reg.agent, reg.ast_code, reg.order_mode, formulary_code
  FROM UNNEST([
    STRUCT('AMIKACIN' AS agent, 90014 AS ast_code, 'delegated_dosing' AS order_mode, 'AMIKDBRX' AS product_codes),
    STRUCT('AMIKACIN', 90014, 'standard', 'AMIK500'),
    STRUCT('AMPICILLIN', 90004, 'standard', 'AMP1I'),
    STRUCT('AMPICILLIN/SULBACTAM', 90022, 'protocol', 'UNAS3GC'),
    STRUCT('AMPICILLIN/SULBACTAM', 90022, 'standard', 'UNAS1.5I UNAS3I'),
    STRUCT('AZTREONAM', CAST(NULL AS INT64), 'standard', 'AZTR1000FB AZTR1000I AZTR1I AZTR1IVPB AZTR2FB AZTR2I'),
    STRUCT('CEFAZOLIN', 90005, 'standard', 'CEFA10I CEFA1F CEFA1I CEFA2D CEFA2D100'),
    STRUCT('CEFEPIME', 90028, 'protocol', 'CEFE1000GC'),
    STRUCT('CEFEPIME', 90028, 'standard', 'CEFE1/100MBP CEFE1000I CEFE1I CEFE2F CEFE2I'),
    STRUCT('CEFTAROLINE', CAST(NULL AS INT64), 'standard', 'CEFT600I'),
    STRUCT('CEFTAZIDIME', 90017, 'standard', 'CEF2I CEFT1000I CEFT1V CEFT2I CEFT2IMBP'),
    STRUCT('CEFTAZIDIME/AVIBACTAM', CAST(NULL AS INT64), 'standard', 'AVYC2.5I'),
    STRUCT('CEFTRIAXONE', 90018, 'standard', 'CEFR1I CEFR1MB CEFR2I CEFR2IMB CEFX1F CEFX2F'),
    STRUCT('CIPROFLOXACIN', 90019, 'standard', 'CIPR200PM CIPR400PM CIPRO400I'),
    STRUCT('CLINDAMYCIN', CAST(NULL AS INT64), 'standard', 'CLIN600I CLIN9000I CLIN900PM'),
    STRUCT('DAPTOMYCIN', CAST(NULL AS INT64), 'standard', 'DAPT350I DAPT500I DAPT500V'),
    STRUCT('DOXYCYCLINE', CAST(NULL AS INT64), 'standard', 'DOXY100I'),
    STRUCT('ERTAPENEM', 90957, 'standard', 'ERTA1I'),
    STRUCT('ERYTHROMYCIN', CAST(NULL AS INT64), 'standard', 'ERYT500I'),
    STRUCT('GENTAMICIN', 90012, 'delegated_dosing', 'GENTDBRX'),
    STRUCT('GENTAMICIN', 90012, 'standard', 'GENT100PM GENT120FD GENT60PM GENT80I'),
    STRUCT('LEVOFLOXACIN', 90025, 'protocol', 'LEVO750PMGC'),
    STRUCT('LEVOFLOXACIN', 90025, 'standard', 'LEVO250PM LEVO500PM LEVO750 LEVO750PM'),
    STRUCT('LINEZOLID', CAST(NULL AS INT64), 'standard', 'LINE600I'),
    STRUCT('MEROPENEM', 90029, 'protocol', 'MERO1000GC MERODESEN'),
    STRUCT('MEROPENEM', 90029, 'standard', 'MERO1000I MERO1I MERO500I'),
    STRUCT('METRONIDAZOLE', CAST(NULL AS INT64), 'standard', 'METR500PM'),
    STRUCT('NAFCILLIN', CAST(NULL AS INT64), 'standard', 'NAFC2F'),
    STRUCT('PIPERACILLIN/TAZOBACTAM', 90026, 'standard', 'ZOSY2.25I ZOSY3.375FB ZOSY4.5I ZOSY4FPB'),
    STRUCT('STREPTOMYCIN', CAST(NULL AS INT64), 'standard', 'STRE1I'),
    STRUCT('TIGECYCLINE', CAST(NULL AS INT64), 'standard', 'TIGE50I'),
    STRUCT('TOBRAMYCIN', 90013, 'delegated_dosing', 'TOBRDBRX'),
    STRUCT('TOBRAMYCIN', 90013, 'standard', 'TOBR80I'),
    STRUCT('TRIMETHOPRIM/SULFAMETHOXAZOLE', 90008, 'standard', 'BACT10I'),
    STRUCT('VANCOMYCIN', CAST(NULL AS INT64), 'delegated_dosing', 'VANCODBP'),
    STRUCT('VANCOMYCIN', CAST(NULL AS INT64), 'standard', 'VAN1250NS VANC1F VANC1I VANC1IADAPT VANC500F VANC500I VANC750F VANCO10I')
  ]) reg CROSS JOIN UNNEST(SPLIT(reg.product_codes,' ')) formulary_code
),
prescription_rows AS (
  SELECT c.subject_id, c.organism_code, c.index_time, c.panel, p.subject_id IS NOT NULL AS has_prescription_row,
    p.starttime AS order_start, p.stoptime AS order_stop,
    UPPER(TRIM(p.formulary_drug_cd)) AS formulary_code,
    UPPER(TRIM(p.route)) AS route_code, UPPER(TRIM(p.drug_type)) AS order_type,
    UPPER(TRIM(p.drug)) AS drug_name
  FROM cohort c LEFT JOIN `physionet-data.mimiciv_3_1_hosp.prescriptions` p
    ON p.subject_id=c.subject_id AND p.hadm_id=c.hadm_id
),
order_selection AS (
  SELECT l.subject_id, l.organism_code, l.has_prescription_row, d.ast_code,
    CASE WHEN d.agent IS NOT NULL THEN d.agent
         WHEN l.drug_name='AMP' AND l.formulary_code='AMP' AND l.order_type='BASE' AND l.route_code='IV'
           THEN 'UNRESOLVED_AMP' END AS agent,
    CASE WHEN l.route_code='PB' THEN 'pb' ELSE COALESCE(d.order_mode,'unrecognized') END AS order_mode,
    l.order_start<=l.index_time AND l.index_time<l.order_stop AS covers_index,
    (l.order_start IS NULL AND (l.order_stop IS NULL OR l.order_stop>l.index_time))
      OR (l.order_start<=l.index_time AND (l.order_stop IS NULL OR l.order_stop<=l.order_start)) AS could_cover_index,
    (SELECT r.sir FROM UNNEST(l.panel) r WHERE r.test_code=d.ast_code) AS sir
  FROM prescription_rows l LEFT JOIN catalog d
    ON l.formulary_code=d.formulary_code AND l.order_type='MAIN'
    AND l.route_code IN ('IV','IV BOLUS','IV DRIP','PB')
),
pairs AS (
  -- The row with a NULL agent retains whether the admission has any prescription records.
  SELECT subject_id, organism_code, agent, ast_code, sir, LOGICAL_OR(has_prescription_row) AS has_prescription_source,
    COUNTIF(agent IS NOT NULL AND order_mode='standard') AS n_standard_order_rows,
    COUNTIF(agent IS NOT NULL AND order_mode='standard' AND covers_index) AS n_definite_order_rows,
    COUNTIF(agent IS NOT NULL AND (could_cover_index OR (order_mode<>'standard' AND covers_index)))>0 AS possible
  FROM order_selection
  GROUP BY subject_id, organism_code, agent, ast_code, sir
),
-- Patient-level classification
per_patient AS (
  SELECT subject_id, organism_code, LOGICAL_OR(has_prescription_source) AS has_prescription_source,
    COUNTIF(n_definite_order_rows>0) AS n_definite_agents,
    COUNTIF(n_definite_order_rows=0 AND possible) AS n_possible_agents,
    COUNTIF(n_definite_order_rows>0 AND sir='S') AS n_s,
    COUNTIF(n_definite_order_rows>0 AND sir='I') AS n_i,
    COUNTIF(n_definite_order_rows>0 AND sir='R') AS n_r,
    COUNTIF(n_definite_order_rows>0 AND sir='CONFLICT') AS n_conflict,
    COUNTIF(n_definite_order_rows>0 AND ast_code IS NULL) AS n_without_ast_code,
    COUNTIF(n_definite_order_rows>0 AND ast_code IS NOT NULL AND sir IS NULL) AS n_mapped_without_test_at_index,
    COUNTIF(n_definite_order_rows=0 AND possible AND (sir='S' OR agent='UNRESOLVED_AMP')) AS n_possible_s_or_uncertain_identity,
    COUNTIF(n_definite_order_rows=0 AND possible AND COALESCE(sir,'ABSENT')<>'R') AS n_possible_without_definite_r,
    COUNTIF(n_definite_order_rows>1) AS n_pairs_with_overlapping_orders,
    SUM(n_standard_order_rows) AS standard_order_rows,
    SUM(n_definite_order_rows) AS definite_order_rows,
    SUM(IF(ast_code IS NOT NULL,n_definite_order_rows,0)) AS order_rows_with_ast_code
  FROM pairs
  GROUP BY subject_id, organism_code
),
classification AS (
  SELECT p.*,
    CASE
      WHEN n_s>0 THEN 1
      WHEN NOT has_prescription_source THEN 5
      WHEN n_definite_agents=0 AND n_possible_agents=0 THEN 4
      WHEN n_definite_agents=0 THEN 5
      WHEN n_r=n_definite_agents AND n_possible_without_definite_r=0 THEN 2
      WHEN n_r=n_definite_agents OR n_possible_s_or_uncertain_identity>0 THEN 5
      ELSE 3
    END AS category
  FROM per_patient p
),
group_summary AS (
  SELECT study_group, COUNT(*) AS index_patients, COUNT(DISTINCT subject_id) AS distinct_patients,
    COUNTIF(category=1) AS c1_at_least_one_s,
    COUNTIF(category=2) AS c2_all_r,
    COUNTIF(category=3) AS c3_iv_with_i_conflict_or_missing_test,
    COUNTIF(category=4) AS c4_no_iv_order_identified,
    COUNTIF(category=5) AS c5_uncertain_exposure,
    COUNTIF(n_definite_agents>0) AS patients_with_definite_iv,
    COUNTIF(n_definite_agents=0 AND n_possible_agents>0) AS patients_with_possible_iv_only,
    COUNTIF(NOT has_prescription_source) AS patients_without_prescription_source,
    COUNTIF(n_definite_agents>0 AND n_possible_agents>0) AS patients_with_definite_and_additional_possible_agent,
    COUNTIF(n_definite_agents>=2) AS patients_with_at_least_two_definite_agents,
    SUM(n_definite_agents) AS definite_pairs, SUM(n_s) AS pairs_s, SUM(n_i) AS pairs_i,
    SUM(n_r) AS pairs_r, SUM(n_conflict) AS conflicting_pairs,
    SUM(n_without_ast_code) AS pairs_without_ast_code, SUM(n_mapped_without_test_at_index) AS pairs_with_ast_code_but_no_test_at_index,
    SUM(n_pairs_with_overlapping_orders) AS pairs_with_overlapping_orders,
    SUM(standard_order_rows) AS standard_iv_order_rows, SUM(definite_order_rows) AS definite_order_rows_at_index,
    SUM(order_rows_with_ast_code) AS definite_order_rows_with_ast_code
  FROM classification
  CROSS JOIN UNNEST(['TOTAL', CASE organism_code WHEN 80002 THEN 'E. coli'
                                       WHEN 80004 THEN 'K. pneumoniae' END]) AS study_group
  GROUP BY study_group
)
SELECT a.*,
  c1_at_least_one_s+c2_all_r AS n_interpretable,
  index_patients-c4_no_iv_order_identified AS interpretability_denominator,
  ROUND(100*SAFE_DIVIDE(c1_at_least_one_s+c2_all_r,
                        index_patients-c4_no_iv_order_identified),1) AS interpretability_pct,
  index_patients-(c1_at_least_one_s+c2_all_r+c3_iv_with_i_conflict_or_missing_test
                  +c4_no_iv_order_identified+c5_uncertain_exposure) AS category_balance_difference,
  definite_pairs-(pairs_s+pairs_i+pairs_r+conflicting_pairs+pairs_without_ast_code
                 +pairs_with_ast_code_but_no_test_at_index) AS pair_balance_difference
FROM group_summary a
ORDER BY IF(study_group='TOTAL',0,1), study_group;

-- Source: Q07_uncertainty_audit.sql
CREATE TEMP TABLE replay_Q07 AS
-- Q07. Audit reasons for uncertainty and patient–agent pairs with a direct R result at the index time (MIMIC-IV 3.1).
-- Each patient has one primary reason. Additional indicators can overlap.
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
  SELECT specimen_id, organism_code, isolate_number, MIN(test_update_time) AS index_time,
    ARRAY_AGG(STRUCT(test_code, sir, test_update_time)) AS results
  FROM direct_tests GROUP BY specimen_id, organism_code, isolate_number
),
in_icu AS (
  SELECT b.subject_id, b.hadm_id, z.specimen_id, z.organism_code, z.isolate_number, z.index_time,
    ANY_VALUE(z.results) AS results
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
  SELECT p.subject_id, p.hadm_id, p.organism_code, p.index_time,
    ARRAY(
      SELECT AS STRUCT r.test_code,
        IF(COUNT(DISTINCT r.sir)=1, MIN(r.sir), 'CONFLICT') AS sir
      FROM UNNEST(p.results) r
      WHERE r.test_update_time <= p.index_time
      GROUP BY r.test_code
    ) AS panel
  FROM earliest_events p
  QUALIFY COUNT(*) OVER (PARTITION BY p.subject_id)=1
),
catalog AS (
  SELECT reg.agent, reg.ast_code, reg.order_mode, formulary_code
  FROM UNNEST([
    STRUCT('AMIKACIN' AS agent, 90014 AS ast_code, 'delegated_dosing' AS order_mode, 'AMIKDBRX' AS product_codes),
    STRUCT('AMIKACIN', 90014, 'standard', 'AMIK500'),
    STRUCT('AMPICILLIN', 90004, 'standard', 'AMP1I'),
    STRUCT('AMPICILLIN/SULBACTAM', 90022, 'protocol', 'UNAS3GC'),
    STRUCT('AMPICILLIN/SULBACTAM', 90022, 'standard', 'UNAS1.5I UNAS3I'),
    STRUCT('AZTREONAM', CAST(NULL AS INT64), 'standard', 'AZTR1000FB AZTR1000I AZTR1I AZTR1IVPB AZTR2FB AZTR2I'),
    STRUCT('CEFAZOLIN', 90005, 'standard', 'CEFA10I CEFA1F CEFA1I CEFA2D CEFA2D100'),
    STRUCT('CEFEPIME', 90028, 'protocol', 'CEFE1000GC'),
    STRUCT('CEFEPIME', 90028, 'standard', 'CEFE1/100MBP CEFE1000I CEFE1I CEFE2F CEFE2I'),
    STRUCT('CEFTAROLINE', CAST(NULL AS INT64), 'standard', 'CEFT600I'),
    STRUCT('CEFTAZIDIME', 90017, 'standard', 'CEF2I CEFT1000I CEFT1V CEFT2I CEFT2IMBP'),
    STRUCT('CEFTAZIDIME/AVIBACTAM', CAST(NULL AS INT64), 'standard', 'AVYC2.5I'),
    STRUCT('CEFTRIAXONE', 90018, 'standard', 'CEFR1I CEFR1MB CEFR2I CEFR2IMB CEFX1F CEFX2F'),
    STRUCT('CIPROFLOXACIN', 90019, 'standard', 'CIPR200PM CIPR400PM CIPRO400I'),
    STRUCT('CLINDAMYCIN', CAST(NULL AS INT64), 'standard', 'CLIN600I CLIN9000I CLIN900PM'),
    STRUCT('DAPTOMYCIN', CAST(NULL AS INT64), 'standard', 'DAPT350I DAPT500I DAPT500V'),
    STRUCT('DOXYCYCLINE', CAST(NULL AS INT64), 'standard', 'DOXY100I'),
    STRUCT('ERTAPENEM', 90957, 'standard', 'ERTA1I'),
    STRUCT('ERYTHROMYCIN', CAST(NULL AS INT64), 'standard', 'ERYT500I'),
    STRUCT('GENTAMICIN', 90012, 'delegated_dosing', 'GENTDBRX'),
    STRUCT('GENTAMICIN', 90012, 'standard', 'GENT100PM GENT120FD GENT60PM GENT80I'),
    STRUCT('LEVOFLOXACIN', 90025, 'protocol', 'LEVO750PMGC'),
    STRUCT('LEVOFLOXACIN', 90025, 'standard', 'LEVO250PM LEVO500PM LEVO750 LEVO750PM'),
    STRUCT('LINEZOLID', CAST(NULL AS INT64), 'standard', 'LINE600I'),
    STRUCT('MEROPENEM', 90029, 'protocol', 'MERO1000GC MERODESEN'),
    STRUCT('MEROPENEM', 90029, 'standard', 'MERO1000I MERO1I MERO500I'),
    STRUCT('METRONIDAZOLE', CAST(NULL AS INT64), 'standard', 'METR500PM'),
    STRUCT('NAFCILLIN', CAST(NULL AS INT64), 'standard', 'NAFC2F'),
    STRUCT('PIPERACILLIN/TAZOBACTAM', 90026, 'standard', 'ZOSY2.25I ZOSY3.375FB ZOSY4.5I ZOSY4FPB'),
    STRUCT('STREPTOMYCIN', CAST(NULL AS INT64), 'standard', 'STRE1I'),
    STRUCT('TIGECYCLINE', CAST(NULL AS INT64), 'standard', 'TIGE50I'),
    STRUCT('TOBRAMYCIN', 90013, 'delegated_dosing', 'TOBRDBRX'),
    STRUCT('TOBRAMYCIN', 90013, 'standard', 'TOBR80I'),
    STRUCT('TRIMETHOPRIM/SULFAMETHOXAZOLE', 90008, 'standard', 'BACT10I'),
    STRUCT('VANCOMYCIN', CAST(NULL AS INT64), 'delegated_dosing', 'VANCODBP'),
    STRUCT('VANCOMYCIN', CAST(NULL AS INT64), 'standard', 'VAN1250NS VANC1F VANC1I VANC1IADAPT VANC500F VANC500I VANC750F VANCO10I')
  ]) reg CROSS JOIN UNNEST(SPLIT(reg.product_codes,' ')) formulary_code
),
prescription_rows AS (
  SELECT c.subject_id, c.organism_code, c.index_time, c.panel, p.subject_id IS NOT NULL AS has_prescription_row,
    p.starttime AS order_start, p.stoptime AS order_stop,
    UPPER(TRIM(p.formulary_drug_cd)) AS formulary_code,
    UPPER(TRIM(p.route)) AS route_code, UPPER(TRIM(p.drug_type)) AS order_type,
    UPPER(TRIM(p.drug)) AS drug_name
  FROM cohort c LEFT JOIN `physionet-data.mimiciv_3_1_hosp.prescriptions` p
    ON p.subject_id=c.subject_id AND p.hadm_id=c.hadm_id
),
order_selection AS (
  SELECT l.subject_id, l.organism_code, l.has_prescription_row, d.ast_code,
    CASE WHEN d.agent IS NOT NULL THEN d.agent
         WHEN l.drug_name='AMP' AND l.formulary_code='AMP' AND l.order_type='BASE' AND l.route_code='IV'
           THEN 'UNRESOLVED_AMP' END AS agent,
    CASE WHEN l.route_code='PB' THEN 'pb' ELSE COALESCE(d.order_mode,'unrecognized') END AS order_mode,
    l.order_start<=l.index_time AND l.index_time<l.order_stop AS covers_index,
    (l.order_start IS NULL AND (l.order_stop IS NULL OR l.order_stop>l.index_time))
      OR (l.order_start<=l.index_time AND (l.order_stop IS NULL OR l.order_stop<=l.order_start)) AS could_cover_index,
    (SELECT r.sir FROM UNNEST(l.panel) r WHERE r.test_code=d.ast_code) AS sir
  FROM prescription_rows l LEFT JOIN catalog d
    ON l.formulary_code=d.formulary_code AND l.order_type='MAIN'
    AND l.route_code IN ('IV','IV BOLUS','IV DRIP','PB')
),
pairs AS (
  -- The row with a NULL agent retains whether the admission has any prescription records.
  SELECT subject_id, organism_code, agent, ast_code, sir, LOGICAL_OR(has_prescription_row) AS has_prescription_source,
    COUNTIF(agent IS NOT NULL AND order_mode='standard') AS n_standard_order_rows,
    COUNTIF(agent IS NOT NULL AND order_mode='standard' AND covers_index) AS n_definite_order_rows,
    COUNTIF(agent IS NOT NULL AND (could_cover_index OR (order_mode<>'standard' AND covers_index)))>0 AS possible
  FROM order_selection
  GROUP BY subject_id, organism_code, agent, ast_code, sir
),
-- Patient-level classification
per_patient AS (
  SELECT subject_id, organism_code, LOGICAL_OR(has_prescription_source) AS has_prescription_source,
    COUNTIF(n_definite_order_rows>0) AS n_definite_agents,
    COUNTIF(n_definite_order_rows=0 AND possible) AS n_possible_agents,
    COUNTIF(n_definite_order_rows=0 AND possible AND sir='S')>0 AS possible_s,
    COUNTIF(n_definite_order_rows=0 AND possible AND agent='UNRESOLVED_AMP')>0 AS possible_unresolved_amp,
    COUNTIF(n_definite_order_rows>0 AND sir='S') AS n_s,
    COUNTIF(n_definite_order_rows>0 AND sir='I') AS n_i,
    COUNTIF(n_definite_order_rows>0 AND sir='R') AS n_r,
    COUNTIF(n_definite_order_rows>0 AND sir='CONFLICT') AS n_conflict,
    COUNTIF(n_definite_order_rows>0 AND ast_code IS NULL) AS n_without_ast_code,
    COUNTIF(n_definite_order_rows>0 AND ast_code IS NOT NULL AND sir IS NULL) AS n_mapped_without_test_at_index,
    COUNTIF(n_definite_order_rows=0 AND possible AND (sir='S' OR agent='UNRESOLVED_AMP')) AS n_possible_s_or_uncertain_identity,
    COUNTIF(n_definite_order_rows=0 AND possible AND COALESCE(sir,'ABSENT')<>'R') AS n_possible_without_definite_r,
    COUNTIF(n_definite_order_rows>1) AS n_pairs_with_overlapping_orders,
    SUM(n_standard_order_rows) AS standard_order_rows,
    SUM(n_definite_order_rows) AS definite_order_rows,
    SUM(IF(ast_code IS NOT NULL,n_definite_order_rows,0)) AS order_rows_with_ast_code
  FROM pairs
  GROUP BY subject_id, organism_code
),
classification AS (
  SELECT p.*,
    CASE
      WHEN n_s>0 THEN 1
      WHEN NOT has_prescription_source THEN 5
      WHEN n_definite_agents=0 AND n_possible_agents=0 THEN 4
      WHEN n_definite_agents=0 THEN 5
      WHEN n_r=n_definite_agents AND n_possible_without_definite_r=0 THEN 2
      WHEN n_r=n_definite_agents OR n_possible_s_or_uncertain_identity>0 THEN 5
      ELSE 3
    END AS category
  FROM per_patient p
)
SELECT cat AS category, COALESCE(a.reason, 'no_patients') AS primary_reason,
  COUNT(a.subject_id) AS patients,
  COUNTIF(a.n_r>0) AS patients_with_definite_r, COALESCE(SUM(a.n_r),0) AS definite_r_pairs,
  COUNTIF(a.n_i>0) AS with_definite_i, COUNTIF(a.n_conflict>0) AS with_conflicting_test,
  COUNTIF(a.n_without_ast_code>0) AS with_definite_agent_without_ast_code,
  COUNTIF(a.n_mapped_without_test_at_index>0) AS with_ast_code_but_no_test_at_index,
  COUNTIF(a.possible_s) AS with_possible_agent_with_s,
  COUNTIF(a.possible_unresolved_amp) AS with_unresolved_amp,
  COUNTIF(a.n_possible_without_definite_r>0) AS with_possible_agent_without_definite_r
FROM UNNEST([1,2,3,4,5]) AS cat
LEFT JOIN (
  SELECT c.*,
    CASE
      WHEN category=1 THEN 'at_least_one_s'
      WHEN category=2 THEN 'all_r'
      WHEN category=4 THEN 'no_active_iv_order_identified'
      WHEN category=5 AND NOT has_prescription_source THEN 'no_prescription_source'
      WHEN category=5 AND n_definite_agents=0 THEN 'possible_agents_only'
      WHEN category=5 AND n_r=n_definite_agents THEN 'all_definite_agents_r_with_another_possible_agent_without_definite_r'
      WHEN category=5 THEN 'partly_interpretable_definite_regimen_with_possible_s_or_unresolved_amp'
      WHEN n_conflict>0 THEN 'conflicting_direct_test'
      WHEN n_i>0 THEN 'i_result'
      WHEN n_without_ast_code>0 THEN 'agent_without_mapped_ast_code'
      WHEN n_mapped_without_test_at_index>0 THEN 'mapped_ast_code_but_no_test_at_index'
      ELSE 'requires_review'
    END AS reason
  FROM classification c
) a ON a.category=cat
GROUP BY cat, primary_reason
ORDER BY cat, primary_reason;

-- Source: Q08_follow_up_24h.sql
CREATE TEMP TABLE replay_Q08 AS
-- Q08. Find the first documented match between a definite active IV prescription and a direct S result in (index time, index time + 24 h].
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
  SELECT specimen_id, organism_code, isolate_number, MIN(test_update_time) AS index_time,
    ARRAY_AGG(STRUCT(test_code, sir, test_update_time)) AS results
  FROM direct_tests GROUP BY specimen_id, organism_code, isolate_number
),
in_icu AS (
  SELECT b.subject_id, b.hadm_id, z.specimen_id, z.organism_code, z.isolate_number, z.index_time,
    MAX(i.outtime) AS icu_exit_time, ANY_VALUE(z.results) AS results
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
  SELECT p.* EXCEPT(results), DATETIME_ADD(index_time, INTERVAL 24 HOUR) AS followup_horizon,
    ARRAY(
      SELECT AS STRUCT test_code,
        IF(COUNT(DISTINCT IF(test_update_time=p.index_time,sir,NULL))=1,
           MIN(IF(test_update_time=p.index_time,sir,NULL)),NULL) AS sir,
        COUNTIF(test_update_time IS NULL OR test_update_time<>p.index_time)=0 AND COUNT(DISTINCT sir)=1 AS stable
      FROM UNNEST(p.results) GROUP BY test_code
    ) AS panel
  FROM earliest_events p
  QUALIFY COUNT(*) OVER (PARTITION BY p.subject_id)=1
),
catalog AS (
  SELECT d.agent, d.ast_code, product_code,
    product_code IN UNNEST(SPLIT(d.standard_codes,' ')) AS is_standard
  FROM UNNEST([
    STRUCT('AMIKACIN' AS agent, 90014 AS ast_code, 'AMIK500' AS standard_codes, 'AMIKDBRX' AS special_codes),
    STRUCT('AMPICILLIN', 90004, 'AMP1I', ''),
    STRUCT('AMPICILLIN/SULBACTAM', 90022, 'UNAS1.5I UNAS3I', 'UNAS3GC'),
    STRUCT('AZTREONAM', CAST(NULL AS INT64), 'AZTR1000FB AZTR1000I AZTR1I AZTR1IVPB AZTR2FB AZTR2I', ''),
    STRUCT('CEFAZOLIN', 90005, 'CEFA10I CEFA1F CEFA1I CEFA2D CEFA2D100', ''),
    STRUCT('CEFEPIME', 90028, 'CEFE1/100MBP CEFE1000I CEFE1I CEFE2F CEFE2I', 'CEFE1000GC'),
    STRUCT('CEFTAROLINE', CAST(NULL AS INT64), 'CEFT600I', ''),
    STRUCT('CEFTAZIDIME', 90017, 'CEF2I CEFT1000I CEFT1V CEFT2I CEFT2IMBP', ''),
    STRUCT('CEFTAZIDIME/AVIBACTAM', CAST(NULL AS INT64), 'AVYC2.5I', ''),
    STRUCT('CEFTRIAXONE', 90018, 'CEFR1I CEFR1MB CEFR2I CEFR2IMB CEFX1F CEFX2F', ''),
    STRUCT('CIPROFLOXACIN', 90019, 'CIPR200PM CIPR400PM CIPRO400I', ''),
    STRUCT('CLINDAMYCIN', CAST(NULL AS INT64), 'CLIN600I CLIN9000I CLIN900PM', ''),
    STRUCT('DAPTOMYCIN', CAST(NULL AS INT64), 'DAPT350I DAPT500I DAPT500V', ''),
    STRUCT('DOXYCYCLINE', CAST(NULL AS INT64), 'DOXY100I', ''),
    STRUCT('ERTAPENEM', 90957, 'ERTA1I', ''),
    STRUCT('ERYTHROMYCIN', CAST(NULL AS INT64), 'ERYT500I', ''),
    STRUCT('GENTAMICIN', 90012, 'GENT100PM GENT120FD GENT60PM GENT80I', 'GENTDBRX'),
    STRUCT('LEVOFLOXACIN', 90025, 'LEVO250PM LEVO500PM LEVO750 LEVO750PM', 'LEVO750PMGC'),
    STRUCT('LINEZOLID', CAST(NULL AS INT64), 'LINE600I', ''),
    STRUCT('MEROPENEM', 90029, 'MERO1000I MERO1I MERO500I', 'MERO1000GC MERODESEN'),
    STRUCT('METRONIDAZOLE', CAST(NULL AS INT64), 'METR500PM', ''),
    STRUCT('NAFCILLIN', CAST(NULL AS INT64), 'NAFC2F', ''),
    STRUCT('PIPERACILLIN/TAZOBACTAM', 90026, 'ZOSY2.25I ZOSY3.375FB ZOSY4.5I ZOSY4FPB', ''),
    STRUCT('STREPTOMYCIN', CAST(NULL AS INT64), 'STRE1I', ''),
    STRUCT('TIGECYCLINE', CAST(NULL AS INT64), 'TIGE50I', ''),
    STRUCT('TOBRAMYCIN', 90013, 'TOBR80I', 'TOBRDBRX'),
    STRUCT('TRIMETHOPRIM/SULFAMETHOXAZOLE', 90008, 'BACT10I', ''),
    STRUCT('VANCOMYCIN', CAST(NULL AS INT64), 'VAN1250NS VANC1F VANC1I VANC1IADAPT VANC500F VANC500I VANC750F VANCO10I', 'VANCODBP')
  ]) d CROSS JOIN UNNEST(SPLIT(CONCAT(d.standard_codes,' ',d.special_codes),' ')) product_code
  WHERE product_code<>''
),
orders AS (
  SELECT c.*, a.deathtime, a.hospital_expire_flag, a.hadm_id IS NOT NULL AS has_admission_record,
    p.subject_id IS NOT NULL AS has_prescription_row, p.starttime AS order_start, p.stoptime AS order_stop,
    UPPER(TRIM(p.formulary_drug_cd)) AS product_code, UPPER(TRIM(p.route)) AS route_code,
    UPPER(TRIM(p.drug_type)) AS order_type, UPPER(TRIM(p.drug)) AS drug_name
  FROM cohort c
  LEFT JOIN `physionet-data.mimiciv_3_1_hosp.admissions` a USING(subject_id,hadm_id)
  LEFT JOIN `physionet-data.mimiciv_3_1_hosp.prescriptions` p
    ON p.subject_id=c.subject_id AND p.hadm_id=c.hadm_id
),
baseline AS (
  SELECT o.subject_id, o.organism_code, o.index_time, o.followup_horizon,
    LEAST(icu_exit_time,COALESCE(deathtime,icu_exit_time)) AS followup_end,
    IF(deathtime<=icu_exit_time,'death','icu_exit') AS followup_end_reason,
    has_admission_record AND (deathtime>=index_time OR (deathtime IS NULL AND hospital_expire_flag=0))
      AS valid_chronology,
    NOT EXISTS(SELECT 1 FROM UNNEST(o.panel) x WHERE NOT x.stable) AS stable_panel,
    o.has_prescription_row, o.order_start, o.order_stop,
    COALESCE(d.agent,IF(drug_name='AMP' AND o.product_code='AMP' AND order_type='BASE' AND route_code='IV',
                           'UNRESOLVED_AMP',NULL)) AS agent,
    COALESCE(d.is_standard AND route_code<>'PB',FALSE) AS standard,
    (SELECT x.sir FROM UNNEST(o.panel) x WHERE x.test_code=d.ast_code) AS sir
  FROM orders o LEFT JOIN catalog d
    ON o.product_code=d.product_code AND order_type='MAIN' AND route_code IN ('IV','IV BOLUS','IV DRIP','PB')
),
order_windows AS (
  SELECT b.*,
    order_start<=index_time AND index_time<order_stop AS active_at_index,
    (order_start IS NULL AND (order_stop IS NULL OR order_stop>index_time))
      OR (order_start<=index_time AND (order_stop IS NULL OR order_stop<=order_start)) AS uncertain_timing,
    GREATEST(DATETIME_ADD(index_time,INTERVAL 1 MICROSECOND), COALESCE(order_start,index_time)) AS earliest_possible_time
  FROM baseline b
),
agents AS (
  SELECT subject_id, organism_code, index_time, followup_horizon, followup_end, followup_end_reason, valid_chronology, stable_panel,
    agent, sir, LOGICAL_OR(has_prescription_row) AS has_prescription_source,
    COUNTIF(standard AND active_at_index)>0 AS definite,
    COUNTIF(agent IS NOT NULL AND (uncertain_timing OR (NOT standard AND active_at_index)))>0 AS possible,
    MIN(IF(standard AND sir='S' AND order_start>index_time AND order_start<order_stop
           AND order_start<=followup_horizon AND order_start<followup_end, order_start,NULL)) AS first_definite_pair_time,
    MIN(IF((sir='S' OR agent='UNRESOLVED_AMP')
           AND (NOT standard OR order_start IS NULL OR order_stop IS NULL OR order_stop<=order_start)
           AND earliest_possible_time<=followup_horizon AND earliest_possible_time<followup_end
           AND (order_stop IS NULL OR order_stop<=order_start OR earliest_possible_time<order_stop), earliest_possible_time,NULL)) AS first_possible_pair_time
  FROM order_windows
  GROUP BY subject_id,organism_code,index_time,followup_horizon,followup_end,followup_end_reason,valid_chronology,stable_panel,agent,sir
),
patients AS (
  SELECT subject_id,organism_code,index_time,followup_horizon,followup_end,followup_end_reason,valid_chronology,stable_panel,
    LOGICAL_OR(has_prescription_source) AS has_prescription_source, COUNTIF(definite) AS n_definite_agents,
    COUNTIF(definite AND sir='S') AS n_S, COUNTIF(definite AND sir='R') AS n_R,
    COUNTIF(NOT definite AND possible) AS n_possible_agents,
    COUNTIF(NOT definite AND possible AND COALESCE(sir,'')<>'R') AS n_possible_agents_without_definite_r,
    COUNTIF(NOT definite AND possible AND (sir='S' OR agent='UNRESOLVED_AMP')) AS n_possible_agents_with_s_or_unresolved_amp,
    MIN(first_definite_pair_time) AS t_S, MIN(first_possible_pair_time) AS possible_pair_time
  FROM agents
  GROUP BY subject_id,organism_code,index_time,followup_horizon,followup_end,followup_end_reason,valid_chronology,stable_panel
),
categories AS (
  SELECT p.*, CASE
    WHEN n_S>0 THEN 1
    WHEN NOT has_prescription_source THEN 5
    WHEN n_definite_agents=0 AND n_possible_agents=0 THEN 4
    WHEN n_definite_agents=0 THEN 5
    WHEN n_R=n_definite_agents AND n_possible_agents_without_definite_r=0 THEN 2
    WHEN n_R=n_definite_agents OR n_possible_agents_with_s_or_unresolved_amp>0 THEN 5
    ELSE 3 END AS category
  FROM patients p
),
results AS (
  SELECT c.*, CASE
    WHEN category=1 THEN 'outside_followup_analysis'
    WHEN NOT stable_panel OR NOT COALESCE(valid_chronology,FALSE) THEN 'unevaluable'
    WHEN t_S IS NOT NULL THEN 'event'
    WHEN followup_end<=followup_horizon THEN followup_end_reason
    WHEN NOT has_prescription_source OR possible_pair_time IS NOT NULL THEN 'uncertain'
    ELSE 'no_event_by_24h' END AS outcome
  FROM categories c
),
study_groups AS (
  SELECT r.*, study_group,
    IF(outcome='event',DATETIME_DIFF(t_S,index_time,MICROSECOND)/3600000000.0,NULL) AS hours
  FROM results r
  CROSS JOIN UNNEST(['TOTAL',IF(organism_code=80002,'E. coli','K. pneumoniae')]) study_group
),
summary_statistics AS (
  SELECT g.*, PERCENTILE_CONT(hours,0.5) OVER(PARTITION BY study_group) AS median_hours
  FROM study_groups g
)
SELECT study_group, COUNT(*) AS index_patients, COUNTIF(category<>1) AS eligible_patients,
  COUNTIF(category=2) AS c2, COUNTIF(category=3) AS c3,
  COUNTIF(category=4) AS c4, COUNTIF(category=5) AS c5,
  COUNTIF(outcome='event') AS first_definite_pair_with_new_order,
  COUNTIF(outcome='no_event_by_24h') AS no_documented_s_pair_through_24h,
  COUNTIF(outcome='icu_exit') AS icu_exit_without_definite_event,
  COUNTIF(outcome='death') AS death_without_definite_event,
  COUNTIF(outcome='uncertain') AS uncertain_exposure_through_24h,
  COUNTIF(outcome='unevaluable') AS unevaluable_panel_or_chronology,
  COUNTIF(NOT stable_panel) AS unstable_panel_in_full_index_cohort,
  COUNTIF(outcome IN ('event','no_event_by_24h')) AS evaluable_patients,
  COUNTIF(outcome='event' AND possible_pair_time<t_S) AS events_with_an_earlier_possible_pair,
  COUNTIF(outcome IN ('icu_exit','death') AND (NOT has_prescription_source OR possible_pair_time IS NOT NULL))
    AS interrupted_followup_with_uncertain_exposure,
  ROUND(MIN(hours),2) AS hours_min, ROUND(MAX(median_hours),2) AS hours_median, ROUND(MAX(hours),2) AS hours_max,
  COUNTIF(category<>1)-COUNTIF(outcome IN
    ('event','no_event_by_24h','icu_exit','death','uncertain','unevaluable')) AS followup_balance_difference
FROM summary_statistics GROUP BY study_group
ORDER BY IF(study_group='TOTAL',0,1), study_group;

-- Source: Q09_sensitivity_analyses.sql
CREATE TEMP TABLE replay_Q09 AS
-- Q09. Assess the robustness of the IV–S outcome at the index time using the index cohort as the reference denominator.
-- Assess specimen composition after selecting the index isolate. Scenarios 5 and 6 are hypothetical.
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
organisms AS (
  SELECT specimen_id, organism_code, organism_name FROM micro
  WHERE (organism_code IS NOT NULL OR organism_name IS NOT NULL) AND COALESCE(organism_code,-1)<>90856
    AND NOT REGEXP_CONTAINS(COALESCE(organism_name,''),
      '^(NEGATIVE|NO GROWTH|NO ORGANISMS|CANCELLED|CANCELED)($|[^A-Z])')
),
specimen_composition AS (
  SELECT specimen_id, COUNT(DISTINCT organism_code) AS n_organism_codes,
    ARRAY_AGG(DISTINCT IF(organism_code IS NULL,organism_name,NULL) IGNORE NULLS) AS organism_names_without_code
  FROM organisms GROUP BY specimen_id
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
  SELECT specimen_id, organism_code, isolate_number, MIN(test_update_time) AS index_time,
    ARRAY_AGG(STRUCT(test_code, sir, test_update_time)) AS results
  FROM direct_tests GROUP BY specimen_id, organism_code, isolate_number
),
in_icu AS (
  SELECT b.subject_id, b.hadm_id, z.specimen_id, z.organism_code, z.isolate_number, z.index_time,
    ANY_VALUE(z.results) AS results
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
  SELECT p.subject_id, p.hadm_id, p.specimen_id, p.organism_code, p.index_time,
    ARRAY(
      SELECT AS STRUCT r.test_code,
        IF(COUNT(DISTINCT r.sir)=1, MIN(r.sir), 'CONFLICT') AS sir
      FROM UNNEST(p.results) r
      WHERE r.test_update_time <= p.index_time
      GROUP BY r.test_code
    ) AS panel
  FROM earliest_events p
  QUALIFY COUNT(*) OVER (PARTITION BY p.subject_id)=1
),
catalog AS (
  SELECT d.agent, d.ast_code, product_code,
    product_code IN UNNEST(SPLIT(d.standard_codes,' ')) AS is_standard
  FROM UNNEST([
    STRUCT('AMIKACIN' AS agent, 90014 AS ast_code, 'AMIK500' AS standard_codes, 'AMIKDBRX' AS special_codes),
    STRUCT('AMPICILLIN', 90004, 'AMP1I', ''),
    STRUCT('AMPICILLIN/SULBACTAM', 90022, 'UNAS1.5I UNAS3I', 'UNAS3GC'),
    STRUCT('AZTREONAM', CAST(NULL AS INT64), 'AZTR1000FB AZTR1000I AZTR1I AZTR1IVPB AZTR2FB AZTR2I', ''),
    STRUCT('CEFAZOLIN', 90005, 'CEFA10I CEFA1F CEFA1I CEFA2D CEFA2D100', ''),
    STRUCT('CEFEPIME', 90028, 'CEFE1/100MBP CEFE1000I CEFE1I CEFE2F CEFE2I', 'CEFE1000GC'),
    STRUCT('CEFTAROLINE', CAST(NULL AS INT64), 'CEFT600I', ''),
    STRUCT('CEFTAZIDIME', 90017, 'CEF2I CEFT1000I CEFT1V CEFT2I CEFT2IMBP', ''),
    STRUCT('CEFTAZIDIME/AVIBACTAM', CAST(NULL AS INT64), 'AVYC2.5I', ''),
    STRUCT('CEFTRIAXONE', 90018, 'CEFR1I CEFR1MB CEFR2I CEFR2IMB CEFX1F CEFX2F', ''),
    STRUCT('CIPROFLOXACIN', 90019, 'CIPR200PM CIPR400PM CIPRO400I', ''),
    STRUCT('CLINDAMYCIN', CAST(NULL AS INT64), 'CLIN600I CLIN9000I CLIN900PM', ''),
    STRUCT('DAPTOMYCIN', CAST(NULL AS INT64), 'DAPT350I DAPT500I DAPT500V', ''),
    STRUCT('DOXYCYCLINE', CAST(NULL AS INT64), 'DOXY100I', ''),
    STRUCT('ERTAPENEM', 90957, 'ERTA1I', ''),
    STRUCT('ERYTHROMYCIN', CAST(NULL AS INT64), 'ERYT500I', ''),
    STRUCT('GENTAMICIN', 90012, 'GENT100PM GENT120FD GENT60PM GENT80I', 'GENTDBRX'),
    STRUCT('LEVOFLOXACIN', 90025, 'LEVO250PM LEVO500PM LEVO750 LEVO750PM', 'LEVO750PMGC'),
    STRUCT('LINEZOLID', CAST(NULL AS INT64), 'LINE600I', ''),
    STRUCT('MEROPENEM', 90029, 'MERO1000I MERO1I MERO500I', 'MERO1000GC MERODESEN'),
    STRUCT('METRONIDAZOLE', CAST(NULL AS INT64), 'METR500PM', ''),
    STRUCT('NAFCILLIN', CAST(NULL AS INT64), 'NAFC2F', ''),
    STRUCT('PIPERACILLIN/TAZOBACTAM', 90026, 'ZOSY2.25I ZOSY3.375FB ZOSY4.5I ZOSY4FPB', ''),
    STRUCT('STREPTOMYCIN', CAST(NULL AS INT64), 'STRE1I', ''),
    STRUCT('TIGECYCLINE', CAST(NULL AS INT64), 'TIGE50I', ''),
    STRUCT('TOBRAMYCIN', 90013, 'TOBR80I', 'TOBRDBRX'),
    STRUCT('TRIMETHOPRIM/SULFAMETHOXAZOLE', 90008, 'BACT10I', ''),
    STRUCT('VANCOMYCIN', CAST(NULL AS INT64), 'VAN1250NS VANC1F VANC1I VANC1IADAPT VANC500F VANC500I VANC750F VANCO10I', 'VANCODBP')
  ]) d CROSS JOIN UNNEST(SPLIT(CONCAT(d.standard_codes,' ',d.special_codes),' ')) product_code
  WHERE product_code<>''
),
prescription_rows AS (
  SELECT c.subject_id, c.organism_code, c.index_time, c.panel, p.subject_id IS NOT NULL AS has_prescription_row,
    p.starttime AS order_start, p.stoptime AS order_stop,
    UPPER(TRIM(p.formulary_drug_cd)) AS formulary_code,
    UPPER(TRIM(p.route)) AS route_code, UPPER(TRIM(p.drug_type)) AS order_type,
    UPPER(TRIM(p.drug)) AS drug_name
  FROM cohort c LEFT JOIN `physionet-data.mimiciv_3_1_hosp.prescriptions` p
    ON p.subject_id=c.subject_id AND p.hadm_id=c.hadm_id
),
order_selection AS (
  SELECT l.subject_id, l.organism_code, l.has_prescription_row, d.ast_code,
    CASE WHEN d.agent IS NOT NULL THEN d.agent
         WHEN l.drug_name='AMP' AND l.formulary_code='AMP' AND l.order_type='BASE' AND l.route_code='IV'
           THEN 'UNRESOLVED_AMP' END AS agent,
    COALESCE(d.is_standard AND l.route_code<>'PB',FALSE) AS standard,
    l.order_start<=l.index_time AND l.index_time<l.order_stop AS covers_index,
    (l.order_start IS NULL AND (l.order_stop IS NULL OR l.order_stop>l.index_time))
      OR (l.order_start<=l.index_time AND (l.order_stop IS NULL OR l.order_stop<=l.order_start)) AS could_cover_index,
    (SELECT r.sir FROM UNNEST(l.panel) r WHERE r.test_code=d.ast_code) AS sir
  FROM prescription_rows l LEFT JOIN catalog d
    ON l.formulary_code=d.product_code AND l.order_type='MAIN'
    AND l.route_code IN ('IV','IV BOLUS','IV DRIP','PB')
),
pairs AS (
  -- The row with a NULL agent retains whether the admission has any prescription records.
  SELECT subject_id, organism_code, agent, ast_code, sir, LOGICAL_OR(has_prescription_row) AS has_prescription_source,
    COUNTIF(agent IS NOT NULL AND standard AND covers_index) AS n_definite_order_rows,
    COUNTIF(agent IS NOT NULL AND (could_cover_index OR (NOT standard AND covers_index)))>0 AS possible
  FROM order_selection
  GROUP BY subject_id, organism_code, agent, ast_code, sir
),
-- Patient-level classification
per_patient AS (
  SELECT subject_id, LOGICAL_OR(has_prescription_source) AS has_prescription_source,
    COUNTIF(n_definite_order_rows>0) AS n_definite_agents,
    COUNTIF(n_definite_order_rows=0 AND possible) AS n_possible_agents,
    COUNTIF(n_definite_order_rows>0 AND sir='S') AS n_s,
    COUNTIF(n_definite_order_rows>0 AND sir='R') AS n_r,
    COUNTIF(n_definite_order_rows=0 AND possible AND sir='S')>0 AS possible_s,
    COUNTIF(n_definite_order_rows=0 AND possible AND (sir='S' OR agent='UNRESOLVED_AMP')) AS n_possible_s_or_unresolved_amp,
    COUNTIF(n_definite_order_rows=0 AND possible AND COALESCE(sir,'')<>'R') AS n_possible_without_definite_r
  FROM pairs GROUP BY subject_id
),
classification AS (
  SELECT p.*, CASE
    WHEN n_s>0 THEN 1
    WHEN NOT has_prescription_source THEN 5
    WHEN n_definite_agents=0 AND n_possible_agents=0 THEN 4
    WHEN n_definite_agents=0 THEN 5
    WHEN n_r=n_definite_agents AND n_possible_without_definite_r=0 THEN 2
    WHEN n_r=n_definite_agents OR n_possible_s_or_unresolved_amp>0 THEN 5
    ELSE 3 END AS category
  FROM per_patient p
),
assessment AS (
  SELECT c.*, CASE
    WHEN d.n_organism_codes>1 THEN 'multiple_organism_codes'
    WHEN d.n_organism_codes=1 AND NOT EXISTS (
      SELECT 1 FROM UNNEST(d.organism_names_without_code) organism_name
      WHERE organism_name<>CASE i.organism_code WHEN 80002 THEN 'ESCHERICHIA COLI'
                             WHEN 80004 THEN 'KLEBSIELLA PNEUMONIAE' END
    ) THEN 'mono'
    ELSE 'uncertain_composition' END AS specimen_type
  FROM classification c JOIN cohort i USING(subject_id)
  LEFT JOIN specimen_composition d ON d.specimen_id=i.specimen_id
),
counts_by_analysis AS (
  SELECT COUNT(*) AS n, COUNTIF(category=1) AS s,
    COUNTIF(specimen_type='mono') AS mono,
    COUNTIF(specimen_type='mono' AND category=1) AS s_mono,
    COUNTIF(specimen_type='multiple_organism_codes') AS multiple, COUNTIF(specimen_type='uncertain_composition') AS uncertain_specimens,
    COUNTIF(has_prescription_source AND n_possible_agents=0) AS source_without_additional_possible_agents,
    COUNTIF(has_prescription_source AND n_possible_agents=0 AND category=1) AS s_source_no_additional_possible_agents,
    COUNTIF(has_prescription_source AND n_possible_agents=0 AND n_definite_agents>0) AS definite_iv_no_additional_possible_agents,
    COUNTIF(has_prescription_source AND n_possible_agents=0 AND n_definite_agents>0 AND category=1) AS s_definite_iv_no_additional_possible_agents,
    COUNTIF(category=1 OR possible_s) AS s_including_possible_orders,
    COUNTIF(category IN (1,3,5)) AS extreme_upper_bound
  FROM assessment
)
SELECT r.analysis, r.with_s, r.denominator,
  ROUND(100*SAFE_DIVIDE(r.with_s,r.denominator),1) AS percent,
  ROUND(100*(SAFE_DIVIDE(r.with_s,r.denominator)-SAFE_DIVIDE(a.s,a.n)),1) AS difference_vs_primary_pp,
  IF(r.sort_order=2,a.multiple,NULL) AS excluded_specimens_with_multiple_organism_codes,
  IF(r.sort_order=2,a.uncertain_specimens,NULL) AS excluded_specimens_with_uncertain_composition
FROM counts_by_analysis a CROSS JOIN UNNEST([
  STRUCT(1 AS sort_order,'primary_lower_bound' AS analysis,a.s AS with_s,a.n AS denominator),
  STRUCT(2,'monomicrobial_specimens_only',a.s_mono,a.mono),
  STRUCT(3,'prescription_source_without_additional_possible_agents',a.s_source_no_additional_possible_agents,a.source_without_additional_possible_agents),
  STRUCT(4,'definite_iv_without_additional_possible_agents',a.s_definite_iv_no_additional_possible_agents,a.definite_iv_no_additional_possible_agents),
  STRUCT(5,'possible_orders_with_direct_s',a.s_including_possible_orders,a.n),
  STRUCT(6,'extreme_scenario_all_c3_and_c5_positive',a.extreme_upper_bound,a.n)
]) r ORDER BY r.sort_order;

WITH observations AS (
  SELECT 'Q06' AS query_id, s.study_group AS row_key, m.*
  FROM _SESSION.replay_Q06 s CROSS JOIN UNNEST([
      STRUCT('index_patients' AS metric, CAST(s.index_patients AS NUMERIC) AS observed_value),
      STRUCT('distinct_patients' AS metric, CAST(s.distinct_patients AS NUMERIC) AS observed_value),
      STRUCT('c1_at_least_one_s' AS metric, CAST(s.c1_at_least_one_s AS NUMERIC) AS observed_value),
      STRUCT('c2_all_r' AS metric, CAST(s.c2_all_r AS NUMERIC) AS observed_value),
      STRUCT('c3_iv_with_i_conflict_or_missing_test' AS metric, CAST(s.c3_iv_with_i_conflict_or_missing_test AS NUMERIC) AS observed_value),
      STRUCT('c4_no_iv_order_identified' AS metric, CAST(s.c4_no_iv_order_identified AS NUMERIC) AS observed_value),
      STRUCT('c5_uncertain_exposure' AS metric, CAST(s.c5_uncertain_exposure AS NUMERIC) AS observed_value),
      STRUCT('patients_with_definite_iv' AS metric, CAST(s.patients_with_definite_iv AS NUMERIC) AS observed_value),
      STRUCT('patients_with_possible_iv_only' AS metric, CAST(s.patients_with_possible_iv_only AS NUMERIC) AS observed_value),
      STRUCT('patients_without_prescription_source' AS metric, CAST(s.patients_without_prescription_source AS NUMERIC) AS observed_value),
      STRUCT('patients_with_definite_and_additional_possible_agent' AS metric, CAST(s.patients_with_definite_and_additional_possible_agent AS NUMERIC) AS observed_value),
      STRUCT('patients_with_at_least_two_definite_agents' AS metric, CAST(s.patients_with_at_least_two_definite_agents AS NUMERIC) AS observed_value),
      STRUCT('definite_pairs' AS metric, CAST(s.definite_pairs AS NUMERIC) AS observed_value),
      STRUCT('pairs_s' AS metric, CAST(s.pairs_s AS NUMERIC) AS observed_value),
      STRUCT('pairs_i' AS metric, CAST(s.pairs_i AS NUMERIC) AS observed_value),
      STRUCT('pairs_r' AS metric, CAST(s.pairs_r AS NUMERIC) AS observed_value),
      STRUCT('conflicting_pairs' AS metric, CAST(s.conflicting_pairs AS NUMERIC) AS observed_value),
      STRUCT('pairs_without_ast_code' AS metric, CAST(s.pairs_without_ast_code AS NUMERIC) AS observed_value),
      STRUCT('pairs_with_ast_code_but_no_test_at_index' AS metric, CAST(s.pairs_with_ast_code_but_no_test_at_index AS NUMERIC) AS observed_value),
      STRUCT('pairs_with_overlapping_orders' AS metric, CAST(s.pairs_with_overlapping_orders AS NUMERIC) AS observed_value),
      STRUCT('standard_iv_order_rows' AS metric, CAST(s.standard_iv_order_rows AS NUMERIC) AS observed_value),
      STRUCT('definite_order_rows_at_index' AS metric, CAST(s.definite_order_rows_at_index AS NUMERIC) AS observed_value),
      STRUCT('definite_order_rows_with_ast_code' AS metric, CAST(s.definite_order_rows_with_ast_code AS NUMERIC) AS observed_value),
      STRUCT('n_interpretable' AS metric, CAST(s.n_interpretable AS NUMERIC) AS observed_value),
      STRUCT('interpretability_denominator' AS metric, CAST(s.interpretability_denominator AS NUMERIC) AS observed_value),
      STRUCT('interpretability_pct' AS metric, CAST(s.interpretability_pct AS NUMERIC) AS observed_value),
      STRUCT('category_balance_difference' AS metric, CAST(s.category_balance_difference AS NUMERIC) AS observed_value),
      STRUCT('pair_balance_difference' AS metric, CAST(s.pair_balance_difference AS NUMERIC) AS observed_value)
  ]) m
  UNION ALL
  SELECT 'Q07' AS query_id, CONCAT(CAST(s.category AS STRING), ' / ', s.primary_reason) AS row_key, m.*
  FROM _SESSION.replay_Q07 s CROSS JOIN UNNEST([
      STRUCT('patients' AS metric, CAST(s.patients AS NUMERIC) AS observed_value),
      STRUCT('patients_with_definite_r' AS metric, CAST(s.patients_with_definite_r AS NUMERIC) AS observed_value),
      STRUCT('definite_r_pairs' AS metric, CAST(s.definite_r_pairs AS NUMERIC) AS observed_value),
      STRUCT('with_definite_i' AS metric, CAST(s.with_definite_i AS NUMERIC) AS observed_value),
      STRUCT('with_conflicting_test' AS metric, CAST(s.with_conflicting_test AS NUMERIC) AS observed_value),
      STRUCT('with_definite_agent_without_ast_code' AS metric, CAST(s.with_definite_agent_without_ast_code AS NUMERIC) AS observed_value),
      STRUCT('with_ast_code_but_no_test_at_index' AS metric, CAST(s.with_ast_code_but_no_test_at_index AS NUMERIC) AS observed_value),
      STRUCT('with_possible_agent_with_s' AS metric, CAST(s.with_possible_agent_with_s AS NUMERIC) AS observed_value),
      STRUCT('with_unresolved_amp' AS metric, CAST(s.with_unresolved_amp AS NUMERIC) AS observed_value),
      STRUCT('with_possible_agent_without_definite_r' AS metric, CAST(s.with_possible_agent_without_definite_r AS NUMERIC) AS observed_value)
  ]) m
  UNION ALL
  SELECT 'Q08' AS query_id, s.study_group AS row_key, m.*
  FROM _SESSION.replay_Q08 s CROSS JOIN UNNEST([
      STRUCT('index_patients' AS metric, CAST(s.index_patients AS NUMERIC) AS observed_value),
      STRUCT('eligible_patients' AS metric, CAST(s.eligible_patients AS NUMERIC) AS observed_value),
      STRUCT('c2' AS metric, CAST(s.c2 AS NUMERIC) AS observed_value),
      STRUCT('c3' AS metric, CAST(s.c3 AS NUMERIC) AS observed_value),
      STRUCT('c4' AS metric, CAST(s.c4 AS NUMERIC) AS observed_value),
      STRUCT('c5' AS metric, CAST(s.c5 AS NUMERIC) AS observed_value),
      STRUCT('first_definite_pair_with_new_order' AS metric, CAST(s.first_definite_pair_with_new_order AS NUMERIC) AS observed_value),
      STRUCT('no_documented_s_pair_through_24h' AS metric, CAST(s.no_documented_s_pair_through_24h AS NUMERIC) AS observed_value),
      STRUCT('icu_exit_without_definite_event' AS metric, CAST(s.icu_exit_without_definite_event AS NUMERIC) AS observed_value),
      STRUCT('death_without_definite_event' AS metric, CAST(s.death_without_definite_event AS NUMERIC) AS observed_value),
      STRUCT('uncertain_exposure_through_24h' AS metric, CAST(s.uncertain_exposure_through_24h AS NUMERIC) AS observed_value),
      STRUCT('unevaluable_panel_or_chronology' AS metric, CAST(s.unevaluable_panel_or_chronology AS NUMERIC) AS observed_value),
      STRUCT('unstable_panel_in_full_index_cohort' AS metric, CAST(s.unstable_panel_in_full_index_cohort AS NUMERIC) AS observed_value),
      STRUCT('evaluable_patients' AS metric, CAST(s.evaluable_patients AS NUMERIC) AS observed_value),
      STRUCT('events_with_an_earlier_possible_pair' AS metric, CAST(s.events_with_an_earlier_possible_pair AS NUMERIC) AS observed_value),
      STRUCT('interrupted_followup_with_uncertain_exposure' AS metric, CAST(s.interrupted_followup_with_uncertain_exposure AS NUMERIC) AS observed_value),
      STRUCT('hours_min' AS metric, CAST(s.hours_min AS NUMERIC) AS observed_value),
      STRUCT('hours_median' AS metric, CAST(s.hours_median AS NUMERIC) AS observed_value),
      STRUCT('hours_max' AS metric, CAST(s.hours_max AS NUMERIC) AS observed_value),
      STRUCT('followup_balance_difference' AS metric, CAST(s.followup_balance_difference AS NUMERIC) AS observed_value)
  ]) m
  UNION ALL
  SELECT 'Q09' AS query_id, s.analysis AS row_key, m.*
  FROM _SESSION.replay_Q09 s CROSS JOIN UNNEST([
      STRUCT('with_s' AS metric, CAST(s.with_s AS NUMERIC) AS observed_value),
      STRUCT('denominator' AS metric, CAST(s.denominator AS NUMERIC) AS observed_value),
      STRUCT('percent' AS metric, CAST(s.percent AS NUMERIC) AS observed_value),
      STRUCT('difference_vs_primary_pp' AS metric, CAST(s.difference_vs_primary_pp AS NUMERIC) AS observed_value),
      STRUCT('excluded_specimens_with_multiple_organism_codes' AS metric, CAST(s.excluded_specimens_with_multiple_organism_codes AS NUMERIC) AS observed_value),
      STRUCT('excluded_specimens_with_uncertain_composition' AS metric, CAST(s.excluded_specimens_with_uncertain_composition AS NUMERIC) AS observed_value)
  ]) m
),
reference_values AS (
  SELECT 'Q06' AS query_id, r.row_key, label AS metric,
    r.vals[OFFSET(pos)] AS expected_value
  FROM UNNEST([
      STRUCT('TOTAL' AS row_key, [NUMERIC '162', NUMERIC '162', NUMERIC '140', NUMERIC '0', NUMERIC '7', NUMERIC '4', NUMERIC '11', NUMERIC '150', NUMERIC '7', NUMERIC '1', NUMERIC '77', NUMERIC '79', NUMERIC '254', NUMERIC '151', NUMERIC '1', NUMERIC '2', NUMERIC '0', NUMERIC '98', NUMERIC '2', NUMERIC '12', NUMERIC '3163', NUMERIC '268', NUMERIC '162', NUMERIC '140', NUMERIC '158', NUMERIC '88.6', NUMERIC '0', NUMERIC '0'] AS vals),
      STRUCT('E. coli' AS row_key, [NUMERIC '106', NUMERIC '106', NUMERIC '94', NUMERIC '0', NUMERIC '4', NUMERIC '3', NUMERIC '5', NUMERIC '100', NUMERIC '3', NUMERIC '0', NUMERIC '53', NUMERIC '56', NUMERIC '174', NUMERIC '103', NUMERIC '1', NUMERIC '2', NUMERIC '0', NUMERIC '67', NUMERIC '1', NUMERIC '10', NUMERIC '2045', NUMERIC '186', NUMERIC '112', NUMERIC '94', NUMERIC '103', NUMERIC '91.3', NUMERIC '0', NUMERIC '0'] AS vals),
      STRUCT('K. pneumoniae' AS row_key, [NUMERIC '56', NUMERIC '56', NUMERIC '46', NUMERIC '0', NUMERIC '3', NUMERIC '1', NUMERIC '6', NUMERIC '50', NUMERIC '4', NUMERIC '1', NUMERIC '24', NUMERIC '23', NUMERIC '80', NUMERIC '48', NUMERIC '0', NUMERIC '0', NUMERIC '0', NUMERIC '31', NUMERIC '1', NUMERIC '2', NUMERIC '1118', NUMERIC '82', NUMERIC '50', NUMERIC '46', NUMERIC '55', NUMERIC '83.6', NUMERIC '0', NUMERIC '0'] AS vals)
  ]) r CROSS JOIN UNNEST(['index_patients', 'distinct_patients', 'c1_at_least_one_s', 'c2_all_r', 'c3_iv_with_i_conflict_or_missing_test', 'c4_no_iv_order_identified', 'c5_uncertain_exposure', 'patients_with_definite_iv', 'patients_with_possible_iv_only', 'patients_without_prescription_source', 'patients_with_definite_and_additional_possible_agent', 'patients_with_at_least_two_definite_agents', 'definite_pairs', 'pairs_s', 'pairs_i', 'pairs_r', 'conflicting_pairs', 'pairs_without_ast_code', 'pairs_with_ast_code_but_no_test_at_index', 'pairs_with_overlapping_orders', 'standard_iv_order_rows', 'definite_order_rows_at_index', 'definite_order_rows_with_ast_code', 'n_interpretable', 'interpretability_denominator', 'interpretability_pct', 'category_balance_difference', 'pair_balance_difference']) AS label WITH OFFSET AS pos
  UNION ALL
  SELECT 'Q07' AS query_id, r.row_key, label AS metric,
    r.vals[OFFSET(pos)] AS expected_value
  FROM UNNEST([
      STRUCT('1 / at_least_one_s' AS row_key, [NUMERIC '140', NUMERIC '1', NUMERIC '1', NUMERIC '1', NUMERIC '0', NUMERIC '70', NUMERIC '1', NUMERIC '34', NUMERIC '1', NUMERIC '63'] AS vals),
      STRUCT('2 / no_patients' AS row_key, [NUMERIC '0', NUMERIC '0', NUMERIC '0', NUMERIC '0', NUMERIC '0', NUMERIC '0', NUMERIC '0', NUMERIC '0', NUMERIC '0', NUMERIC '0'] AS vals),
      STRUCT('3 / mapped_ast_code_but_no_test_at_index' AS row_key, [NUMERIC '1', NUMERIC '0', NUMERIC '0', NUMERIC '0', NUMERIC '0', NUMERIC '0', NUMERIC '1', NUMERIC '0', NUMERIC '0', NUMERIC '0'] AS vals),
      STRUCT('3 / agent_without_mapped_ast_code' AS row_key, [NUMERIC '6', NUMERIC '1', NUMERIC '1', NUMERIC '0', NUMERIC '0', NUMERIC '6', NUMERIC '0', NUMERIC '0', NUMERIC '0', NUMERIC '2'] AS vals),
      STRUCT('4 / no_active_iv_order_identified' AS row_key, [NUMERIC '4', NUMERIC '0', NUMERIC '0', NUMERIC '0', NUMERIC '0', NUMERIC '0', NUMERIC '0', NUMERIC '0', NUMERIC '0', NUMERIC '0'] AS vals),
      STRUCT('5 / no_prescription_source' AS row_key, [NUMERIC '1', NUMERIC '0', NUMERIC '0', NUMERIC '0', NUMERIC '0', NUMERIC '0', NUMERIC '0', NUMERIC '0', NUMERIC '0', NUMERIC '0'] AS vals),
      STRUCT('5 / possible_agents_only' AS row_key, [NUMERIC '7', NUMERIC '0', NUMERIC '0', NUMERIC '0', NUMERIC '0', NUMERIC '0', NUMERIC '0', NUMERIC '4', NUMERIC '0', NUMERIC '7'] AS vals),
      STRUCT('5 / partly_interpretable_definite_regimen_with_possible_s_or_unresolved_amp' AS row_key, [NUMERIC '3', NUMERIC '0', NUMERIC '0', NUMERIC '0', NUMERIC '0', NUMERIC '3', NUMERIC '0', NUMERIC '3', NUMERIC '0', NUMERIC '3'] AS vals)
  ]) r CROSS JOIN UNNEST(['patients', 'patients_with_definite_r', 'definite_r_pairs', 'with_definite_i', 'with_conflicting_test', 'with_definite_agent_without_ast_code', 'with_ast_code_but_no_test_at_index', 'with_possible_agent_with_s', 'with_unresolved_amp', 'with_possible_agent_without_definite_r']) AS label WITH OFFSET AS pos
  UNION ALL
  SELECT 'Q08' AS query_id, r.row_key, label AS metric,
    r.vals[OFFSET(pos)] AS expected_value
  FROM UNNEST([
      STRUCT('TOTAL' AS row_key, [NUMERIC '162', NUMERIC '22', NUMERIC '0', NUMERIC '7', NUMERIC '4', NUMERIC '11', NUMERIC '14', NUMERIC '3', NUMERIC '1', NUMERIC '2', NUMERIC '2', NUMERIC '0', NUMERIC '0', NUMERIC '17', NUMERIC '7', NUMERIC '0', NUMERIC '0.13', NUMERIC '5.82', NUMERIC '22.2', NUMERIC '0'] AS vals),
      STRUCT('E. coli' AS row_key, [NUMERIC '106', NUMERIC '12', NUMERIC '0', NUMERIC '4', NUMERIC '3', NUMERIC '5', NUMERIC '8', NUMERIC '0', NUMERIC '1', NUMERIC '2', NUMERIC '1', NUMERIC '0', NUMERIC '0', NUMERIC '8', NUMERIC '3', NUMERIC '0', NUMERIC '0.13', NUMERIC '4.3', NUMERIC '11.55', NUMERIC '0'] AS vals),
      STRUCT('K. pneumoniae' AS row_key, [NUMERIC '56', NUMERIC '10', NUMERIC '0', NUMERIC '3', NUMERIC '1', NUMERIC '6', NUMERIC '6', NUMERIC '3', NUMERIC '0', NUMERIC '0', NUMERIC '1', NUMERIC '0', NUMERIC '0', NUMERIC '9', NUMERIC '4', NUMERIC '0', NUMERIC '2.37', NUMERIC '12.87', NUMERIC '22.2', NUMERIC '0'] AS vals)
  ]) r CROSS JOIN UNNEST(['index_patients', 'eligible_patients', 'c2', 'c3', 'c4', 'c5', 'first_definite_pair_with_new_order', 'no_documented_s_pair_through_24h', 'icu_exit_without_definite_event', 'death_without_definite_event', 'uncertain_exposure_through_24h', 'unevaluable_panel_or_chronology', 'unstable_panel_in_full_index_cohort', 'evaluable_patients', 'events_with_an_earlier_possible_pair', 'interrupted_followup_with_uncertain_exposure', 'hours_min', 'hours_median', 'hours_max', 'followup_balance_difference']) AS label WITH OFFSET AS pos
  UNION ALL
  SELECT 'Q09' AS query_id, r.row_key, label AS metric,
    r.vals[OFFSET(pos)] AS expected_value
  FROM UNNEST([
      STRUCT('primary_lower_bound' AS row_key, [NUMERIC '140', NUMERIC '162', NUMERIC '86.4', NUMERIC '0.0', NULL, NULL] AS vals),
      STRUCT('monomicrobial_specimens_only' AS row_key, [NUMERIC '125', NUMERIC '145', NUMERIC '86.2', NUMERIC '-0.2', NUMERIC '17', NUMERIC '0'] AS vals),
      STRUCT('prescription_source_without_additional_possible_agents' AS row_key, [NUMERIC '68', NUMERIC '77', NUMERIC '88.3', NUMERIC '1.9', NULL, NULL] AS vals),
      STRUCT('definite_iv_without_additional_possible_agents' AS row_key, [NUMERIC '68', NUMERIC '73', NUMERIC '93.2', NUMERIC '6.7', NULL, NULL] AS vals),
      STRUCT('possible_orders_with_direct_s' AS row_key, [NUMERIC '147', NUMERIC '162', NUMERIC '90.7', NUMERIC '4.3', NULL, NULL] AS vals),
      STRUCT('extreme_scenario_all_c3_and_c5_positive' AS row_key, [NUMERIC '158', NUMERIC '162', NUMERIC '97.5', NUMERIC '11.1', NULL, NULL] AS vals)
  ]) r CROSS JOIN UNNEST(['with_s', 'denominator', 'percent', 'difference_vs_primary_pp', 'excluded_specimens_with_multiple_organism_codes', 'excluded_specimens_with_uncertain_composition']) AS label WITH OFFSET AS pos
),
counts AS (
  SELECT query_id, row_key, metric, COUNT(*) AS observed_rows,
    IF(COUNT(*) = 1, MIN(observed_value), NULL) AS observed_value
  FROM observations GROUP BY query_id, row_key, metric
)
SELECT query_id, row_key, metric, o.observed_value, e.expected_value,
  IFNULL(o.observed_rows, 0) AS observed_rows,
  IFNULL(o.observed_rows, 0) = 1 AND e.query_id IS NOT NULL
    AND (o.observed_value IS NOT DISTINCT FROM e.expected_value) AS passed
FROM counts o FULL JOIN reference_values e USING(query_id, row_key, metric)
ORDER BY passed, query_id, row_key, metric;
