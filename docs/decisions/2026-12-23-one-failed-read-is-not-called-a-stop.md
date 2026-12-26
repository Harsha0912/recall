# One failed read is not called a stop

December 23, 2026

When one read of the screen's text failed, the icon's tooltip said "Recall stopped", although sound and video are recorded separately and could still be running. Now it says "Recall couldn't save the screen's text" with the same reason as before.

"Recall stopped" stays for everything that keeps Recall from starting, such as a database that can't be opened or a setting it can't read, for a lost database, and for the last cleanup before quitting.
