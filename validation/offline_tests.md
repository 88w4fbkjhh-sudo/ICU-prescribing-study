# Run the validation checks

From the project root, run the following command with Python 3.11 or later and SQLite 3.39 or later in Python’s standard `sqlite3` module.

```sh
python validation/run_checks.py
```

The command runs offline, creates small in-memory databases and reads the SQL and aggregate results bundled with the project. A failed check returns a nonzero exit code.

The source dictionaries specify [target species](../analysis/dictionaries/target_species.csv), [direct susceptibility tests](../analysis/dictionaries/ast_tests.csv), [molecule-to-test mappings](../analysis/dictionaries/iv_agents.csv) and [product-to-molecule mappings and order modes](../analysis/dictionaries/iv_products.csv).

| Suite | What it verifies |
|---|---|
| Generated SQL and formulary | The ten standalone Q01–Q09 queries (including Q03a and Q03b), their combined Q06–Q09 replay and the four-column IV formulary agree with their source files. In temporary copies, tests change a laboratory label and a formulary code, check which queries receive each edit, and check that a stale or missing output can be rebuilt. |
| Q06 | All five index categories on 27 fictional patients. Four additional fictional patients exercise specimen and isolate matching, simultaneous results, missing prescription records, overlapping orders, ICU boundaries and exclusion of later laboratory results. |
| Q07 | For 28 fictional patients, the principal reason per category, overlapping reasons and the distinction between patients and patient–drug pairs with a resistant result. An empty input should return all five categories with zero patients. |
| Q08 | The 24-hour follow-up on 50 fictional patients, seven laboratory-panel configurations and three reporting groups. Scenarios cover missing prescription starts with known stops, ICU discharge or death, events exactly at 24 hours, possible exposure preceding the first definite event and event-time summaries. |
| Q09 | Six sensitivity analyses on 27 fictional patients. Tests cover additional species without susceptibility testing, duplicated and uncoded organisms, retention of the original index specimen, changes in numerators and denominators, and empty groups. |
| Q10 | An independently written primary-endpoint query using four synthetic source tables, 28 clinical scenarios, the 20 AST codes and 46 eligible formulary mappings, a separate 162-patient synthetic cohort, and a missing-species case. |
| Shared cohort rules and dictionaries | Agreement across the released queries and the machine-readable dictionaries. Deliberate changes to shared cohort definitions and drug or AST mappings verify that these checks detect discrepancies. |
| Replay comparison | Rebuilding the four-query replay reproduces the supplied script. The comparator passes 260 matching cells and detects all 20 deliberately introduced discrepancies, including missing or duplicate rows and a zero substituted for a missing value. |
| English replay results | The importer checks every cell in the English version of the v1.0 BigQuery export against the frozen reference and confirms that the four aggregate CSV tables reproduce those values. |

Run `python analysis/build_queries.py --check` to check generation against the current source files. A stale output can be regenerated with `python analysis/build_queries.py`. The separate comparison with v1.1 found byte-for-byte matches for Q04–Q09, the combined replay and the four-column IV formulary. Differences in Q01–Q03b were limited to whitespace and, in Q01, optional `AS` keywords for table aliases. Q10 supplies a separately implemented primary endpoint check. Both Q10 and the exploratory pilot run outside the builder. [SQL maintenance example](../README.md#maintain-the-sql)

The synthetic SQL tests use SQLite equivalents for BigQuery constructs such as arrays, timestamps and window functions. The archived source export came from the author's authorised v1.0 BigQuery run. The English CSV carried forward into v1.2 uses the original comparison values. Check a copy of the original export with `python validation/verify_source_export.py path/to/original-export.csv`. The author subsequently ran the English v1.2 replay and Q10 on MIMIC-IV v3.1. All 260 comparisons and all three Q10 rows matched. The [revalidation record](revalidation/README.md) includes the run evidence and a command to compare it with the archived results.
