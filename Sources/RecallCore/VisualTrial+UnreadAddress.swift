extension VisualTrial {
    public var unreadAddress: UnreadAddressPolicy {
        keepUnreadAddressLocally ? .keepLocalOnly : .leaveOut
    }
}
