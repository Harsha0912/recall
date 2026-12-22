import collections, re, sys

inclusive, leaf, stack, on, total = collections.Counter(), collections.Counter(), [], False, 0
for line in open(sys.argv[1], errors="replace"):
    if line.startswith("Call graph"):
        on = True
        continue
    if line.startswith("Total number in stack"):
        break
    if not on:
        continue
    m = re.match(r"^([ +!:|]*)(\d+) (.*?)  \(in ([^)]*)\)", line)
    if not m:
        continue
    depth, count, name, where = len(m[1]), int(m[2]), m[3], m[4]
    while stack and stack[-1][0] >= depth:
        stack.pop()
    if not any(s[1] == name for s in stack):
        inclusive[(name, where)] += count
    stack.append((depth, name))
    total = max(total, count)
print("SAMPLES", total)
for (name, where), count in inclusive.most_common(400):
    if where in ("PerfHunt", "SQLCipher") or "contains" in name or "firstRange" in name or "Regex" in name:
        if count * 50 >= total:
            print("HOT\t%.0f%%\t%s\t%s" % (100 * count / max(total, 1), where, name[:170]))
