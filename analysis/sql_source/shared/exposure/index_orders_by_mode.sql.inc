order_selection AS (
{{index_order_agent}}
    CASE {{pb_order_mode}} ELSE COALESCE(d.order_mode,'unrecognized') END AS order_mode,
{{index_order_window_and_ast}}
  FROM prescription_rows l LEFT JOIN catalog d
    {{iv_catalog_join(product="l.formulary_code", catalog_code="formulary_code", row="l.", separator="\n    ")}}
),
pairs AS (
  -- The row with a NULL agent retains whether the admission has any prescription records.
  SELECT subject_id, organism_code, agent, ast_code, sir, LOGICAL_OR(has_prescription_row) AS has_prescription_source,
    COUNTIF(agent IS NOT NULL AND order_mode='standard') AS n_standard_order_rows,
    COUNTIF(agent IS NOT NULL AND {{definite_order_exposure(standard="order_mode='standard'", active="covers_index")}}) AS n_definite_order_rows,
    COUNTIF(agent IS NOT NULL AND ({{possible_order_exposure(uncertain="could_cover_index", nonstandard="order_mode<>'standard'", active="covers_index")}}))>0 AS possible
  FROM order_selection
  GROUP BY subject_id, organism_code, agent, ast_code, sir
)
