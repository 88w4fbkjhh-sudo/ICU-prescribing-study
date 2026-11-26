(org_itemid IS NOT NULL OR NULLIF(TRIM(org_name),'') IS NOT NULL)
      AND {{reported_organism_code(column="org_itemid")}}
      AND NOT REGEXP_CONTAINS(UPPER(TRIM(COALESCE(org_name,''))),
        {{negative_organism_pattern}})
