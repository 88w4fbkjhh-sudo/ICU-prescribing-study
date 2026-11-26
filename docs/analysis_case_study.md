# From a blood culture result to an auditable ICU prescribing study

Mihai Simionescu, MD · Anaesthesia and Intensive Care · 26 November 2026

## 1. Choosing the question and building the cohort

When a blood isolate has a susceptibility result, can an ICU physician tell from the record whether the patient already has an IV prescription for a drug to which that isolate tests susceptible? I took that question from a feasibility pilot to a retrospective study in MIMIC-IV v3.1. At the first eligible laboratory update, 140 of 162 patients met the endpoint (86.4%, Wilson 95% CI 80.3–90.9%).

### Why I used the laboratory update as time zero

I first explored a 48-hour window after the first recorded IV prescription for an antibiotic. In an eight-antibiotic pilot, 71 ICU stays had a direct vancomycin-resistant result in the retained records. In only two of those stays was a resistant result documented by 48 hours after the first recorded IV vancomycin start. A fixed window would often ask a question the laboratory record could not yet answer. I therefore anchored the analysis to an observable laboratory update and selected two predefined bloodstream organisms.

| Step | Decision and consequence |
|---|---|
| Q01 · Inventory | Count standard blood culture specimens in admissions with an adult ICU stay. Check whether a direct susceptibility result, an isolate number and a usable update time are present. A specimen and a susceptibility test are different counting units. |
| Q02 · Select organisms | Examine organism codes, names and other organisms on the same specimen. Require a concordant code and name for Escherichia coli or Klebsiella pneumoniae. |
| Q03a · Catalogue tests | Identify the direct antimicrobial susceptibility tests reported for the target isolates. The final catalogue contains 20 test codes. Preserve the recorded susceptible (S), intermediate (I) and resistant (R) interpretations. |
| Q03b · Assign an index time | Identify an isolate by specimen, organism code and isolate number. Use the earliest valid stored update among its eligible tests. Require that time to fall within exactly one adult ICU stay. Select one earliest eligible isolate per patient. |

Of 679 target isolates in eligible admissions, 482 had an index time outside the ICU. The other 197 came from 183 specimens across 176 stays in 173 patients. Eleven patients had tied earliest isolates. Excluding those ties left 162 patients, each contributing one primary outcome. A stored update timestamps a laboratory record. Earlier interim reporting and the moment the physician saw the result may be unobservable.

[Feasibility pilot](../analysis/sql/pilot/antibiotic_feasibility_48h.sql) · [Index cohort SQL](../analysis/sql/Q03b_ICU_index_cohort.sql) · [Study protocol](protocol.md)

---

## 2. Matching a prescription to an isolate

### Q04 and Q05 · Reconstruct the regimen at the index time

I inventoried prescription records for each index admission, including orders that began before ICU entry. The dictionary maps product codes to antibacterial agents and identifies which orders support definite or possible exposure. A definite order required a standard formulary entry, a MAIN prescription row, a recognised systemic IV route and a valid interval. An order beginning exactly at the index time counted. An order ending then had already expired.

Overlapping orders for the same agent counted once. A drug qualified only if a direct test of that agent or combination on the index isolate had a concordant S result recorded by the index time. The analysis retained missing tests, conflicting interpretations and possibly active prescriptions as sources of uncertainty. Absence of prescription records for the admission left exposure unknown.

### Q06 · Classify each patient

| Class | Interpretation at the index time | Patients |
|---|---|---:|
| C1 | At least one definite IV prescription with a matching S result | 140 |
| C2 | At least one definite IV drug, with R documented for every definite and additional possible drug | 0 |
| C3 | A definite IV regimen with incomplete susceptibility evidence | 7 |
| C4 | Prescription source available, no active or possibly active IV antibacterial identified | 4 |
| C5 | Uncertain exposure that prevents a definitive assignment | 11 |

The primary denominator includes all 162 patients. Among the 150 with a definite IV order, 140 met the endpoint (93.3%). For the feasibility calculation, I excluded the four C4 patients and retained C5. The proportion classified as C1 or C2 was 140/158 (88.6%). This exceeded the 70% working threshold recorded before Q06 results were reported.

### Q07 · Explain the uncertainty

Of 254 definite patient–drug pairs, 154 had a direct S, I or R result (60.6%). Among the other 100 pairs, 98 had no mapped test code and two had a mapped code but no result at the index time. One patient could therefore meet C1 for one drug and still have another drug with unknown susceptibility. The endpoint describes documented prescribing. Administration, dose adequacy and clinical response require other evidence.

[Prescription rules](../analysis/sql/Q05_IV_regimen_at_index.sql) · [Q06 counts](../results/Q06_observed.csv) · [Q07 uncertainty audit](../results/Q07_observed.csv)

---

## 3. Following the remaining patients and testing assumptions

### Q08 · What happened after the laboratory update?

Twenty-two patients had no definite IV–S pair at the index time. I followed them for up to 24 hours, ending observation earlier at ICU discharge or hospital death. All index panels met the stability checks. A new qualifying event in this cohort therefore marked the start of an IV order for a drug already documented as susceptible.

Fourteen patients had a qualifying start. Three completed observation without one, one left the ICU, two died and two had uncertain exposure. Among the 14 with a qualifying start, the median interval was 5.82 hours. Seven had an earlier possible match. The median measures time to a recorded prescription start. The reason for a treatment change was unavailable.

### Q09 · How sensitive was the primary estimate?

| Population or assumption | Qualifying / total | Estimate |
|---|---:|---:|
| All index patients | 140/162 | 86.4% |
| One documented organism code on the index specimen | 125/145 | 86.2% |
| Prescription source available, no additional possible drug | 68/77 | 88.3% |
| Same restriction, at least one definite IV drug | 68/73 | 93.2% |
| Assume possible prescriptions with direct S were active | 147/162 | 90.7% |
| Assume all C3 and C5 patients qualified | 158/162 | 97.5% |

The first four rows use observed groups. The last two rows reclassify patients under explicit assumptions. A separate post-analysis calculation addressed the 11 patients excluded for tied isolates. If none qualified, the estimate would be 140/173 (80.9%). If all qualified, it would be 151/173 (87.3%). The calculation bounds the effect of that exclusion without assigning outcomes to those patients.

### Q10 · Rebuild the primary endpoint

A separate SQL query rebuilt the cohort, prescription match and specimen composition directly from the source tables. Reference counts entered only at the final comparison. On 25 November the query reproduced the original overall and species-specific results. I retained this separately implemented query when the main analysis began sharing code across queries.

[Follow-up results](../results/Q08_observed.csv) · [Sensitivity results](../results/Q09_observed.csv) · [Separate Q10 extraction](../analysis/sql/Q10_independent_reproduction.sql)

---

## 4. Independent review and response to the nine recommendations

The initial 25 November package contained the study, its aggregate results and Q10. An independent review raised nine recommendations. The reviewer also asked me to preserve both versions so a portfolio reader could follow the original development, the review, the changes I made and the evidence supporting release. The table gives my English summary of the observations and my response to each.

| Review recommendation | Response and evidence in the final package |
|---|---|
| 1. Run the combined Q06–Q09 verification on the source data. | Completed. I ran the combined query in authorised BigQuery. Its 260 comparisons matched. I repeated the check with the final English SQL. |
| 2. Connect the figures in R to the SQL outputs. | Completed. The R scripts read aggregate CSVs derived from the replay. They check relevant counts against Q10 before plotting. |
| 3. Test the five index classes and 24-hour follow-up. | Completed. Fictional cases exercise all five classes, ambiguous orders, time boundaries, ICU exit, death and changes around the 24-hour cutoff. |
| 4. Centralise dictionaries and repeated SQL rules. | Completed in v1.2. Shared sources generate the formulary, ten study queries and the replay. Q10 retains a separate implementation of the primary endpoint. |
| 5. Assess the effect of excluding 11 patients with ties. | Completed as a sensitivity bound. Including all 11 gives 80.9–87.3% under the two extreme assignments. Their individual outcomes remain unknown. |
| 6. Verify actual administration against eMAR. | Deferred. The current endpoint is an active prescription. Linking doses to the electronic medication administration record would answer a further question. |
| 7. Describe demographic and clinical case mix. | Deferred. Counts by organism and specimen composition are available. Age distribution, comorbidities and severity remain to be characterised. |
| 8. Record release versions and the analysis environment. | Completed. The history identifies the original package and versioned code revisions. The release record gives the tested runtime and the commands used. |
| 9. Publish the technical material in English. | Completed for the final release. SQL labels, documentation, exports and figures use English. The historical copies preserve their original language and contents. |

[Historical releases and provenance](../history/README.md) · [Offline test inventory](../validation/offline_tests.md) · [Revalidation evidence](../validation/revalidation/README.md)

---

## 5. Regression testing and revalidation

### Regression tests on fictional records

The local suite exercises cases in which a small coding change could alter the clinical interpretation: an order ending exactly at the update, two isolates tied at the earliest time, and a possibly active drug with an S result. It checks duplicate observations, missing prescription sources and empty groups. The replay comparator also detected all 20 deliberately altered comparison cells. A build check confirmed that the standalone SQL files agree with their shared sources.

One earlier teaching case illustrates why clinical review matters alongside software tests. An isolate changed from R to S for drug B during the example without an explanation. I flagged the inconsistency. In the revised case, the panel stays fixed. Drug A is initially prescribed orally and a new IV order for A starts at 14:00. The reason the patient first qualifies is visible in the orders.

### BigQuery revalidation on 26 November 2026

I reran the v1.2 combined replay on MIMIC-IV v3.1. Q06 contributed 84 comparisons, Q07 contributed 80, Q08 contributed 60 and Q09 contributed 36. All 260 had one observed row and matched the reference. Ten Q09 values were missing on both sides. I also reran Q10. All three output rows matched the archived Q10 table in every field.

| Q10 group | Qualifying / total | Single organism code | Multiple organism codes |
|---|---:|---:|---:|
| All patients | 140/162 | 125/145 | 15/17 |
| E. coli | 94/106 | 88/98 | 6/8 |
| K. pneumoniae | 46/56 | 37/47 | 9/9 |

Q10 found zero duplicate patients and zero specimens with uncertain composition. The release record distinguishes the exported replay CSV from the Q10 result copied from the BigQuery result grid.

### Final acceptance for the portfolio

The final package meets the technical release checks for the descriptive prescribing question. Seven review recommendations were implemented. The two deferred extensions remain visible in the review record. The active release contains the study protocol, runnable analysis, aggregate results and a fictional demonstration. The initial package is preserved for comparison. Formal reviewer sign-off and replication by a second researcher have not been documented.

I defined the clinical question, made the clinical decisions described here, ran the authorised BigQuery analyses and reviewed the results. I used AI assistance for code, documentation, arithmetic checks and synthetic tests.

[Revalidation record and commands](../validation/revalidation/README.md) · [Fictional cases](../demo/README.md) · [MIMIC-IV v3.1](https://doi.org/10.13026/kpb9-mt58)
