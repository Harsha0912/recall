#!/bin/bash
work=$1
end=$(($(date +%s) + $2))
while [ "$(date +%s)" -lt "$end" ] && ! grep -q '^HOUR FINISHED' "$work/main.log" 2>/dev/null; do
    tmux -L hour has-session -t hour 2>/dev/null || break
    sleep 5
done
sleep 1
seen=$(cat "$work/.seen" 2>/dev/null || echo 0)
total=$(wc -l < "$work/main.log" | tr -d ' ')
[ "$total" -gt "$seen" ] && sed -n "$((seen + 1)),${total}p" "$work/main.log" | cut -c1-1900
echo "$total" > "$work/.seen"
if grep -q '^HOUR FINISHED' "$work/main.log"; then echo "FOLLOW DONE"; elif ! tmux -L hour has-session -t hour 2>/dev/null; then echo "HOUR DIED"; echo "FOLLOW DONE"; else echo "FOLLOW AGAIN $(date +%s)"; fi
