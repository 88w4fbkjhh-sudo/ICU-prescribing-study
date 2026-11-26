    COUNTIF(n_definite_order_rows>0) AS n_definite_agents,
    COUNTIF({{additional_possible_agent(no_definite="n_definite_order_rows=0", possible="possible")}}) AS n_possible_agents
