# Reuse repeated window labels within one recent activity reply

An agent can request `format=compact` on `get_recent_activity`. The default reply stays the same.
A list of visits often repeats the same window title and site. Removing visits would hide when someone returned. Shortening the title could remove a condition that changes its meaning.

`MCPTools` applies the existing filters and redaction before `MCPCompactActivity` groups rows by date. It keeps visit order. Each date heading applies to the following rows until the next heading.

```text
12-15
0930-0935 #1=Browser: Review pending approval (example.test)
0900-0902 #1
```

A number repeats the entire displayed label, including any time on screen. It identifies no stored record and expires with the reply. Different addresses can have the same visible label.

The format adds a short legend. If the result would take at least as many bytes or the layout is unfamiliar, the tool returns the ordinary reply. Byte savings do not guarantee token savings.

See `MCPCompactActivityTests` for ordering, exact labels and fallback. The recent activity cases in `MCPTests` exercise masking and the opt-in request.
