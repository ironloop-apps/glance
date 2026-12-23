import SwiftUI
import UIKit

/// A rounded surface on the grouped background, for the screens that are not lists.
struct Card<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 26))
    }
}

/// Says that a list is from before the connection went, and why.
struct StaleNote: View {
    let why: String

    init(_ why: String) { self.why = why }

    var body: some View {
        Section {
            Label("Not updated: \(why)", systemImage: "wifi.slash").font(.subheadline).foregroundStyle(.secondary)
        }
    }
}

struct SectionTitle: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.title3.weight(.semibold))
            .accessibilityAddTraits(.isHeader)
            .padding(.horizontal, 4)
            .padding(.top, 12)
    }
}

extension View {
    /// Only an iPad on its side without the sidebar is wide enough to need this; anywhere else
    /// a margin of its own would leave the list out of line with its title.
    func readableList() -> some View { modifier(ReadableList()) }
}

extension CGFloat {
    /// The most a page spreads over.
    static let readable: CGFloat = 1060
}

private struct ReadableList: ViewModifier {
    @State private var width: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .contentMargins(.horizontal, width > 1100 ? (width - .readable) / 2 : nil, for: .scrollContent)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }
}

/// Dims on touch, like a list row, without tinting its content.
struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.5 : 1)
    }
}

/// Shows that it is trying, since the message above it only changes with the answer.
struct RetryButton: View {
    let action: () async -> Void
    @State private var busy = false

    var body: some View {
        Button {
            busy = true
            Task {
                await action()
                busy = false
            }
        } label: {
            // the same width either way
            Text("Retry").opacity(busy ? 0 : 1).overlay { if busy { ProgressView() } }
        }
        .disabled(busy)
    }
}

/// The top of a list that could not be loaded.
struct LoadFailure: View {
    let message: String
    let retry: () async -> Void

    init(_ message: String, retry: @escaping () async -> Void) {
        self.message = message
        self.retry = retry
    }

    var body: some View {
        Section {
            Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            RetryButton(action: retry)
        }
    }
}

/// Icon, title, detail and something on the trailing edge.
struct InfoRow<Trailing: View>: View {
    let icon: String
    var iconStyle: AnyShapeStyle = AnyShapeStyle(.secondary)
    let title: String
    var emphasized = false
    let detail: String
    @ViewBuilder let trailing: Trailing

    @ScaledMetric(relativeTo: .body) private var iconWidth: CGFloat = 30

    var body: some View {
        HStack(spacing: 13) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(iconStyle)
                .frame(width: min(iconWidth, 44))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .fontWeight(emphasized ? .semibold : .regular)
                    .foregroundStyle(.primary)
                if !detail.isEmpty {
                    Text(detail).font(.subheadline).foregroundStyle(.secondary)
                }
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            trailing
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
        .contentShape(.rect)
    }
}

struct Chevron: View {
    var body: some View {
        Image(systemName: "chevron.forward")
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.tertiary)
            .accessibilityHidden(true)
    }
}

/// Two texts at the edges of a line, or stacked when large type leaves no room.
struct EdgePair: View {
    let leading: String
    let trailing: String

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                Text(leading)
                Spacer(minLength: 0)
                Text(trailing).foregroundStyle(.secondary).monospacedDigit()
            }
            VStack(alignment: .leading) {
                Text(leading)
                Text(trailing).foregroundStyle(.secondary).monospacedDigit()
            }
        }
    }
}

/// A labelled bar. Quiet until it is nearly full, since colour means "look here".
struct Meter: View {
    let label: String
    let fraction: Double
    let value: String
    var tint: Color = Color(.systemGray)
    var warnAt = 0.9
    var criticalAt = 0.97

    private var color: Color {
        if fraction >= criticalAt { return .red }
        return fraction >= warnAt ? .orange : tint
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            EdgePair(leading: label, trailing: value)
            ProgressView(value: min(max(fraction, 0), 1)).tint(color)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(value)
    }
}

extension HomelabAction {
    /// The server sends no icons, so they come from what the action is about.
    var symbol: String {
        let text = (id + " " + label).lowercased()
        let rules: [(String, String)] = [
            ("pause", "pause.fill"), ("resume", "play.fill"), ("wake", "power"),
            ("backup", "externaldrive"), ("back up", "externaldrive"),
            ("restart", "arrow.clockwise"), ("build", "hammer"), ("clean", "trash"),
            ("disk", "internaldrive"), ("sync", "arrow.triangle.2.circlepath"),
            ("refresh", "arrow.triangle.2.circlepath"), ("update", "arrow.down.circle"),
            ("security", "lock.shield"), ("check", "stethoscope"), ("down", "stethoscope"),
        ]
        return rules.first { text.contains($0.0) }?.1 ?? "bolt"
    }
}

extension ActionGroup {
    var symbol: String {
        let text = name.lowercased()
        let rules: [(String, String)] = [
            ("restart", "arrow.clockwise"), ("check", "stethoscope"), ("backup", "externaldrive"),
            ("filter", "shield"), ("dns", "shield"), ("media", "play.rectangle"),
            ("update", "arrow.down.circle"), ("app", "square.grid.2x2"), ("maint", "wrench.and.screwdriver"),
        ]
        return rules.first { text.contains($0.0) }?.1 ?? "bolt"
    }
}
