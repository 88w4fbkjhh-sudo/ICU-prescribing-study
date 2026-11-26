"""Generate the optional BigQuery aggregate replay from the four standalone SELECTs."""

import argparse
from pathlib import Path


# These are the aggregate BigQuery rows reported on 25 November 2026.
# The token "null" is an expected SQL NULL; row labels are the first field.
QUERIES = [
    (
        "Q06_IV_prescription_susceptibility_matching.sql", "s.study_group",
        """index_patients distinct_patients c1_at_least_one_s c2_all_r
        c3_iv_with_i_conflict_or_missing_test c4_no_iv_order_identified c5_uncertain_exposure
        patients_with_definite_iv patients_with_possible_iv_only patients_without_prescription_source
        patients_with_definite_and_additional_possible_agent patients_with_at_least_two_definite_agents definite_pairs
        pairs_s pairs_i pairs_r conflicting_pairs pairs_without_ast_code
        pairs_with_ast_code_but_no_test_at_index pairs_with_overlapping_orders standard_iv_order_rows
        definite_order_rows_at_index definite_order_rows_with_ast_code n_interpretable interpretability_denominator
        interpretability_pct category_balance_difference pair_balance_difference""",
        [
            ("TOTAL", "162 162 140 0 7 4 11 150 7 1 77 79 254 151 1 2 0 98 2 12 3163 268 162 140 158 88.6 0 0"),
            ("E. coli", "106 106 94 0 4 3 5 100 3 0 53 56 174 103 1 2 0 67 1 10 2045 186 112 94 103 91.3 0 0"),
            ("K. pneumoniae", "56 56 46 0 3 1 6 50 4 1 24 23 80 48 0 0 0 31 1 2 1118 82 50 46 55 83.6 0 0"),
        ],
    ),
    (
        "Q07_uncertainty_audit.sql",
        "CONCAT(CAST(s.category AS STRING), ' / ', s.primary_reason)",
        """patients patients_with_definite_r definite_r_pairs with_definite_i with_conflicting_test
        with_definite_agent_without_ast_code with_ast_code_but_no_test_at_index
        with_possible_agent_with_s with_unresolved_amp with_possible_agent_without_definite_r""",
        [
            ("1 / at_least_one_s", "140 1 1 1 0 70 1 34 1 63"),
            ("2 / no_patients", "0 0 0 0 0 0 0 0 0 0"),
            ("3 / mapped_ast_code_but_no_test_at_index", "1 0 0 0 0 0 1 0 0 0"),
            ("3 / agent_without_mapped_ast_code", "6 1 1 0 0 6 0 0 0 2"),
            ("4 / no_active_iv_order_identified", "4 0 0 0 0 0 0 0 0 0"),
            ("5 / no_prescription_source", "1 0 0 0 0 0 0 0 0 0"),
            ("5 / possible_agents_only", "7 0 0 0 0 0 0 4 0 7"),
            ("5 / partly_interpretable_definite_regimen_with_possible_s_or_unresolved_amp",
             "3 0 0 0 0 3 0 3 0 3"),
        ],
    ),
    (
        "Q08_follow_up_24h.sql", "s.study_group",
        """index_patients eligible_patients c2 c3 c4 c5 first_definite_pair_with_new_order
        no_documented_s_pair_through_24h icu_exit_without_definite_event
        death_without_definite_event uncertain_exposure_through_24h unevaluable_panel_or_chronology
        unstable_panel_in_full_index_cohort evaluable_patients events_with_an_earlier_possible_pair
        interrupted_followup_with_uncertain_exposure hours_min hours_median hours_max followup_balance_difference""",
        [
            ("TOTAL", "162 22 0 7 4 11 14 3 1 2 2 0 0 17 7 0 0.13 5.82 22.2 0"),
            ("E. coli", "106 12 0 4 3 5 8 0 1 2 1 0 0 8 3 0 0.13 4.3 11.55 0"),
            ("K. pneumoniae", "56 10 0 3 1 6 6 3 0 0 1 0 0 9 4 0 2.37 12.87 22.2 0"),
        ],
    ),
    (
        "Q09_sensitivity_analyses.sql", "s.analysis",
        """with_s denominator percent difference_vs_primary_pp excluded_specimens_with_multiple_organism_codes
        excluded_specimens_with_uncertain_composition""",
        [
            ("primary_lower_bound", "140 162 86.4 0.0 null null"),
            ("monomicrobial_specimens_only", "125 145 86.2 -0.2 17 0"),
            ("prescription_source_without_additional_possible_agents", "68 77 88.3 1.9 null null"),
            ("definite_iv_without_additional_possible_agents", "68 73 93.2 6.7 null null"),
            ("possible_orders_with_direct_s", "147 162 90.7 4.3 null null"),
            ("extreme_scenario_all_c3_and_c5_positive", "158 162 97.5 11.1 null null"),
        ],
    ),
]


def build(sql_dir, *, sources=None):
    sections = ["""#standardSQL
-- Optional full replay in the authorized MIMIC-IV 3.1 BigQuery environment.
-- Each of the four queries reads its original inputs and stores aggregate rows in a temporary table.
-- Reruns can incur BigQuery processing charges. Review your project billing settings before running.
-- To request a fresh execution, turn off cached results in Query settings if available.
-- The final table compares every reported numeric field, including expected NULLs.
-- Missing, extra and duplicate result keys all fail. Each row key should occur once.
"""]
    observed_queries = []
    reference_queries = []
    for filename, key, column_text, rows in QUERIES:
        query = filename[:3]
        columns = column_text.split()
        if len(columns) != len(set(columns)) or len(rows) != len({key for key, _ in rows}):
            raise ValueError(f"Duplicated reference key for {query}")
        sql = ((sql_dir / filename).read_text(encoding="utf-8-sig")
               if sources is None else sources[filename])
        body = sql.removeprefix("#standardSQL").strip()
        if not body.endswith(";"):
            raise ValueError(f"{filename} must end with a semicolon")
        sections.append(f"-- Source: {filename}\nCREATE TEMP TABLE replay_{query} AS\n{body}\n")
        metrics = ",\n      ".join(
            f"STRUCT('{c}' AS metric, CAST(s.{c} AS NUMERIC) AS observed_value)" for c in columns
        )
        observed_queries.append(f"""SELECT '{query}' AS query_id, {key} AS row_key, m.*
  FROM _SESSION.replay_{query} s CROSS JOIN UNNEST([
      {metrics}
  ]) m""")
        references = []
        for row_key, expected in rows:
            values = expected.split()
            if len(values) != len(columns):
                raise ValueError(f"{query} {row_key}: expected {len(columns)} metrics, got {len(values)}")
            numbers = ", ".join("NULL" if v == "null" else f"NUMERIC '{v}'" for v in values)
            references.append(f"STRUCT('{row_key}' AS row_key, [{numbers}] AS vals)")
        structs = ",\n      ".join(references)
        labels = ", ".join(f"'{c}'" for c in columns)
        reference_queries.append(f"""SELECT '{query}' AS query_id, r.row_key, label AS metric,
    r.vals[OFFSET(pos)] AS expected_value
  FROM UNNEST([
      {structs}
  ]) r CROSS JOIN UNNEST([{labels}]) AS label WITH OFFSET AS pos""")
    sections.append("WITH observations AS (\n  " + "\n  UNION ALL\n  ".join(observed_queries)
                    + "\n),\nreference_values AS (\n  "
                    + "\n  UNION ALL\n  ".join(reference_queries) + "\n),")
    sections.append("""counts AS (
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
""")
    return "\n".join(sections)


if __name__ == "__main__":
    here = Path(__file__).resolve().parent
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--sql-dir", type=Path, default=here.parent / "analysis" / "sql")
    parser.add_argument("--output", type=Path, default=here / "Q06_Q09_aggregate_replay.sql")
    args = parser.parse_args()
    args.output.write_bytes(build(args.sql_dir).encode("utf-8"))
