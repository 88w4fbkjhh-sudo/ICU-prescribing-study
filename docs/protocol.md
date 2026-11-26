# Study protocol for the IV prescription and blood culture susceptibility audit

Methods as implemented on 25 November 2026 · MIMIC-IV v3.1

This retrospective descriptive study asks what proportion of adults in intensive care had an active IV antibacterial prescription for a drug to which their blood isolate had a documented susceptible (S) result at the earliest eligible laboratory update recorded for that isolate. Each patient contributes once. The analysis uses the hospital microbiology, prescription and patient records, ICU stays, and, for follow-up, hospital admissions.

## Cohort and index time

1. Select standard blood cultures (`spec_itemid = 70012`) with a specimen identifier and one distinct recorded patient, admission and charted specimen time (`charttime`, used as a proxy for collection). Identify *Escherichia coli* (80002) and *Klebsiella pneumoniae* (80004) by concordant organism code and name. An isolate is keyed by specimen, organism code and a recorded isolate number.
2. Retain direct susceptibility tests with a matching laboratory code and name and an S, I or R interpretation. For each isolate, define `index_time` as the earliest valid `storetime` across its eligible test rows in the admission. A valid update occurs at or after collection. Each row carries its last recorded update, so earlier communication to the clinical team cannot be timed from this field.
3. Require `index_time` to fall in exactly one adult ICU stay in the same admission, from ICU entry inclusive to discharge exclusive, with a recorded discharge time. Age at ICU entry is `anchor_age + year(intime) − anchor_year` and must be at least 18. Collection may precede ICU entry. Select the earliest eligible event per patient. A tie between target isolates at that time excludes the patient. Subsequent specimen restrictions retain this original index selection. [Cohort and timing query](../analysis/sql/Q03b_ICU_index_cohort.sql)

## Prescription and susceptibility matching

Search the whole index admission, including orders starting before ICU entry. A definite prescription requires a standard formulary entry, a `MAIN` row, an accepted route (`IV`, `IV BOLUS` or `IV DRIP`), and `starttime ≤ index_time < stoptime`. The interval describes the prescribed schedule. Order-entry time, time first seen by a physician and administered doses were not measured. Collapse overlapping orders for the same drug. For each drug, accept only a direct test of that exact agent or combination on the index isolate, recorded by `index_time`. Concordant duplicate results count once. Conflicting interpretations, absent tests and drugs without a corresponding test code remain distinct in the audit. [IV formulary](../analysis/dictionaries/iv_formulary.csv) · [Direct test catalogue](../analysis/dictionaries/ast_tests.csv)

Q05 flags a prescription as possibly active when a missing time or a nonpositive interval permits overlap under its explicit rules. A PB route, special protocol, dosing delegation or unresolved AMP entry can also contribute possible exposure. A possible order for a drug already classified as definite adds no second drug. Admissions with no prescription rows retain an unknown exposure status. [Prescription rules](../analysis/sql/Q05_IV_regimen_at_index.sql)

## Patient outcomes at the index time

| Category | Assignment |
|---|---|
| C1 | At least one definitely prescribed drug has a direct S result. This finding takes priority. |
| C2 | At least one drug is definitely prescribed. Every definite drug and every additional possibly active drug has a direct R result. |
| C3 | A definite prescription exists. An I result, conflicting interpretations, or missing susceptibility evidence leaves the regimen incompletely assessed. Resolving possible additional prescriptions would keep the classification in C3. |
| C4 | Prescription records exist for the admission, with no definite or possibly active IV antibacterial identified at the index time. |
| C5 | The prescription source is absent, only possible prescriptions are present, or uncertainty about an additional drug could change the classification. An unresolved AMP identity is treated conservatively. |

The primary estimate is C1 divided by all index patients. A secondary descriptive estimate divides C1 by patients with at least one definite active IV order. Report counts, proportions and two-sided Wilson 95% confidence intervals overall and by species. The working feasibility criteria were approximately 100 or more index patients and at least 70% interpretability, defined as (C1 + C2) / (N − C4). The latter denominator retains C5. These thresholds guided the decision to continue the audit. [Classification](../analysis/sql/Q06_IV_prescription_susceptibility_matching.sql) · [Uncertainty audit](../analysis/sql/Q07_uncertainty_audit.sql)

## Follow-up, robustness and verification

- **Q08, exploratory follow-up.** Among patients outside C1, identify the earliest definite IV–S pair after `index_time` through 24 hours inclusive, strictly before ICU discharge or hospital death. Q08 verifies that all retained direct susceptibility observations are valid, their stored updates fall at the index time, and repeated observations for the same drug agree. In this cohort all panels met that rule, so an observed event is the start of a qualifying order for a drug already documented as S. Report events, complete event-free observation, discharge, death, uncertain exposure and unevaluable chronology or panel. Summarise time to event among patients with events. [Follow-up query](../analysis/sql/Q08_follow_up_24h.sql)
- **Q09, sensitivity analyses.** Repeat the primary estimate for index specimens with one documented organism code and no conflicting uncoded organism name. Include organism records without susceptibility tests when determining specimen composition. Repeat for admissions with prescription records and no additional possibly active drugs, then further restrict to those with a definite IV order. At the original denominator, show separately the effect of treating possible prescriptions with direct S as active and the extreme assumption that all C3 and C5 cases are positive. Compare each estimate with the primary proportion in percentage points. [Robustness query](../analysis/sql/Q09_sensitivity_analyses.sql)
- **Q10, independent extraction.** Rebuild the primary endpoint and the single-organism subgroup from source tables, check for duplicate patients, and compare aggregate counts with the reference values. The package also provides a fictional test of time boundaries, isolate identity and conflicting results. [Independent query](../analysis/sql/Q10_independent_reproduction.sql) · [Observed controls](../results/Q10_observed.csv) · [Synthetic test](../validation/test_q10.py)

The endpoint describes a recorded prescription and in vitro susceptibility. Actual administration, dose adequacy, the reason for a change, clinical response and coverage of other organisms in a mixed specimen require additional evidence. The formulary mapping was audited in these admissions and is specific to this source release and cohort. [Study findings](study_brief.md)

[Data access and recommended citations](../README.md#data-access-and-citations)

## Post-analysis verification and exclusion sensitivity, 26 November 2026

The 25 November working-plan copy retained before the Q06 results were reported records the target of approximately 100 index patients and the 70% interpretability criterion. Q05 had already established the index cohort size. This documents the order in which the results were reported. The exact time of the first Q06 BigQuery job has not been verified.

For v1.0 the author reran Q06–Q09 on MIMIC-IV v3.1 in his authorised BigQuery project. All 260 aggregate comparison keys occurred once and matched the frozen reference. Independent clinical adjudication and external replication remain separate questions.

The v1.1 replay CSV uses English identifiers for the same rows and metrics. All 260 comparisons were checked against the original export, including numerical values and missing entries. The figures read the English Q06 and Q09 aggregate tables derived from this replay and compare the relevant counts with Q10. On 26 November 2026 the author reran the v1.2 English Q06-Q09 replay and the separate Q10 query on MIMIC-IV v3.1 in BigQuery. All 260 replay comparisons matched, and all three Q10 output rows agreed with the archived table in every field. [English replay results](../results/Q06_Q09_replay_observed.csv) · [Reproduction instructions](../README.md#reproduce-the-cohort-from-source-data)

Eleven patients had multiple target isolates at their earliest eligible time. Extending the denominator from 162 to 173 and assigning all eleven a negative outcome gives 140/173 (80.9%). Assigning all eleven a positive outcome gives 151/173 (87.3%). These are extreme assignments in a post-analysis sensitivity exercise. The Wilson confidence interval for the observed result in the 162 patients with a unique index isolate remains 80.3–90.9%. An observed endpoint for patients with tied isolates would require a rule specifying which isolates must have a match.
