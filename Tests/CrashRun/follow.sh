#!/bin/bash
work=$1
end=$(($(date +%s) + $2))
while [ "$(date +%s)" -lt "$end" ] && ! grep -q '^HOUR FINISHED' "$work/main.log" 2>/dev/null; do
    tmux -L hour has-session -t hour 2>/dev/null || break
    sleep 5
done
sleep 1
seen=$(cat "$work/.seen" 2>/dev/null || echo 0)
tail -n +"$((seen + 1))" "$work/main.log" | cut -c1-1900 | awk '{ size += length($0) + 1; if (size > 20000) exit; print }' > "$work/.piece"
cat "$work/.piece"
seen=$((seen + $(wc -l < "$work/.piece")))
echo "$seen" > "$work/.seen"
if [ "$(wc -l < "$work/main.log" | tr -d ' ')" -gt "$seen" ] || { [ -s "$work/.piece" ] && grep -q '^HOUR FINISHED' "$work/.piece"; }; then echo "FOLLOW AGAIN $(date +%s)"; exit 0; fi
if grep -q '^HOUR FINISHED' "$work/main.log"; then echo "WHOLE RESULT"; cut -c1-900 "$work/main.log" | tail -c 24000; echo "FOLLOW DONE"; elif ! tmux -L hour has-session -t hour 2>/dev/null; then echo "HOUR DIED"; echo "FOLLOW DONE"; else echo "FOLLOW AGAIN $(date +%s)"; fi
