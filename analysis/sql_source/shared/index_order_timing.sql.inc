{{order_covers_index(start=start, stop=stop, index=index)}} AS {{active}},
    ({{start}} IS NULL AND ({{stop}} IS NULL OR {{stop}}>{{index}}))
      OR ({{start}}<={{index}} AND ({{stop}} IS NULL OR {{stop}}<={{start}})) AS {{uncertain}}
