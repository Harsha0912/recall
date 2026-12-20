# Index excluded app identifiers once per call to `leftOut`

A display survey compares each running app with the same list of excluded bundle identifiers. A survey can call `leftOut` twice. Each call builds its own temporary set of lowercased exclusions. For an ASCII identifier of up to 256 bytes, look up the complete identifier and its prefixes ending immediately before each dot. A plain string prefix is insufficient because it could include an unrelated sibling.

Use the existing comparison for longer or non-ASCII identifiers. This keeps Swift string comparison for grapheme boundaries and bounds the cost of repeatedly taking prefixes. The recorder, system password prompts and parent processes keep their existing exclusions. The set lasts only for that call.

Compare the selected process IDs to a direct implementation of the original rule. Include every default entry, helpers, case changes, neighboring names, dense punctuation, Unicode and identifiers around the length boundary.
