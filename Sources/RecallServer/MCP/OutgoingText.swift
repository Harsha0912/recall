public enum OutgoingText {
    public static func shown(_ text: String) -> String {
        MCPTools.outgoing(text)
    }

    public static func snippet(_ text: String) -> String {
        MCPTools.outgoingSnippet(text)
    }
}
