export RECALL_CLOUD_JOB=1
plans=(mac stop)
plan=${plans[$(((RUN - 1) % 2))]}
/usr/bin/python3 -B "$TOOLS/interrupt.py" "$plan" 24
exit $?
