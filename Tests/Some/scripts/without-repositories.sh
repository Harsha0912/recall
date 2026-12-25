#!/bin/bash
set -u
root=${RUNNER_TEMP:?needs a folder of its own}
ran=0
failed=0
check() {
  ran=$((ran + 1))
  if [ "$2" = yes ]; then echo "GOOD $1"; else echo "BAD $1"; failed=$((failed + 1)); fi
}
one() {
  local name=$1 began=$SECONDS
  swift test list --skip-build --disable-keychain > "$root/$name-list.txt" 2> "$root/$name-list.log"
  local listed=$?
  local middle=$SECONDS
  swift test --skip-build --disable-keychain --no-parallel --filter 'RecallCoreTests\.' > "$root/$name-tests.log" 2>&1
  local tested=$?
  echo "TIME $name: list $((middle - began)) s, small tests $((SECONDS - middle)) s, codes $listed $tested, $(wc -l < "$root/$name-list.txt") lines"
  grep -hE 'Fetching|Fetched|Cloning|Updating|Computing|Creating working copy|Test run with' "$root/$name-list.log" "$root/$name-tests.log" | cut -c1-200
  [ "$listed" = 0 ] && [ "$tested" = 0 ]
}
ls .build | tr '\n' ' '; echo
du -sm .build/repositories .build/checkouts 2>&1
one with && check "with the folder" yes || check "with the folder" no
began=$SECONDS; tar -cf - .build | gzip -1 | wc -c | awk '{print "SIZE with", int($1 / 1048576), "MB"}'; echo "TIME pack with: $((SECONDS - began)) s"
began=$SECONDS; tar -cf - --exclude .build/repositories .build | gzip -1 | wc -c | awk '{print "SIZE without", int($1 / 1048576), "MB"}'; echo "TIME pack without: $((SECONDS - began)) s"
mv .build/repositories "$root/kept-repositories"
one without && check "without the folder" yes || check "without the folder" no
cmp -s "$root/with-list.txt" "$root/without-list.txt" && check "same tests listed" yes || check "same tests listed" no
grep -qE 'Fetching|Fetched|Cloning' "$root/without-list.log" "$root/without-tests.log" && check "nothing downloaded" no || check "nothing downloaded" yes
[ -z "$(ls -A .build/repositories 2> /dev/null)" ] && check "folder not made again" yes || check "folder not made again" no
rm -rf .build/repositories
mv "$root/kept-repositories" .build/repositories
echo "CHECKS: $ran ran, $failed failed"
exit $((failed > 0))
