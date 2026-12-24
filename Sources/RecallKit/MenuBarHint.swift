public enum MenuBarHint {
    public static let whereToLook =
        "Look behind « in the menu bar: macOS moves icons there when the bar is full. "
        + "A full-screen app also hides the whole bar."

    public static let statusLine = "Menu bar: Recall's icon is not showing. " + whereToLook

    public static let welcomeLine =
        "Recall's menu bar icon is not showing right now. " + whereToLook
        + " If you can’t see it once Recall is recording, close this window and open Recall again. "
        + "The Recall button at the bottom of its search window opens the same menu."
}
