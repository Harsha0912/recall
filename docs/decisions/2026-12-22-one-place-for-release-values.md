# Keep the release's four values in one file

The version, the oldest macOS, the public update key and the Google Drive choice all end up inside the signed app. They used to come from a Swift file, a fixed line in the build script, a variable typed at build time, and whether this Mac happened to have a Google client file. It was easy to get one wrong and hard to see it afterwards.

They're now in `scripts/release-values.sh`, so they're reviewed like any other change, and the release is built from that commit. The build prints them.

- **The version is also in `RecallVersion.swift`,** because the code needs it. A check in CI and in the build refuses two different versions.
- **The public update key can be public.** The private one stays in the Keychain of the Mac that signs updates. An empty key stops a shipping build, and so does a made-up one: a real key is random bytes, so a key made of plain text or a few repeated bytes is refused.
- **Nothing ships by accident.** `RELEASE_DECIDED` is `no` until all four values are final, and a shipping build stops until then. The release step compares the finished app with the file once more.
- **Google Drive is off unless the file says on.** Before, a client file on the Mac was enough to put its details in a shipping build, and only the release step refused it. With **on** and no client, the build stops.
- **Practice builds** can still pass their own key and address, and the build says so. The release step takes one only with `--practice`.
