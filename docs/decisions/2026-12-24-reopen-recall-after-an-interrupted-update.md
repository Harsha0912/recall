# Reopen Recall after an interrupted update

December 24, 2026

`scripts/install.sh --update` asks Recall to quit, replaces it and opens it again. It opened Recall only after printing a line. If nobody read the output any more, as in `install.sh --update | head`, or the Terminal window was closed, the script ended there and Recall stayed closed. Nothing was recorded until somebody noticed.

From the request to quit until Recall is open again:

- No message can end the script. Progress messages go through `/bin/echo`, because bash 3.2 keeps a line it couldn't write and puts it into the next `$(...)`.
- The script remembers that Recall was running before it asks. If it's interrupted, it puts the previous app back if needed, waits up to 80 seconds for Recall to quit and opens it.
- Once the new app and its command are in place, an interruption no longer goes back. The script still opens Recall.
- While it puts things back and opens Recall, it ignores Control-C, a request to end and a closed window. That usually takes seconds. If Recall doesn't quit, it can take about two minutes.
- It opens Recall only if `pgrep` clearly finds none running. Two copies on one history would be worse than a closed one.

If `pgrep` itself fails, that doesn't count as closed. The script keeps trying while it waits for Recall to quit. If it still can't tell after 80 seconds, or at the start, it stops and replaces nothing.

A saved pause stays when Recall opens again.

**Not covered:** SIGKILL, a power cut, and a Recall that takes longer than 80 seconds to quit. If opening it or putting the previous app back fails, the script says so.
