import datetime, json, sys
try:
    s = json.load(open(sys.argv[1]))
except (OSError, ValueError):
    print(sys.argv[2], "s", "- no status file"); sys.exit()
at = lambda k: (datetime.datetime.now(datetime.timezone.utc) - datetime.datetime.fromisoformat(s[k].replace("Z", "+00:00"))).total_seconds() if s.get(k) else None
age = at("writtenAt")
fresh = "fresh" if age <= 120 else "OLD: today's recall status says not running"
looked = at("lastCaptureAt")
line = "recall status shows no capture since" if looked is not None and looked - age > 30 else "no word about the last look"
print(sys.argv[2], "s", f"written-{age:.0f}s-ago", s["state"], "|", s.get("message"), "|", fresh, "|", line)
