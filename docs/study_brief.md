# IV prescriptions and blood culture susceptibility in intensive care

MIMIC-IV v3.1 | Retrospective descriptive study | Updated 26 November 2026

## Clinical question

Among adult ICU patients with an *Escherichia coli* or *Klebsiella pneumoniae* blood isolate, how often did at least one IV antibiotic prescribed at the index time have a direct susceptible result already documented for that isolate?

## Methods

The index time was the earliest of the last recorded updates across an isolate’s direct susceptibility tests. Of 173 patients with an eligible ICU event, 162 had one isolate at their first eligible time. A drug qualified if its standard IV prescription covered that time (start ≤ index time < stop) and that isolate had a direct susceptible (S) result for the same drug by then. Each drug counted once per patient.

## Primary result

140 of 162 patients (86.4%, Wilson 95% CI 80.3–90.9%) had at least one qualifying prescription–isolate pair at the index time.

| Analysis | Patients with a qualifying pair | Proportion |
|---|---:|---:|
| *E. coli* index isolate | 94/106 | 88.7% |
| *K. pneumoniae* index isolate | 46/56 | 82.1% |
| Monomicrobial index specimen, both species | 125/145 | 86.2% |

Eleven patients had multiple eligible isolates tied at their first update. Including those patients and assuming none or all 11 qualified gives 140/173 (80.9%) to 151/173 (87.3%). This hypothetical range describes the effect of excluding ties. The Wilson interval above describes sampling uncertainty in the 162 analysed patients.

## Follow-up among 22 patients without a qualifying pair

Within 24 hours, 14/22 (63.6%) had a new IV prescription interval for a drug already reported S. Among those 14, the median time to the qualifying order start was 5.82 hours, and seven had an earlier possible pair. Three completed follow-up without a qualifying pair, one left the ICU, two died before an event, and two had uncertain exposure during follow-up.

## Interpretation

Only 154/254 definite patient–drug pairs (60.6%) had a direct S, I or R result. A single S result sufficed for the patient endpoint. The records describe prescription intervals and in vitro susceptibility. Clinical notification, administration and patient response were not measured.

## Reproducibility

On 26 November 2026, Mihai Simionescu reran the v1.2 Q06–Q09 replay and Q10 on MIMIC-IV v3.1 in BigQuery. All 260 replay comparisons matched. All three Q10 rows reproduced the archived counts, with zero duplicate patients and zero specimens of uncertain composition.

## Data access and references

Source-data replication requires credentialed access to MIMIC-IV v3.1. [Dataset, Johnson et al. (2024)](https://doi.org/10.13026/kpb9-mt58) · [Dataset paper, Johnson et al. (2023)](https://doi.org/10.1038/s41597-022-01899-x) · [PhysioNet, Pollard et al. (2026)](https://doi.org/10.1038/s44360-026-00096-z)
