# Mask random URL parameter values by their shape, not only their name

Plane RECAL-82 found a Google sign-in URL in a search result with a long token in it. `urlTokenParameter` only masks values of parameters it knows by name, such as `token`, `code` and `access_token`. Google's sign-in page puts its tokens in `TL`, `ifkv` and similar names, and other sites use `state`, `nonce`, `jsessionid` or names nobody can list in advance.

`RedactionRule.urlRandomParameter` (in `RedactionRule+URLs.swift`) masks the value of any parameter after `?`, `&`, `#` or `;` when the value holds a run of at least 16 URL-safe characters (letters, digits, `_` and `-`) that looks random. "Looks random" is `SecretChecks.looksRandom`, the same test `keyAssignment` uses: a letter, a digit, and at least 3.5 bits per character. The value is cut into runs at every other character, so:

- a search query such as `q=swift+6.2+concurrency` is a list of short words and stays;
- a percent-encoded URL such as `continue=https%3A%2F%2Fmail.google.com%2F` stays, and `redactURL` still decodes it and masks a token inside it;
- UUIDs, timestamps and Google's `dsh=S-1287341234:1702653322123456` fall below 3.5 bits per character and stay;
- `ya29.<token>` and base64 with `%2B` still have one long random run, so the whole value is masked.

It is a built-in rule, so it runs at capture on screen text, window titles and URLs, and again on everything the MCP tools send out.

## What it costs

Some values that are not secret but look random are masked too, for example `utm_campaign=winter_sale_2024_promo` or an ad click ID. That loses a little search text in exchange for not keeping sign-in tokens, which is the side Recall takes on privacy. Long random values in the path, such as `/reset/<token>`, are not covered by this rule.

`Tests/RecallCoreTests/URLRandomParameterTests.swift` has the Google sign-in URL, the other parameter names and the URLs that must stay unchanged.
