micro AS (
{{laboratory_identity_columns}}
    ab_itemid AS test_code, UPPER(TRIM(ab_name)) AS test, UPPER(TRIM(interpretation)) AS sir
{{blood_culture_source}}
)
