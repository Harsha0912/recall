#!/bin/bash
work=$1
end=$(($(date +%s) + $2))
while [ "$(date +%s)" -lt "$end" ] && ! grep -q '^STRANGER FINISHED' "$work/main.log" 2>/dev/null; do
    tmux -L stranger has-session -t stranger 2>/dev/null || break
    sleep 3
done
sleep 1
seen=$(cat "$work/.seen" 2>/dev/null || echo 0)
tail -n +"$((seen + 1))" "$work/main.log" | cut -c1-1900 | awk '{ size += length($0) + 1; if (size > 18000) exit; print }' > "$work/.piece"
cat "$work/.piece"
seen=$((seen + $(wc -l < "$work/.piece")))
echo "$seen" > "$work/.seen"
if [ "$(wc -l < "$work/main.log" | tr -d ' ')" -gt "$seen" ]; then echo "FOLLOW AGAIN $(date +%s)"; exit 0; fi
over() {
    echo "ALL RESULTS AGAIN"
    grep -E '^(START|HEAD|ACCESS|FAILED|CASE|SAY|TIME|CHECK_EXIT|STRANGER)' "$work/main.log" | cut -c1-420 | head -c 24000
    echo
}
if grep -q '^STRANGER FINISHED' "$work/main.log"; then over; echo "FOLLOW DONE"
elif ! tmux -L stranger has-session -t stranger 2>/dev/null; then over; echo "STRANGER DIED"; echo "FOLLOW DONE"
else echo "FOLLOW AGAIN $(date +%s)"; fi
