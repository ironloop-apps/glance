import PhotosUI
import SwiftUI

/// "Should I buy this?": ask about a product, and everything asked before.
struct BuySheet: View {
    let store: BuyStore
    @Binding var path: [BuyPlace]

    @Environment(\.dismiss) private var dismiss
    @State private var draft = ""
    @State private var picked: PhotosPickerItem?
    @FocusState private var focused: Bool

    private var words: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if store.unsupported {
                    ContentUnavailableView("Not on this server yet", systemImage: "cart",
                                           description: Text("The server does not look up products yet."))
                } else {
                    page
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Should I Buy This?")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } } }
            .navigationDestination(for: BuyPlace.self) { place in
                switch place {
                case .check(let id): BuyCheckPage(store: store, id: id)
                case .things: ThingsPage(store: store)
                }
            }
        }
        // The answer is something to read, and fills more than a form does on iPad.
        .presentationSizing(.page)
        // What was refused here says nothing about the page that opens next.
        .onChange(of: path) { store.refusal = nil }
        .task(id: store.working) { await store.follow() }
        .onChange(of: picked) { _, item in
            guard let item else { return }
            picked = nil
            Task {
                guard let data = try? await item.loadTransferable(type: Data.self) else {
                    return store.refusal = "This picture couldn't be opened."
                }
                await ask(picture: data)
            }
        }
        .onDisappear { store.refusal = nil }
    }

    private var page: some View {
        List {
            Section {
                TextField("Link or name of a product", text: $draft, axis: .vertical)
                    .lineLimit(1...4)
                    .focused($focused)
                    .accessibilityIdentifier("Product field")
                Button {
                    focused = false
                    Task { await ask() }
                } label: {
                    HStack {
                        Label("Look It Up", systemImage: "magnifyingglass")
                        if store.starting { Spacer(); ProgressView() }
                    }
                }
                .disabled(words.isEmpty || store.starting)
                PhotosPicker(selection: $picked, matching: .images) { Label("Use a Picture", systemImage: "photo") }
                    .disabled(store.starting)
            } footer: {
                Text("In a shop's app or in Safari, tap Share and pick Glance: the answer shows right there.")
            }
            if let refusal = store.refusal {
                Section { Label(refusal, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
            }
            if let error = store.loadError { StaleNote(error) }
            Section {
                NavigationLink(value: BuyPlace.things) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("What you have")
                        Text(store.things.isEmpty ? "Say it once, and it is checked if a product fits" : store.things.replacing("\n", with: ", "))
                            .font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
            }
            if !store.checks.isEmpty {
                Section("Looked up") {
                    ForEach(store.checks) { check in
                        NavigationLink(value: BuyPlace.check(check.id)) { BuyRow(check: check) }
                            .swipeActions {
                                Button("Delete", systemImage: "trash", role: .destructive) { Task { await store.delete(check.id) } }
                            }
                    }
                }
            }
        }
        .refreshable { await store.load() }
    }

    private func ask(picture: Data? = nil) async {
        // a picture is asked about by itself: half-typed words stay where they are
        let text = picture == nil ? words : ""
        guard let new = await store.start(text: text, picture: picture) else { return }
        if picture == nil { draft = "" }
        path = [.check(new.id)]
    }
}

enum BuyPlace: Hashable {
    case check(String)
    case things
}

private struct BuyRow: View {
    let check: BuyCheck

    var body: some View {
        HStack(spacing: 13) {
            Group {
                if check.state == .working {
                    ProgressView()
                } else if let answer = check.answer {
                    Image(systemName: answer.advice.symbol).foregroundStyle(answer.advice.color)
                } else {
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                }
            }
            .font(.title3)
            .frame(width: 28)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(check.title).lineLimit(2)
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var detail: String {
        switch check.state {
        case .working: "Looking it up…"
        case .failed: check.answer == nil ? "No answer" : "Not updated"
        case .done: [check.answer?.advice.word, DateText.moment(check.at)].compactMap { $0 }.joined(separator: " · ")
        }
    }
}

private struct BuyCheckPage: View {
    let store: BuyStore
    let id: String

    @Environment(\.dismiss) private var dismiss
    @State private var deleting = false

    var body: some View {
        Group {
            if store.check(id) != nil {
                BuyAnswerView(store: store, id: id)
            } else if store.loaded {
                ContentUnavailableView("This one is gone", systemImage: "cart")
            } else if let error = store.loadError {
                ContentUnavailableView {
                    Label("Can't load it", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(error)
                } actions: {
                    RetryButton { await store.load() }
                }
            } else {
                ProgressView().controlSize(.large)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Should I Buy This?")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let check = store.check(id) {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu("More", systemImage: "ellipsis") {
                        if let page = check.page { Link(destination: page) { Label("Open the Page", systemImage: "safari") } }
                        if check.state == .done {
                            Button("Look Again", systemImage: "arrow.clockwise") { Task { await store.again(id) } }
                        }
                        Button("Delete", systemImage: "trash", role: .destructive) { deleting = true }
                    }
                    .confirmationDialog("Delete this answer?", isPresented: $deleting, titleVisibility: .visible) {
                        Button("Delete", role: .destructive) {
                            dismiss()
                            Task { await store.delete(id) }
                        }
                    }
                }
            }
        }
    }
}

/// What the person has, in their own words.
private struct ThingsPage: View {
    let store: BuyStore

    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var shown = false
    @State private var saving = false

    private static let most = 2_000
    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        Form {
            Section {
                TextField("iPhone 15\nDesk 120 cm wide\nWooden floor", text: $text, axis: .vertical)
                    .lineLimit(6...)
                    .accessibilityIdentifier("Things field")
                    .onChange(of: text) { _, new in
                        if new.count > Self.most { text = String(new.prefix(Self.most)) }
                    }
            } footer: {
                Text("One thing on each line. It is used to tell if a product fits, and never put into a search.")
            }
            if let refusal = store.refusal {
                Section { Label(refusal, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
            }
        }
        .navigationTitle("What You Have")
        .navigationBarTitleDisplayMode(.inline)
        .interactiveDismissDisabled(shown && trimmed != store.things)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    saving = true
                    Task {
                        if await store.save(things: trimmed) { dismiss() }
                        saving = false
                    }
                }
                .disabled(saving || !store.loaded || trimmed == store.things)
            }
        }
        .onAppear {
            guard !shown else { return }
            (text, shown) = (store.things, true)
        }
        // Opened before the list had come: not to be saved over it empty.
        .onChange(of: store.things) { old, new in
            if text == old { text = new }
        }
    }
}
