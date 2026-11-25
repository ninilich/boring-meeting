import Combine
import Foundation

/// Feeds the level bars. Subscribes to the input-level publisher only while `setActive(true)` (panel visible and
/// recording), throttled to 100 ms, so a hidden or idle panel costs nothing.
@MainActor
final class CompactLevelModel: ObservableObject {
    /// 0...1, already normalized.
    @Published private(set) var level: Double = 0

    private let source: AnyPublisher<Float, Never>
    private var subscription: AnyCancellable?

    init(source: AnyPublisher<Float, Never>) {
        self.source = source
    }

    var isSubscribed: Bool { subscription != nil }

    func setActive(_ active: Bool) {
        if active {
            guard subscription == nil else { return }
            subscription = source
                .throttle(for: .milliseconds(100), scheduler: DispatchQueue.main, latest: true)
                .map(LevelMeter.normalized)
                .sink { [weak self] value in self?.level = value }
        } else {
            subscription?.cancel()
            subscription = nil
            level = 0
        }
    }
}
