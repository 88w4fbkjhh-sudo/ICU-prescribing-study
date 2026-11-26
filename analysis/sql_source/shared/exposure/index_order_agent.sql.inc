  SELECT l.subject_id, l.organism_code, l.has_prescription_row, d.ast_code,
    CASE WHEN d.agent IS NOT NULL THEN d.agent
         WHEN {{unresolved_amp_order(row="l.", product="l.formulary_code")}}
           THEN {{unresolved_amp}} END AS agent,
