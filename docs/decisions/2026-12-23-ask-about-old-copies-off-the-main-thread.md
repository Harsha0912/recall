# Ask about old copies off the main thread

About every 30 seconds Recall asks its history whether an old copy still has to be removed. While the last answer is yes, Recall holds back the updates it installs while it runs.

That question ran on the main thread and had to wait until nothing else in Recall was using the history. A large delete or the one-time cleanup of free pages can hold the history for a long time, and the app stood still meanwhile.

Now the question has its own thread, and only one is open at a time. If a delete or an automatic cleanup in the app starts or ends before the answer comes, Recall drops the answer and asks again. It also drops the answer if the history was closed or opened again meanwhile. So an old "nothing to remove" can't replace a newer "still to remove". If the history can't answer, that counts as "still to remove", as before.

While a question waits, Recall keeps the last answer. Delete Recent, automatic cleanup and running backups hold back signed updates by themselves.

Skipping the question while Recall itself deletes would be simpler. It would not cover the free page cleanup, or a save that waits for another program.

Two places still ask on the main thread: opening the history, and a test build with an update trial, which needs the answer before its next step.
