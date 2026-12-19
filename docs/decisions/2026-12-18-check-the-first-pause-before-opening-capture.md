# Check the first pause again before creating capture sources

Recall asks for a pause when the welcome window opens. Opening the encrypted library takes time. While that happens a write can fail, a file can disappear, or a person can finish setup.

Check again after the library opens and before making any capture source. Accept a saved onboarding choice, or a readable, indefinite pause. Otherwise show a startup error and keep the existing retry action. A missing control file normally means default settings, which cannot establish a first-run pause. A timed pause can expire while the person is still deciding.

This leaves permission prompts, stored formats and recording choices after setup unchanged. The check applies on every attempt to start the app’s sources. It does not supervise later changes made after the sources are running.

A first-time user who resumes from a shortcut or Terminal while the library is opening can reach this check before completing setup. Recall cannot distinguish that from a missing first pause. It keeps capture stopped and offers Retry. Finish the welcome window or pause explicitly before retrying.
