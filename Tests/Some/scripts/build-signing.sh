#!/bin/bash
bash scripts/test-build-signing.sh
code=$?
echo "ENDED with $code"
echo "CHECKS: 1 ran, $((code != 0)) failed"
exit $((code != 0))
