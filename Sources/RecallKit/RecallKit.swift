/// Shared wiring for the menu bar app and the `recall` CLI.
///
/// The capture branch adds `CapturePipeline` here. It takes a snapshot from
/// RecallScreen, drops it if the exclusion list says so, runs the redactor,
/// and saves the result with RecallStorage. Putting that order in one place
/// means the app and the CLI cannot drift apart.
public enum RecallKit {}
