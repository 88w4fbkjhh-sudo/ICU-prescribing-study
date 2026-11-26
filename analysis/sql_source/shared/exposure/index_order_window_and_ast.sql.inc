    {{index_order_timing(start="l.order_start", stop="l.order_stop", index="l.index_time", active="covers_index", uncertain="could_cover_index")}},
    {{direct_ast_for_order(order="l", test="r")}} AS sir
