import SwiftUI

/// Alike photos, one series at a time: the sharpest is picked already, a tap keeps others too.
struct DarkroomView: View {
    let store: DarkroomStore

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var shown: String?
    @State private var keep: Set<String> = []
    @State private var zoom = PhotoZoom()
    @State private var pictures = PictureShelf()

    var body: some View {
        NavigationStack {
            Group {
                if store.unsupported {
                    ContentUnavailableView("Not on this server yet", systemImage: "photo.stack",
                                           description: Text("The server does not sort photos yet."))
                } else if let series = store.current {
                    sitting(series)
                } else if let state = store.state {
                    finished(state)
                } else if let why = store.loadError {
                    ContentUnavailableView {
                        Label("No answer", systemImage: "wifi.exclamationmark")
                    } description: { Text(why) } actions: { Button("Try Again") { Task { await store.load() } } }
                } else {
                    ProgressView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle("Darkroom")
            .navigationSubtitle(store.state.map { $0.left == 0 ? "" : "\($0.left.formatted()) to go" } ?? "")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Undo", systemImage: "arrow.uturn.backward") { Task { await store.takeBack() } }
                        .disabled(store.last == nil || store.saving)
                }
                ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() }.disabled(store.saving) }
            }
        }
        .preferredColorScheme(.dark)
        .task { await store.load() }
        .onChange(of: store.current?.id, initial: true) { start() }
        .alert("That didn't work", isPresented: .init { store.refusal != nil } set: { if !$0 { store.refusal = nil } }) {
            Button("OK") {}
        } message: { Text(store.refusal ?? "") }
    }

    private func start() {
        guard let series = store.current else { return }
        (shown, keep, zoom) = (series.best, [series.best], PhotoZoom())
        pictures.fetch(series.photos.map(\.id) + (store.next?.photos.map(\.id) ?? []), from: store)
    }

    private func sitting(_ series: PhotoSeries) -> some View {
        let photo = series.photos.first { $0.id == shown } ?? series.photos[0]
        let number = (series.photos.firstIndex { $0.id == photo.id } ?? 0) + 1
        return VStack(spacing: 12) {
            ZoomedPhoto(image: pictures.images[photo.id], label: label(photo, number: number, of: series), failed: pictures.failed.contains(photo.id), zoom: $zoom,
                        move: { move($0, in: series) }, retry: { pictures.fetch([photo.id], from: store) })
                .overlay(alignment: .bottomLeading) { caption(photo, in: series).padding(12) }
                .overlay(alignment: .bottomTrailing) { face(photo).padding(12) }
                .accessibilityElement(children: .contain)
            strip(series)
            buttons(series).padding(.horizontal, 20).padding(.bottom, 8)
        }
    }

    private func words(_ photo: PhotoSeries.Photo, in series: PhotoSeries) -> String {
        photo.id == series.best ? (series.sure ? "Sharpest" : "Suggested") : photo.note ?? ""
    }

    private func label(_ photo: PhotoSeries.Photo, number: Int, of series: PhotoSeries) -> String {
        let said = words(photo, in: series)
        return "Photo \(number) of \(series.photos.count)" + (said.isEmpty ? "" : ", \(said)")
    }

    private func caption(_ photo: PhotoSeries.Photo, in series: PhotoSeries) -> some View {
        let words = words(photo, in: series)
        return Group {
            if !words.isEmpty {
                Text(words).font(.subheadline.weight(.semibold)).padding(.horizontal, 12).padding(.vertical, 7)
                    .background(.black.opacity(0.55), in: .capsule) // said, not pressed: no glass
                    .accessibilityHidden(true) // the photo says it
            }
        }
    }

    @ViewBuilder
    private func face(_ photo: PhotoSeries.Photo) -> some View {
        if pictures.images[photo.id] != nil, let close = PhotoZoom.face(photo.faces) {
            Button(zoom.isOn ? "Whole photo" : "Face", systemImage: zoom.isOn ? "arrow.down.right.and.arrow.up.left" : "face.smiling") {
                withAnimation(.snappy) { zoom = zoom.isOn ? PhotoZoom() : close }
            }
            .buttonStyle(.glass)
        }
    }

    private func strip(_ series: PhotoSeries) -> some View {
        ScrollViewReader { reader in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(Array(series.photos.enumerated()), id: \.element.id) { i, photo in
                        thumb(photo, number: i + 1, of: series).id(photo.id)
                    }
                }
                .padding(.horizontal, 20)
                .frame(minWidth: 0, maxWidth: .infinity)
            }
            .defaultScrollAnchor(.center, for: .alignment)
            .onChange(of: shown, initial: true) { _, id in
                if let id { withAnimation { reader.scrollTo(id, anchor: .center) } }
            }
        }
        .frame(height: 112)
    }

    private func thumb(_ photo: PhotoSeries.Photo, number: Int, of series: PhotoSeries) -> some View {
        let kept = keep.contains(photo.id)
        return ZStack(alignment: .topTrailing) {
            Button {
                shown = photo.id
            } label: {
                Group {
                    if let image = pictures.images[photo.id] { Image(uiImage: image).resizable().scaledToFill() } else { Color(.secondarySystemBackground) }
                }
                .frame(width: 84, height: 108)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                // a wide photo is cut for the eye only: it would take the taps of the one beside it
                .contentShape(Rectangle())
                .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.white, lineWidth: shown == photo.id ? 3 : 0) }
                .opacity(kept ? 1 : 0.55)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(label(photo, number: number, of: series))
            .accessibilityAddTraits(shown == photo.id ? .isSelected : [])
            Button {
                if kept { keep.remove(photo.id) } else { keep.insert(photo.id) }
                shown = photo.id
            } label: {
                Image(systemName: kept ? "checkmark.circle.fill" : "circle")
                    .font(.title3.weight(.semibold))
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, kept ? Color.green : .white)
                    .background { if !kept { Circle().fill(.black.opacity(0.45)) } }
                    .frame(width: 39, height: 39, alignment: .topTrailing)
                    .padding([.top, .trailing], 5)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Keep photo \(number)")
            .accessibilityAddTraits(kept ? .isSelected : [])
        }
        .frame(width: 84, height: 108)
    }

    private func buttons(_ series: PhotoSeries) -> some View {
        let spare = series.photos.count - keep.count
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 12)) : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            Button("Later") { withAnimation { store.putOff(series) } }
                .buttonStyle(.glass)
                .disabled(store.saving)
            Button {
                Task { _ = await store.keep(keep, of: series) }
            } label: {
                Text(keep.isEmpty ? "Choose one" : spare == 0 ? "Keep all" : "Keep \(keep.count), \(spare) spare")
                    .frame(maxWidth: 260)
            }
            .buttonStyle(.glassProminent)
            .disabled(keep.isEmpty || store.saving)
            .accessibilityIdentifier("Keep")
        }
        .controlSize(.large)
        .fontWeight(.semibold)
    }

    private func move(_ step: Int, in series: PhotoSeries) {
        guard let i = series.photos.firstIndex(where: { $0.id == shown }), series.photos.indices.contains(i + step) else { return }
        shown = series.photos[i + step].id
    }

    private func finished(_ state: DarkroomState) -> some View {
        ContentUnavailableView {
            Label(store.hasPutOff && state.left > 0 ? "Enough for now" : "All looked through", systemImage: "checkmark.circle")
        } description: {
            Text(state.spares == 0 ? "No spares." : "\(state.spares.formatted()) spares, \(state.spareSize.formatted(.byteCount(style: .file))). They are still in your library.")
        } actions: {
            if store.hasPutOff && state.left > 0 { Button("Go On") { store.startOver(); Task { await store.load() } } }
        }
    }
}

/// The pictures of this series and the next, in memory only.
@Observable
final class PictureShelf {
    private(set) var images: [String: UIImage] = [:]
    private(set) var failed: Set<String> = []
    private var asked: [String: Task<Void, Never>] = [:]

    @MainActor
    func fetch(_ ids: [String], from store: DarkroomStore) {
        if ids.count > 1 {
            let wanted = Set(ids)
            images = images.filter { wanted.contains($0.key) }
            for (id, task) in asked where !wanted.contains(id) {
                task.cancel()
                asked[id] = nil
            }
        }
        for id in ids where images[id] == nil && asked[id] == nil {
            failed.remove(id)
            asked[id] = Task {
                let data = try? await store.picture(id)
                let image = await Task.detached { data.flatMap { UIImage(data: $0)?.preparingForDisplay() } }.value
                guard !Task.isCancelled else { return }
                asked[id] = nil
                if let image { images[id] = image } else { failed.insert(id) }
            }
        }
    }
}

/// One photo, as large as fits. Zoomed in, the same place stays in view on the next one, to compare them.
private struct ZoomedPhoto: View {
    let image: UIImage?
    let label: String
    let failed: Bool
    @Binding var zoom: PhotoZoom
    let move: (Int) -> Void
    let retry: () -> Void
    /// How far this touch has been followed. Only what is new is added, so a pinch and a drag can go on together.
    @State private var dragged = CGSize.zero
    @State private var pinched: CGFloat = 1
    @State private var zoomed = false

    var body: some View {
        GeometryReader { space in
            Group {
                if let image, space.size.width > 0, space.size.height > 0, image.size.width > 0, image.size.height > 0 {
                    let fit = min(space.size.width / image.size.width, space.size.height / image.size.height)
                    let size = CGSize(width: image.size.width * fit, height: image.size.height * fit)
                    Image(uiImage: image).resizable()
                        .frame(width: size.width * zoom.scale, height: size.height * zoom.scale)
                        .offset(x: (0.5 - zoom.x) * size.width * zoom.scale, y: (0.5 - zoom.y) * size.height * zoom.scale)
                        .frame(width: space.size.width, height: space.size.height)
                        .contentShape(Rectangle())
                        .gesture(drag(size).simultaneously(with: pinch))
                        .onTapGesture(count: 2) { at in
                            withAnimation(.snappy) {
                                zoom = zoom.isOn ? PhotoZoom() : PhotoZoom(scale: 3, x: 0.5 + (at.x - space.size.width / 2) / size.width,
                                                                          y: 0.5 + (at.y - space.size.height / 2) / size.height).held()
                            }
                        }
                        .accessibilityElement()
                        .accessibilityLabel(label)
                        .accessibilityAddTraits(.isImage)
                        .accessibilityAdjustableAction { move($0 == .increment ? 1 : -1) }
                } else if failed {
                    Button("Load Again", systemImage: "arrow.clockwise", action: retry).buttonStyle(.glass)
                        .frame(width: space.size.width, height: space.size.height)
                } else {
                    ProgressView().frame(width: space.size.width, height: space.size.height)
                }
            }
        }
        .clipped()
        .onChange(of: image) { (dragged, pinched, zoomed) = (.zero, 1, false) }
    }

    private func drag(_ size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 12)
            .onChanged { d in
                let step = CGSize(width: d.translation.width - dragged.width, height: d.translation.height - dragged.height)
                dragged = d.translation
                guard zoom.isOn else { return }
                zoomed = true
                zoom = PhotoZoom(scale: zoom.scale, x: zoom.x - step.width / (size.width * zoom.scale),
                                 y: zoom.y - step.height / (size.height * zoom.scale)).held()
            }
            .onEnded { d in
                if !zoomed, !zoom.isOn, abs(d.translation.width) > 50, abs(d.translation.width) > abs(d.translation.height) {
                    move(d.translation.width < 0 ? 1 : -1)
                }
                (dragged, zoomed) = (.zero, false)
            }
    }

    private var pinch: some Gesture {
        MagnifyGesture()
            .onChanged { m in
                let step = m.magnification / pinched
                (pinched, zoomed) = (m.magnification, true)
                zoom = PhotoZoom(scale: zoom.scale * step, x: zoom.x, y: zoom.y).held()
            }
            .onEnded { _ in (pinched, zoomed) = (1, dragged != .zero) }
    }
}
