import Observation

/// 统一 withObservationTracking 的 onChange 重订阅流程。
@MainActor
final class ViewObservation {
    private let read: @MainActor () -> Void
    private let onChange: @MainActor () -> Void

    init(read: @escaping @MainActor () -> Void, onChange: @escaping @MainActor () -> Void) {
        self.read = read
        self.onChange = onChange
    }

    func start() {
        withObservationTracking({ [weak self] in
            self?.read()
        }, onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.onChange()
                self.start()
            }
        })
    }
}
