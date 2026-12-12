#!/usr/bin/env bash

set -euo pipefail

bundle="${1:?usage: search-page-dir.sh path/to/Recall_RecallServer.bundle}"

for inside in "SearchPage" "Contents/Resources/SearchPage"; do
    if [[ -f "$bundle/$inside/index.html" ]]; then
        echo "$bundle/$inside"
        exit 0
    fi
done

echo "error: no search page in $bundle. Looked for SearchPage/index.html and" >&2
echo "Contents/Resources/SearchPage/index.html." >&2
exit 1
