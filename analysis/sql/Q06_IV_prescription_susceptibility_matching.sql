#standardSQL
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
