import re, sys

for line in sys.stdin:
    line = re.sub(r"Bearer\s+\S+", "Bearer [left out]", line)
    line = re.sub(r"[A-Za-z0-9+/_\\-]{43}=", "[left out]", line)
    line = re.sub(r"[0-9A-Fa-f]{8}(-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}", "[id]", line)
    print(line.rstrip("\n")[:1500], flush=True)
