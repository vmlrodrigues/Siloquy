import SwiftUI

/// Keep the same footprint and elapsed clock across stages. A nil value
/// gives the bar indeterminate motion when there is no useful percentage.
struct ParakeetDownloadProgress: View {
    let status: FluidAudioDownloadStatus

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 7) {
                Text(status.message)
                if let fraction = status.transferFraction {
                    Text(fraction < 0.01 ? "<1%" : fraction.formatted(.percent.precision(.fractionLength(0)).rounded(rule: .down)))
                }
                Spacer(minLength: 0)
                Text("Elapsed \(status.startedAt, style: .timer)")
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
            .accessibilityElement(children: .combine)
            ProgressView(value: status.transferFraction)
                .progressViewStyle(.linear)
                .tint(.siloquyAccent)
                .accessibilityHidden(true)
        }
        .font(.system(size: 12, weight: .medium))
        .monospacedDigit()
    }
}
