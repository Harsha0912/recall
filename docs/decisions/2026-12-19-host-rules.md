# Leave plain normalized host rules unchanged

Each surveyed web address may be checked against many configured rules. Repeating Unicode normalization and label conversion for an entry already in canonical form costs time on every check.

Return the original entry when it consists only of lowercase ASCII letters, digits, hyphens and dots, with neither a leading nor a trailing dot. The original parser returns exactly that value, including repeated internal dots. All other entries still use the complete parser. The first matching spelling and the order of rules stay intact.

This adds no cache of visited sites. Edits to the configured list take effect on the next lookup. Synthetic cases cover decorated entries, Unicode, long labels, special characters and reordered rules.
