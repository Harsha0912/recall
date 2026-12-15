# Reuse source labels without shortening search excerpts

Search accepts `format=compact` with an explicit `limit`. The default remains JSON. Without a limit the compact option uses the existing lines preview. Use `group=day` separately if you want to group results instead of keeping their original rank order.

Shortening excerpts can hide a later objection or a condition on a decision. The compact format keeps the displayed excerpt from `lines` and saves space on repeated dates and source labels.

```text
Rank HHMM #source excerpt. Labels apply only to this reply.
Thu Jan 1
#1 audio Reviewer
1 0945 #1 Review the plan after approval.
2 0910 #1 Approval is still pending.
```

Each heading gives the date of the following hits. A number after `#` repeats the same masked label. Different records can have the same label. A new JSON search can supply further details under current sharing rules. Its results can change, so never use a rank or label as a stored record ID.

`MCPSearchLines` falls back to ordinary lines for fewer than five hits, when the date headings and labels take at least as many rows as the hits, or when compact text would save no UTF-8 bytes. The catalog entry costs extra tokens even on fallback. Long excerpts limit savings.

See `MCPCompactSearchTests` for order, date changes and fallback and `MCPSearchLinesTests` for tool calls and preview behavior.
