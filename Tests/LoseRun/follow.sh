#!/bin/bash
work=$1
end=$(($(date +%s) + $2))
while [ "$(date +%s)" -lt "$end" ] && ! grep -q '^LOSE FINISHED' "$work/main.log" 2>/dev/null; do
    tmux -L lose has-session -t lose 2>/dev/null || break
    sleep 5
done
sleep 1
seen=$(cat "$work/.seen" 2>/dev/null || echo 0)
tail -n +"$((seen + 1))" "$work/main.log" | cut -c1-1900 | awk '{ size += length($0) + 1; if (size > 20000) exit; print }' > "$work/.piece"
cat "$work/.piece"
seen=$((seen + $(wc -l < "$work/.piece")))
echo "$seen" > "$work/.seen"
if [ "$(wc -l < "$work/main.log" | tr -d ' ')" -gt "$seen" ]; then echo "FOLLOW AGAIN $(date +%s)"; exit 0; fi
over() {
    echo "ALL RESULTS AGAIN"
    grep -E '^(START|BUILT|TOOLS|PLAN|PART|PROBLEMS|LOSE)|RESULT|IMAGE|CHECK TOOL|BROKEN|RESTORE|SPACE|FILLED|SECOND COPY|NEW WHILE|NO OLDER' "$work/main.log" | cut -c1-420 | head -c 24000
    echo
    tail -2 "$work/main.log" | cut -c1-200
}
if grep -q '^LOSE FINISHED' "$work/main.log"; then over; echo "FOLLOW DONE"; elif ! tmux -L lose has-session -t lose 2>/dev/null; then over; echo "LOSE DIED"; echo "FOLLOW DONE"; else echo "FOLLOW AGAIN $(date +%s)"; fi
