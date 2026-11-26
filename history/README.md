# Study versions and review history

The original study already reported 140/162 and included a separate SQL implementation of the primary endpoint. The review changed how the results could be tested, traced and maintained. The final analysis is at the repository root.

| Stage | Evidence and purpose |
|---|---|
| Initial study, 25 November 2026 | [Original 29-file package](initial-study-2026-11-25.zip). Every archived file was matched byte for byte to the initial study commit `c5bceba6de9a4677de8a42e3a2c9859e131ddf3c`. This package records which checks were still open at that time. |
| Remediation, v1.0 | [Archived v1.0 source tree](interim-v1.0.zip), exported from preserved commit `d35f3a6c398ccf6f3bc48f79e29edfc6401645ae`. It contains the original combined replay export, tests, figures linked to aggregate inputs and the tied-isolate sensitivity calculation. |
| English release, v1.1 | Preserved development tag `v1.1`, commit `9c4371ee2af4dd23155ba6e106a358da821dc890`. The public-facing queries, labels, figures and documentation were standardised in English. The translation check preserved the original comparison values and missingness. |
| Final analytical code, v1.2 | Preserved development tag `v1.2`, commit `9371972c8de99cbff66fa1e48b13002da565f8a2`. Shared rules and canonical dictionaries generate the standalone study queries. The portfolio edition adds the later run evidence and documentation to this analytical release. |

The commit identifiers identify the preserved development history. The ZIP packages can be examined without access to that Git repository. The historical archives retain the original filenames, English and Romanian material, and statements about verification as of each release date. The [English case study](../docs/analysis_case_study.md) and [final verification record](../validation/revalidation/README.md) explain the differences.

Original 25 November ZIP SHA-256: `6f45d15d9e54ff84a1115fa67c5d6328c62e1ae0442c788a86e44a310164d904`.
