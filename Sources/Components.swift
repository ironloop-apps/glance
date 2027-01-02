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

    /// `refreshable` hands its action down to everything on the page. Given a new one each time the page is
    /// worked out, all of it is updated, and an open menu there is rebuilt and loses the tap. This one stays the same.
    func pullToRefresh(_ action: @escaping @MainActor () async -> Void) -> some View { modifier(PullToRefresh(action: action)) }

    /// Binds ⌘R while this view is on screen.
    func refreshShortcut(_ action: @escaping () async -> Void) -> some View {
        modifier(ShortcutTrigger(title: "Refresh", key: "r", action: { Task { await action() } }))
    }

    /// Binds ⌘F while this view is on screen.
    func searchShortcut(_ active: Binding<Bool>) -> some View {
        modifier(ShortcutTrigger(title: "Search", key: "f", action: { active.wrappedValue = true }))
    }
}

private struct PullToRefresh: ViewModifier {
    let action: @MainActor () async -> Void
    @State private var newest = Newest()

    func body(content: Content) -> some View {
        newest.action = action
        return content.modifier(Held(newest: newest))
    }

    /// Not observed: what a pull does is only asked for when it is pulled.
    @MainActor
    private final class Newest {
        var action: @MainActor () async -> Void = {}
        nonisolated init() {}
    }

    private struct Held: ViewModifier {
        let newest: Newest

        func body(content: Content) -> some View {
            content.refreshable { await newest.action() }
        }
    }
}

private struct ShortcutTrigger: ViewModifier {
    let title: String
    let key: KeyEquivalent
    let action: () -> Void
    @State private var active = false

    func body(content: Content) -> some View {
        content
            .onAppear { active = true }
            .onDisappear { active = false }
            .background {
                if active {
                    Button(title, action: action)
                        .keyboardShortcut(key, modifiers: .command)
                        .opacity(0)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
    }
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

/// A white symbol on a coloured tile, as in Apple's Settings: each area has its own colour
/// everywhere. Orange and red are left for warnings and failures.
struct AreaIcon: View {
    let symbol: String
    let color: Color
    /// Its side at the usual text size.
    var full: CGFloat = 30

    @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1

    var body: some View {
        let size = full * min(scale, 1.47)
        Image(systemName: symbol)
            .font(.system(size: size * 0.5, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(color.gradient, in: .rect(cornerRadius: size * 0.27))
            .accessibilityHidden(true)
    }
}

enum AreaColor {
    static let services = Color.blue
    static let backups = Color.green
    static let server = Color.indigo
    static let renewals = Color.pink
    static let ai = Color.purple
    static let apps = Color.cyan
    static let checkup = Color.teal
    static let books = Color.orange
    static let shopping = Color.mint
    static let photos = Color.pink

    /// From a group's or an action's own words, since the server sends no colours.
    static func of(_ text: String) -> Color {
        let text = text.lowercased()
        let rules: [(String, Color)] = [
            ("backup", backups), ("back up", backups), ("filter", server), ("dns", server), ("adguard", server),
            ("media", ai), ("recommend", ai), ("restart", renewals), ("check", .teal), ("update", services),
            ("app", apps), ("maint", .brown), ("wake", .mint),
        ]
        return rules.first { text.contains($0.0) }?.1 ?? services
    }

    /// Always the same one for the same name.
    static func pick(_ name: String) -> Color {
        let all: [Color] = [.blue, .purple, .pink, .teal, .indigo, .green, .brown]
        return all[name.unicodeScalars.reduce(0) { $0 + Int($1.value) } % all.count]
    }
}

/// Icon, title, detail and something on the trailing edge.
struct InfoRow<Trailing: View>: View {
    let icon: String
    var iconStyle: AnyShapeStyle = AnyShapeStyle(.secondary)
    /// The area this row belongs to; its icon then sits on a tile of that colour.
    var area: Color?
    let title: String
    var emphasized = false
    let detail: String
    @ViewBuilder let trailing: Trailing

    @ScaledMetric(relativeTo: .body) private var iconWidth: CGFloat = 30

    var body: some View {
        HStack(spacing: 13) {
            if let area {
                AreaIcon(symbol: icon, color: area)
            } else {
                Image(systemName: icon)
                    .font(.title3)
                    .foregroundStyle(iconStyle)
                    .frame(width: min(iconWidth, 44))
                    .accessibilityHidden(true)
            }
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

/// A labelled bar in its area's colour, until it is nearly full: then it warns.
struct Meter: View {
    let label: String
    let fraction: Double
    let value: String
    var tint: Color = AreaColor.server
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
            ("backup", "externaldrive.fill"), ("back up", "externaldrive.fill"),
            ("restart", "arrow.clockwise"), ("build", "hammer.fill"), ("clean", "trash.fill"),
            ("disk", "internaldrive.fill"), ("sync", "arrow.triangle.2.circlepath"),
            ("refresh", "arrow.triangle.2.circlepath"), ("update", "arrow.down.circle.fill"),
            ("security", "lock.shield.fill"), ("check", "stethoscope"), ("down", "stethoscope"),
        ]
        return rules.first { text.contains($0.0) }?.1 ?? "bolt.fill"
    }
}

extension HomelabAction {
    var color: Color { AreaColor.of((group ?? "") + " " + label) }
}

extension ActionGroup {
    var color: Color { isApps ? AreaColor.apps : AreaColor.of(name) }

    var symbol: String {
        let text = name.lowercased()
        let rules: [(String, String)] = [
            ("restart", "arrow.clockwise"), ("check", "stethoscope"), ("backup", "externaldrive.fill"),
            ("filter", "shield.fill"), ("dns", "shield.fill"), ("media", "play.rectangle.fill"),
            ("update", "arrow.down.circle.fill"), ("app", "square.grid.2x2.fill"), ("maint", "wrench.and.screwdriver.fill"),
        ]
        return rules.first { text.contains($0.0) }?.1 ?? "bolt.fill"
    }
}
