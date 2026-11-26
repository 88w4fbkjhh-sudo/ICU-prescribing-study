# BigQuery revalidation of the English v1.2 analysis

On 26 November 2026, Mihai Simionescu reran the combined Q06–Q09 script and the separately implemented Q10 query in his authorised BigQuery project on MIMIC-IV v3.1. The first script checks the analysis outputs by metric. The second reconstructs the primary endpoint from the source tables. This was an author-run reproduction following independent review.

| Run | Evidence retained | Result |
|---|---|---|
| [Q06–Q09 SQL](../Q06_Q09_aggregate_replay.sql) | [English BigQuery CSV](Q06_Q09_v1.2_bigquery.csv) | Q06 84/84, Q07 80/80, Q08 60/60, Q09 36/36. Each key occurred once and all expected values matched, including ten missing values in Q09. |
| [Q10 SQL](../../analysis/sql/Q10_independent_reproduction.sql) | [Result grid transcribed to CSV](Q10_v1.2_reported.csv) | All fields in the three rows matched the [archived Q10 table](../../results/Q10_observed.csv). Overall 140/162, E. coli 94/106, K. pneumoniae 46/56. Zero duplicate patients and zero specimens of uncertain composition. |

The Q10 file preserves the values pasted by the author from the result grid. The display-only row numbers have been omitted. The repeated BigQuery runs covered the combined Q06–Q09 analysis and Q10. Q01–Q05 were checked locally for consistency with the released SQL sources.

From the unpacked repository root, run:

```sh
python validation/revalidation/verify.py
python validation/run_checks.py
python demo/demo.py
Rscript analysis/r/primary_estimate.R results/primary_estimate.pdf
Rscript analysis/r/robustness.R results/sensitivity_analyses.pdf
```

The first command compares each keyed row and every column in the two rerun tables against the reference files. The second checks the SQL build, fictional test cases, aggregate import and comparison logic. The last two commands check aggregate inputs and regenerate both figures. The portfolio build was checked on Windows with Python 3.12.14, SQLite 3.53.1 and R 4.6.1 with Cairo.

The release met the technical acceptance criteria for the descriptive endpoint. Administration data and a demographic and clinical cohort profile were deferred. The review response, including the status of formal reviewer sign-off, is in the [analysis case study](../../docs/analysis_case_study.md).
