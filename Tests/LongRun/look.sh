#!/bin/bash
work=$1
if [ "${2:-}" != "" ]; then
    size=18000
    /usr/bin/cut -c1-1900 "$work/main.log" > "$work/.whole"
    parts=$((($(wc -c < "$work/.whole") + size - 1) / size))
    echo "PART $2 OF $parts"
    /usr/bin/tail -c +$((($2 - 1) * size + 1)) "$work/.whole" | /usr/bin/head -c $size
    echo
    echo "PART $2 END"
    exit 0
fi
wait=$(cat "$work/.wait" 2>/dev/null || echo 45)
[ -e "$work/.open" ] && { wait=45; echo "$(date +%s)" >> "$work/.aborted"; }
touch "$work/.open"
ended() { grep -q '^LONG FINISHED' "$work/main.log" 2>/dev/null || ! tmux -L long has-session -t long 2>/dev/null; }
end=$(($(date +%s) + wait))
while [ "$(date +%s)" -lt "$end" ] && ! ended; do sleep 3; done
lines=$(grep -c '^TEN' "$work/main.log")
told=$(cat "$work/.told" 2>/dev/null || echo 0)
if [ "$lines" -gt "$told" ]; then
    grep '^TEN' "$work/main.log" | tail -1 | cut -c1-900
    echo "$lines" > "$work/.told"
fi
grep -E '^(RECALL ENDED|NOT RECORDING|INTERIM|LOST)' "$work/main.log" | tail -2 | cut -c1-300
next=$((wait * 3 / 2))
[ "$next" -gt 600 ] && next=600
lost=$(tail -1 "$work/.aborted" 2>/dev/null || echo 0)
[ $(($(date +%s) - ${lost:-0})) -lt 1800 ] && [ "$next" -gt 80 ] && next=80
echo "$next" > "$work/.wait"
rm -f "$work/.open"
echo "LOOKED for $wait s, aborted so far $(wc -l < "$work/.aborted" 2>/dev/null | tr -d ' '), log lines $(wc -l < "$work/main.log" | tr -d ' ')"
if ended; then
    /usr/bin/cut -c1-1900 "$work/main.log" > "$work/.whole"
    echo "LOOK DONE, NOW PRINT PARTS 1 TO $((($(wc -c < "$work/.whole") + 17999) / 18000))"
else
    echo "LOOK AGAIN"
fi
