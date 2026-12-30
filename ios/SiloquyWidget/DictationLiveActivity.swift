import ActivityKit
import WidgetKit
import SwiftUI
import AppIntents

struct DictationLiveActivity: Widget {
    typealias Context = ActivityViewContext<DictationActivityAttributes>
    private let ember = Color(red: 1, green: 0.48, blue: 0.28)

    var body: some WidgetConfiguration {
        ActivityConfiguration(for: DictationActivityAttributes.self) { context in
            HStack(spacing: 12) {
                symbol(context).font(.title2)
                if let start = context.state.recordingStart {
                    VStack(alignment: .leading) {
                        Text("Siloquy").font(.headline).lineLimit(1).minimumScaleFactor(0.75)
                        if context.state.nearingLimit == true {
                            Text("Saving to History soon").font(.caption).foregroundStyle(ember)
                        }
                    }
                    Spacer(minLength: 0)
                    timer(start).font(.body).layoutPriority(1)
                    stop(context)
                } else {
                    VStack(alignment: .leading) {
                        Text("Siloquy").font(.headline)
                        Text(context.state.stage.rawValue).font(.subheadline)
                    }
                    Spacer(minLength: 0)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .foregroundStyle(.white)
            .activityBackgroundTint(Color(red: 0.13, green: 0.11, blue: 0.10))
            .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 8) {
                        symbol(context).font(.title3)
                        if let start = context.state.recordingStart {
                            timer(start).font(.subheadline)
                            if let badge = context.attributes.languageBadge {
                                Text(badge).font(.caption.weight(.semibold)).foregroundStyle(ember)
                                    .fixedSize().accessibilityLabel("Language, \(badge)")
                            }
                        }
                    }
                    .frame(minHeight: 44)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if context.state.recordingStart != nil {
                        stop(context)
                    } else {
                        Text(context.state.stage.rawValue)
                            .font(.subheadline)
                            .multilineTextAlignment(.trailing)
                            .frame(minHeight: 44)
                            .dynamicIsland(verticalPlacement: .belowIfTooWide)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    if context.state.nearingLimit == true {
                        Text("Saving to History at \(NanoRecordingLimit.stopTime)").font(.caption).foregroundStyle(ember)
                    }
                }
            } compactLeading: {
                symbol(context)
            } compactTrailing: {
                if let start = context.state.recordingStart { timer(start).font(.caption).frame(width: 52) }
                else { Text(context.state.stage.rawValue).font(.caption2).lineLimit(1).minimumScaleFactor(0.7) }
            } minimal: { symbol(context) }
            .keylineTint(ember)
        }
    }

    private func timer(_ start: Date) -> some View {
        Text(start, style: .timer).monospacedDigit().lineLimit(1).minimumScaleFactor(0.75)
            .frame(maxWidth: 64, alignment: .leading)
    }

    private func symbol(_ context: Context) -> some View {
        let icon: String = switch context.state.stage {
        case .recording: "waveform"
        case .starting, .transcribing, .refining: "ellipsis"
        case .handoff: "arrow.right"
        case .saved: "tray.and.arrow.down"
        case .ready, .original: "checkmark"
        default: "exclamationmark.circle"
        }
        return Image(systemName: icon).foregroundStyle(ember).accessibilityLabel(context.state.stage.rawValue)
    }

    private func stop(_ context: Context) -> some View {
        Button(intent: StopDictationIntent(id: context.attributes.sessionID)) {
            Image(systemName: "stop.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(ember)
                .frame(width: 34, height: 34)
                .background(ember.opacity(0.16), in: Circle())
                .frame(width: 44, height: 44)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Stop and save to History")
        .accessibilityHint("Leaves the clipboard unchanged. To copy instead, press the Action Button while recording.")
    }
}
