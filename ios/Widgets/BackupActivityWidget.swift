import ActivityKit
import MatKit
import SwiftUI
import WidgetKit

/// The backup in the Dynamic Island and on the lock screen (`BackupActivityAttributes`, started and updated by the app).
struct BackupActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: BackupActivityAttributes.self) { context in
            BackupActivityLockView(name: context.attributes.name, state: context.state.shown(isStale: context.isStale))
                .activityBackgroundTint(nil)
                .widgetURL(URL(string: "matphoto://backup"))
        } dynamicIsland: { context in
            let state = context.state.shown(isStale: context.isStale)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 8) {
                        BackupActivityRing(state: state, size: 36, line: 3.5)
                        Text(context.attributes.name)
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                    }
                    .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text(state.percent)
                        .font(.title2.weight(.bold).monospacedDigit())
                        .foregroundStyle(state.tint)
                        .padding(.trailing, 4)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(state.title)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        ProgressView(value: state.fraction)
                            .tint(state.tint)
                        BackupActivityLines(state: state)
                    }
                    .padding(.horizontal, 4)
                }
            } compactLeading: {
                BackupActivityRing(state: state, size: 22, line: 2.5)
            } compactTrailing: {
                Text(state.percent)
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(state.tint)
            } minimal: {
                BackupActivityRing(state: state, size: 22, line: 2.5)
            }
            .keylineTint(state.tint)
            .widgetURL(URL(string: "matphoto://backup"))
        }
    }
}
