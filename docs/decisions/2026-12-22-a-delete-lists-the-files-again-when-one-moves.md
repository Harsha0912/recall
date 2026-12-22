# A delete lists the files again when one moves

A delete lists every media file before it removes waiting recordings. If another Recall process renamed or removed a file between listing its folder and looking at the file, the whole delete stopped with "No such file or directory" and was undone. Nothing was half deleted, but the person had to try again.

The delete now throws the list away and starts again from the media folder, at most 5 times. After that it fails with the same error as before. Only a missing file or folder is tried again; any other error still stops the delete at once.

It starts over completely because the file may only have moved. Skipping it, or listing just its folder again, could miss a recording that went to a folder already listed, and a delete must never report success while such a recording is left. For the same reason a media folder that disappears during the listing is an error. Only a media folder that was missing from the start means there is nothing to delete.

One case is not noticed, as before: a file that moves from a folder not listed yet into one already listed is never missing, so nothing is tried again. Recall itself only renames media inside one folder.

The listing runs inside the database transaction, so other saves wait for it. There is no pause between tries, and the limit is small because each try reads every file's details again.
