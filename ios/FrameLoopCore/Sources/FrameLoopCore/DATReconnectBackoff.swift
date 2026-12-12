public enum DATReconnectBackoff {
    public static let maximumAttempts = 5

    public static func delayNanoseconds(forAttempt attempt: Int) -> UInt64? {
        guard (1...maximumAttempts).contains(attempt) else { return nil }
        return UInt64(1 << (attempt - 1)) * 1_000_000_000
    }
}
