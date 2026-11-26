# Time-indexed prescription review

This standalone example reviews three fictional cases. The second case is displayed at two times. Each card links prescription orders to direct antimicrobial susceptibility testing (AST) for the same isolate and compound. The review time determines which orders and laboratory updates contribute to the summary.

## Run

Run the following command in this directory with Python 3.8 or newer.

```sh
python demo.py
```

The script creates a SQLite database in memory, runs assertions against all three cases and prints the cards. Python's standard library supplies every dependency. It runs offline.

## Reading the cards

| Case | Expected summary | Evidence |
| --- | --- | --- |
| ISO-01 | C1 · At least one confirmed IV prescription with a direct S | Two IV orders cover the reference time. One drug tests R and the other tests S. The card preserves both findings. |
| ISO-02 | C2 at 11:00, C1 at 14:00 | The 11:00 panel reports R for B and S for A. B is prescribed IV from 09:30 to 15:00. A is prescribed orally from 09:00 to 13:00. At 14:00 a new IV order for A begins and runs until 19:00. Its direct S result comes from the same 11:00 panel. |
| ISO-03 | C5 · Uncertain IV exposure could change the summary | The two confirmed IV drugs have an I result and a missing direct result. A third drug tests S, but its IV order has no stop time. |

An order covers the reference time when its start is at or before the reference and its stop is later. A relevant order with a missing boundary contributes possible exposure. Each displayed AST result identifies its source record and update time. The script preserves the laboratory's S, I or R category and matches only direct tests. The case assertions also check that an order stopped exactly at the reference time is excluded.

## Scope

The isolate IDs, drugs, orders, results and timestamps are invented. All three cases have an available prescription source, preselected index isolates, standardised compound names and a supplied reference time. The example demonstrates time filtering, record linkage and uncertainty display. It uses prescription orders as evidence of prescribing. Confirming administration requires a medication administration record. The cards do not recommend treatment or dosing.

### Five-minute walkthrough

| Time | What to show |
|---|---|
| 0–1 min | Use the cohort diagram to explain who enters the study. Define the reference time using the laboratory record. |
| 1–3 min | In ISO-02, read the isolate’s susceptibility panel at 11:00, then compare the active IV prescriptions at 11:00 and 14:00. Identify the first IV order for a drug with a documented S result. |
| 3–5 min | Compare 140/162 in the full cohort with 125/145 after restricting the sample to one documented organism code. Explain what the prescription record establishes and what additional evidence would establish drug administration. |
