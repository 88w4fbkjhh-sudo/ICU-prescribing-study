(SELECT {{test}}.sir FROM UNNEST({{order}}.panel) {{test}} WHERE {{test}}.test_code=d.ast_code)
