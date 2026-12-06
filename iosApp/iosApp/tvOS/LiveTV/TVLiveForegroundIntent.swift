#if os(tvOS) || KYRO_SMART_STREAM_HOST_CHECKS
/// A one-shot resume ticket, for the generation that was just detached. Retunes, dismissal and
/// other playback invalidate it. A viewer pause never earns a ticket.
struct TVLiveForegroundIntent {
    private var generation: Int?

    mutating func park(generation: Int, wasRequestedToPlay: Bool) {
        self.generation = wasRequestedToPlay ? generation : nil
    }

    mutating func invalidate() { generation = nil }

    mutating func consume(generation: Int) -> Bool {
        defer { invalidate() }
        return self.generation == generation
    }
}
#endif
