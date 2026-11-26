# IV prescriptions at the blood culture susceptibility update in intensive care

For an adult in intensive care with an *Escherichia coli* or *Klebsiella pneumoniae* blood isolate, can the available record identify an active IV prescription for at least one drug with a direct susceptible (S) result for that isolate?

At the earliest eligible laboratory update recorded for each isolate, 140 of 162 patients (86.4%, 95% CI 80.3–90.9%) had an active IV prescription for a drug to which their index isolate tested susceptible. A direct S, I or R result was available for 154 of the 254 definite patient–drug pairs (60.6%). One matching S result was sufficient for a patient to meet the endpoint. Assessment of administration would require medication administration records.

## Development and review

The [case study](docs/analysis_case_study.md) follows the clinical question through cohort design, independent review, seven completed recommendations, regression tests and final source-data revalidation. The [PDF edition](docs/analysis_case_study.pdf) is formatted for reading offline. The [original release](history/README.md) and [dated BigQuery evidence](validation/revalidation/README.md) are available for comparison.

## Read the study

| Document | Contents |
|---|---|
| [One-page study brief (PDF)](docs/study_brief.pdf) · [Text version](docs/study_brief.md) | Clinical question, main result, 24-hour follow-up and limitations. |
| [Study protocol](docs/protocol.md) | Cohort, reference time and classification rules used in the analysis. |
| [Primary figure (PDF)](results/primary_estimate.pdf) | Patient counts and Wilson 95% confidence intervals. |
| [Sensitivity analyses (PDF)](results/sensitivity_analyses.pdf) | Estimates in observed subgroups and under two reclassification assumptions. |
| [Q06–Q09 replay output (CSV)](results/Q06_Q09_replay_observed.csv) | Observed and expected values for the 260 aggregate comparisons, with English identifiers. |
| [Q10 output (CSV)](results/Q10_observed.csv) | Observed counts and controls overall and by species. |

## Two clinical decisions I made

*Mihai Simionescu, intensive care physician*

**Choosing the question.** I wanted to build a reproducible ICU study around a task that a future antibiotic copilot would need to perform. Could it show the physician which IV drugs were prescribed when a blood isolate’s susceptibility results were recorded? I ran several exploratory queries in MIMIC-IV. In a pilot covering eight antibiotics, 71 ICU stays had at least one direct vancomycin R result in the records retained for the pilot. In only two stays had a direct R been documented by 48 hours after the first recorded IV vancomycin prescription start in that stay. I therefore chose the laboratory update as the reference time and examined the IV regimen for two predefined species. I made that choice before knowing how many patients would qualify or how often we would find a matching susceptible result. [48-hour pilot query](analysis/sql/pilot/antibiotic_feasibility_48h.sql)

**Correcting a case that passed its software checks.** In an AI-generated teaching case, the same *K. pneumoniae* isolate was reported resistant to drug B at 11:00 and susceptible to B at 16:00. The case gave no explanation for the changed report. I flagged the inconsistency and asked for a clinically coherent example. In the revised case, the 11:00 panel shows resistance to B and susceptibility to A. An oral prescription for A is active at 11:00. An IV order for A begins at 14:00. The reader can now trace the first qualifying IV prescription to a change in the orders using the same laboratory evidence at both times. [Fictional case ISO-02](demo/README.md)

## How the cohort was selected

```mermaid
flowchart TD
    A["679 target-species isolates with direct susceptibility results in eligible admissions"] --> B["482 isolates with the reference time outside the ICU"]
    A --> C["197 isolates with the reference time in the ICU"]
    C --> D["173 distinct patients across 176 ICU stays"]
    D --> E["11 patients with multiple isolates at their first eligible time"]
    D --> F["162 patients with a unique index isolate"]
```

Eleven patients had multiple eligible isolates tied at their first update. A post-analysis calculation shows how much their exclusion could affect the estimate. If none of the 11 had a qualifying pair, the result would be 140/173 (80.9%). If all 11 had one, it would be 151/173 (87.3%). The Wilson interval above describes sampling uncertainty among the 162 patients with a unique index isolate.

## Run the fictional example

From the unpacked project directory, run `python demo/demo.py` with Python 3.8 or newer. The example displays three fictional cases with the isolate, prescription intervals and direct laboratory results. It checks how the classification changes when a drug with a documented S result is first prescribed orally and later prescribed IV. It also covers concurrent IV drugs with different test results and an order with an uncertain stop time. The demo runs offline using Python's standard library. See [the case descriptions](demo/README.md).

The [three-row BigQuery example](demo/prescription_boundary.sql) isolates one rule used in the study. At 11:00, order A ends, order B begins and order C has yet to start. The query compares the study definition with one that includes the stop time. It runs using inline fictional values.

## Findings from the authorised MIMIC-IV v3.1 analysis

The cohort contains 162 patients with one unambiguous earliest eligible isolate in an adult ICU stay. The index time is the earliest valid `storetime` among the isolate's eligible direct susceptibility rows. Each timestamp records that row's last known update. Earlier interim reports and the time a clinician saw the result may be unavailable. For each prescription, the start time is included and the stop time is excluded. A result contributes only if it was documented for the exact drug and isolate by the index time. Each patient can contribute several drugs and one primary outcome.

- 140/162 patients had an active IV prescription for at least one drug with a matching S result (86.4%, Wilson 95% CI 80.3–90.9%). Among the 150 with a definite active IV prescription, 140 qualified (93.3%).
- Five mutually exclusive groups contained 140 patients with at least one definite S pair, 0 with documented R to every active drug, 7 with incomplete microbiological information on their definite regimen, 4 with no active IV order identified in an available source and 11 with uncertain exposure. Excluding the four patients with an available source and no identified IV order gave an interpretability denominator of 158. Of these, 140 (88.6%) met C1 or C2, above the 70% working threshold recorded before the Q06 results were reported.
- Restricting the index sample to one documented organism code yielded 125/145 (86.2%). Of the 17 excluded patients, 15 had a definite S pair. Among patients with a definite active IV prescription, excluding 77 with an additional possibly active drug gave 68/73 (93.2%), compared with 140/150 (93.3%) before that restriction.
- In a secondary analysis of 22 patients without a definite S pair at the index time, 14 had a new qualifying IV prescription interval begin during observable ICU follow-up within 24 hours. Three completed observation without a documented pair, one left the ICU, two died and two had uncertain exposure. Among those 14, the median interval from the laboratory reference time to the qualifying prescription start was 5.82 hours. Seven had an earlier possible match.

Prescription start and stop times describe the scheduled regimen. This analysis cannot establish when the order was entered or seen, when a dose was administered, whether dosing was adequate, or why treatment changed. Some drugs lack a matching test in the frozen catalogue. The drug dictionary was audited on these index admissions. Changing the source release, organism population or formulary requires a new mapping audit.

## Check the results locally

The offline checks require Python 3.11 or newer with SQLite 3.39 or newer in its standard `sqlite3` module. From the project directory, run the suite with:

```sh
python validation/run_checks.py
```

The suite checks the generated SQL, tests prescription time boundaries, conflicting tests, simultaneous isolates and duplicate records on fictional data, and verifies the four aggregate tables against the English version of the archived replay export. Run `python validation/import_replay.py --check` for the result files alone. [Offline checks](validation/offline_tests.md)

## Reproduce the cohort from source data

Use an authorised Google Cloud BigQuery project with access to the PhysioNet MIMIC-IV v3.1 hospital and ICU datasets. Use GoogleSQL in the same location as the source datasets. The SQL files are standalone. Result tables are aggregate.

| Files | Purpose |
|---|---|
| Q01, Q02 | Blood culture inventory, target species and specimen composition |
| Q03a, Q03b | Direct laboratory test catalogue, isolate identity, time of update and eligibility |
| Q04, Q05 | Prescription inventory, IV drug mapping, active intervals and overlapping orders |
| Q06, Q07 | Five categories at the index time, susceptibility evidence and reasons for uncertainty |
| Q08 | First documented definite S pair during observable follow-up, up to 24 hours |
| Q09 | Observed subgroup restrictions and hypothetical missing-information scenarios |
| Q10 | Separate extraction of the primary and monomicrobial results using the source tables |

On 25 November 2026, I ran the separately implemented Q10 extraction for v1.0 on the MIMIC-IV v3.1 source tables in BigQuery. A definite IV prescription and matching direct S result were present in 140/162 patients overall, 125/145 with a monomicrobial index specimen and 15/17 with a specimen containing multiple organism codes. The overall count and both species-specific counts matched their reference values. The query found zero duplicate patients and zero specimens with uncertain composition. All three group checks passed. Reference counts enter only the final comparison. [Q10 query](analysis/sql/Q10_independent_reproduction.sql) · [Observed aggregate output](results/Q10_observed.csv)

On 26 November 2026, I ran the v1.0 combined replay of Q06–Q09 on MIMIC-IV v3.1 in BigQuery. Each of the 260 comparisons had exactly one observed row and matched its expected result. The export contains 84 comparisons for Q06, 80 for Q07, 60 for Q08 and 36 for Q09. Ten Q09 values were missing in both the expected and observed results.

In v1.1, the archived replay export acquired English row and metric names. Each of its 260 cells was checked against the v1.0 export for row count, observed and expected values, and missingness. The v1.2 build reproduced Q04–Q09, the combined replay and the four-column IV formulary byte for byte. Differences in Q01–Q03b were limited to whitespace and, in Q01, optional `AS` keywords for table aliases. Q10 and the published result files also matched v1.1 byte for byte.

On 26 November 2026, I reran the v1.2 combined Q06-Q09 replay and the separate Q10 query on MIMIC-IV v3.1 in BigQuery. All 260 replay comparisons matched the archived results, each with one observed row. The three Q10 output rows matched every field in the [archived Q10 table](results/Q10_observed.csv). The primary result was 140/162 overall, 94/106 for *E. coli* and 46/56 for *K. pneumoniae*. Q10 reported zero duplicate patients and zero specimens of uncertain composition. Replication by another researcher remains outstanding. [English replay SQL](validation/Q06_Q09_aggregate_replay.sql) · [English replay results](results/Q06_Q09_replay_observed.csv)

To verify the translation against an original export, run `python validation/verify_source_export.py path/to/original-export.csv`. The verifier checks the original file's SHA-256 digest, `acc9ff22d5f82efa5aba22200ed56d92cf9b1be54f479a6d8a4c0f9129dd2ba4`, then compares the corresponding cells. [Source export verifier](validation/verify_source_export.py)

The study queries are in [analysis/sql/](analysis/sql). The IV formulary and direct antimicrobial susceptibility test (AST) codes are in [analysis/dictionaries/](analysis/dictionaries). The IV mapping requires MAIN order rows and a recognised systemic IV route for definite exposure. PB, special protocols and dosing delegations are handled as possible exposure as defined in Q05. The unresolved AMP entry is treated separately.

## Maintain the SQL

The [target species table](analysis/dictionaries/target_species.csv) links each of the two study organisms to its laboratory code, exact laboratory name and report label. Both index-isolate selection and the single-organism sensitivity analysis use this table. Q02 also retains a broader exploratory text search for organism records.

In v1.2 the builder produces ten standalone Q01–Q09 queries and the combined Q06–Q09 replay. You can paste any generated query directly into BigQuery. To change a shared definition, edit its source and rebuild from the project directory. In a source template, `{{name}}` includes a shared SQL fragment. Named arguments can supply a fixed column list or alias for a particular query. [Query templates](analysis/sql_source/) · [Cohort selection](analysis/sql_source/shared/cohort/) · [Prescription timing](analysis/sql_source/shared/index_order_timing.sql.inc) · [C1–C5 assignment](analysis/sql_source/shared/patient_category.sql.inc)

For example, `AMIK500` is a standard amikacin product. If a pharmacy audit corrects its formulary code, edit that one row in [iv_products.csv](analysis/dictionaries/iv_products.csv). The molecule-to-test mapping (amikacin → `90014`) is maintained once in [iv_agents.csv](analysis/dictionaries/iv_agents.csv). The [direct test catalogue](analysis/dictionaries/ast_tests.csv) supplies the laboratory name for each code. The following commands rebuild the four-column [IV formulary](analysis/dictionaries/iv_formulary.csv), propagate the product change to Q05–Q09, regenerate the replay and run the checks.

```sh
python analysis/build_queries.py
python validation/run_checks.py
```

Use `python analysis/build_queries.py --check` to verify that all generated files match the sources without writing files. Q10 keeps a separately implemented cohort and endpoint as a comparison. A clinical rule change calls for review against that control and new results on the authorised data.

## Reproduce the figures

The R scripts read the English aggregate CSVs derived from the replay and check overlapping counts against the separate Q10 extraction. Run them from the project directory with a standard R installation that supports Cairo graphics.

```sh
Rscript analysis/r/primary_estimate.R results/primary_estimate.pdf
Rscript analysis/r/robustness.R results/sensitivity_analyses.pdf
```

[Primary estimate and Wilson intervals](results/primary_estimate.pdf) · [Robustness analyses](results/sensitivity_analyses.pdf). In the robustness figure, the first four rows show observed groups. The last two rows illustrate explicit reclassification assumptions. Differences use unrounded fractions.

The figures were first regenerated in English for v1.1 and checked again for this portfolio edition using R 4.6.1 and Cairo on Windows. The counts, confidence intervals and plotted values can be traced to Q06 and Q09.

## Data and contributions

I ran the analyses in BigQuery, including the separate Q10 extraction, and reported the aggregate outputs. I also ran the prescription-boundary example and reported which orders counted at the review time. I used AI assistance for SQL and other code, documentation, arithmetic checks and synthetic tests. The repository contains code, fictional examples, dictionaries and aggregate results.

[Microbiology data dictionary](https://mimic.mit.edu/docs/iv/modules/hosp/microbiologyevents.html) · [Prescription data dictionary](https://mimic.mit.edu/docs/iv/modules/hosp/prescriptions.html)

## Data access and citations

I accessed MIMIC-IV (version 3.1) via Google BigQuery as a credentialed PhysioNet user under the PhysioNet Credentialed Health Data Use Agreement. Researchers can request individual access through PhysioNet. [MIMIC-IV v3.1 access policy](https://physionet.org/content/mimiciv/3.1/#files) · [Data use agreement](https://physionet.org/content/mimiciv/view-dua/3.1/)

1. Johnson A, Bulgarelli L, Pollard T, Gow B, Moody B, Horng S, Celi LA, Mark R. *MIMIC-IV (version 3.1).* PhysioNet, 2024. RRID:SCR_007345. [DOI 10.13026/kpb9-mt58](https://doi.org/10.13026/kpb9-mt58)
2. Johnson AEW, Bulgarelli L, Shen L, et al. MIMIC-IV, a freely accessible electronic health record dataset. *Scientific Data*, 2023, volume 10, article 1. [DOI 10.1038/s41597-022-01899-x](https://doi.org/10.1038/s41597-022-01899-x)
3. Pollard T, Moody BE, Lehman LH, et al. PhysioNet as a global platform for biomedical research. *Nature Health*, 2026, volume 1, pages 792–795. [DOI 10.1038/s44360-026-00096-z](https://doi.org/10.1038/s44360-026-00096-z)
