# Uninstall deletes only what Recall made

`scripts/uninstall.sh` deletes history only when asked to. These rules decide what it may delete. If one of them isn't met, it stops before it closes Recall or removes anything, and says why. It looks again after its question. If something changed by then, for example because another Recall was started, the app is already gone, but the history stays.

**Only Recall's own files.** It goes through the data folder and compares each name with the ones Recall uses. `media` and `coverage` are read all the way down. If there is a name it doesn't know, it deletes nothing and shows up to five of them. A folder that isn't one of the two usual ones also needs a sign that Recall kept a history there, even if it's empty: `recall.db`, `recall.db-keys.lock` or `settings-mark.json`. Otherwise a mistyped folder would cost the keys of the real one. Then it removes the files one by one, those three last and `recall.db` at the very end, and the folder only once it is empty. If something is written meanwhile, it looks again, up to three times. A list of names has to be kept up to date: a new file in the data folder needs its name added to `is_recalls_own`. If that is forgotten, an uninstall stops and names it.

**Never a link, a git checkout, the home folder, or a folder that holds a usual data folder.** A path with `..` in it, a named folder that isn't there and one that can't be looked into stop it too, and so does another Recall that is running. Folders are compared as folders, not by how they are written.

**An empty value is a mistake, not a default.** That goes for `RECALL_DATA_DIR` and `HOME`, and for `--prefix` and `--bin-dir` without a folder.

**A Keychain service of its own needs a folder of its own.** With one of the two usual folders, or a folder inside one, nothing is deleted.

**Two histories, one set of keys.** The usual folders are `~/Library/Application Support/Recall` and `~/Recall`. If both may hold a history and `RECALL_DATA_DIR` doesn't name one, nothing is deleted and both are named. With one named, that one goes and the usual keys stay, as long as the other usual folder may hold a history. `RECALL_DATA_DIR` without a Keychain service keeps the keys, as before.

**The keys include what Cloud AI Apps saved,** `remote-authorization-` and an ID. The script asks the Keychain for items of Recall's service, deletes those with such a name and stops at the first other one. Only names are read, not the secrets. If something may be left, it says so. macOS's `security` also answers "not found" when its search itself fails, and then nothing is said.

**What it can't know**

- A history in a third folder isn't seen. If it uses the usual keys and the usual history is deleted with them, it can't be opened any more. The same goes for the usual service named together with a folder of one's own while neither usual folder holds a history.
- A named folder with a real history in it is deleted, whatever was meant.
- Files that somebody put into one of Recall's own subfolders go with it, except in `media` and `coverage`. There, a file that ends in `.enc` counts as Recall's.
- `--prefix` names the folder whose `Recall.app` is removed. The script doesn't check that this app is this Recall.
- If a run is cut off, some files are gone. The next run goes on as long as one of the three signs is left. If all three are gone and a named folder or its keys are still there, the next run stops. The person then has to delete the rest by hand.
- A Recall started with `swift run`, or a `recall` command that belongs to another copy, isn't seen beforehand.

**What it costs:** someone who keeps other files in the data folder has to move them out first. A linked data folder has to be named by its real place, and then the keys stay.

Tests: `InstallScriptTests.swift`. They run in a made-up home with a made-up Keychain. A guard blocks a command that would delete outside that home, or that names the usual Keychain service in a test that doesn't expect it, and the test fails. One test has to name that service, because an ordinary uninstall does. It runs only on GitHub's Macs, and first proves that `security` is the made-up command and that the home and data folder are its own. Another test keeps a full path to `security`, which the guard couldn't stop, out of the script.
