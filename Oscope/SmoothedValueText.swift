import SwiftUI

struct SmoothedValueText: View {
    private let value: Double
    private let alpha: Double
    private let sourceKey: AnyHashable?
    private let formatter: (Double) -> String
    private let updateInterval: TimeInterval = 1.0 / 60.0
    private let completionThreshold: Double = 0.001

    @State private var displayedValue: Double?
    @State private var targetValue: Double = 0.0
    @State private var smoothingTimer: Timer?
    @State private var lastSourceKey: AnyHashable?

    init(
        _ value: Double,
        alpha: Double = 0.22,
        sourceKey: AnyHashable? = nil,
        formatter: @escaping (Double) -> String
    ) {
        self.value = value
        self.alpha = alpha
        self.sourceKey = sourceKey
        self.formatter = formatter
    }

    var body: some View {
        Text(formatter(displayedValue ?? value))
            .onAppear {
                resetDisplayValue(to: value)
            }
            .onDisappear {
                stopSmoothingTimer()
            }
            .onChange(of: sourceKey) { _, _ in
                guard sourceKey != lastSourceKey else { return }
                resetDisplayValue(to: value)
            }
            .onChange(of: value) { _, newValue in
                targetValue = newValue
                if displayedValue == nil {
                    displayedValue = newValue
                    lastSourceKey = sourceKey
                }
                startSmoothingTimerIfNeeded()
            }
    }

    private func resetDisplayValue(to newValue: Double) {
        stopSmoothingTimer()
        displayedValue = newValue
        targetValue = newValue
        lastSourceKey = sourceKey
    }

    private func startSmoothingTimerIfNeeded() {
        guard smoothingTimer == nil else { return }

        let timer = Timer.scheduledTimer(withTimeInterval: updateInterval, repeats: true) { _ in
            tickSmoothing()
        }
        RunLoop.main.add(timer, forMode: .common)
        smoothingTimer = timer
    }

    private func stopSmoothingTimer() {
        smoothingTimer?.invalidate()
        smoothingTimer = nil
    }

    private func tickSmoothing() {
        guard let current = displayedValue else {
            displayedValue = targetValue
            stopSmoothingTimer()
            return
        }

        let delta = targetValue - current
        if abs(delta) <= completionThreshold {
            displayedValue = targetValue
            stopSmoothingTimer()
            return
        }

        displayedValue = current + delta * alpha
    }
}
