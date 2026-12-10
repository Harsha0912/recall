public protocol WindowEventWatch: AnyObject, Sendable {
    func start(onEvent: @escaping @Sendable () -> Void)
    func stop()
}
