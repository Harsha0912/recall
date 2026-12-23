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
told=$(cat "$work/.told" 2>/dev/null || echo 0)
/usr/bin/tail -n +$((told + 1)) "$work/main.log" | /usr/bin/head -n "$(($(wc -l < "$work/main.log") - told))" 2>/dev/null | /usr/bin/head -n 20 | /usr/bin/cut -c1-1900 > "$work/.new"
echo "NEW LINES FROM $((told + 1))"
cat "$work/.new"
echo "NEW LINES END"
next=$((wait * 3 / 2))
[ "$next" -gt 600 ] && next=600
lost=$(tail -1 "$work/.aborted" 2>/dev/null || echo 0)
[ $(($(date +%s) - ${lost:-0})) -lt 1800 ] && [ "$next" -gt 80 ] && next=80
echo "$next" > "$work/.wait"
echo $((told + $(wc -l < "$work/.new"))) > "$work/.told"
rm -f "$work/.open"
echo "LOOKED for $wait s, aborted so far $(wc -l < "$work/.aborted" 2>/dev/null | tr -d ' '), log lines $(wc -l < "$work/main.log" | tr -d ' ')"
if ended; then
    /usr/bin/cut -c1-1900 "$work/main.log" > "$work/.whole"
    echo "LOOK DONE, NOW PRINT PARTS 1 TO $((($(wc -c < "$work/.whole") + 17999) / 18000))"
else
    echo "LOOK AGAIN"
fi
