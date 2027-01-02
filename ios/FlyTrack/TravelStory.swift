import FlyTrackCore
import ImageIO
import PhotosUI
import SwiftUI
import UIKit

/// A transient composition. Only the rendered pixels go to the share sheet.
struct TravelStoryEditor: View {
    let flight: PastFlight
    let route: StoryRoute?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var globe = true
    @State private var replay = 0
    @State private var movie: StoryMovie?
    @State private var exporting = false
    @State private var progress = 0
    @State private var exportTask: Task<Void, Never>?
    @Environment(\.dismiss) private var dismiss
    @State private var format = ReviewFormat.story
    @State private var caption = ""
    @State private var selection: PhotosPickerItem?
    @State private var photo: UIImage?
    @State private var showDate = false
    @State private var share: ShareImageItem?
    @State private var errorMessage: String?

    var body: some View {
        let photoLabel = photo == nil ? "Add photo" : "Change photo"
        let fields = TravelStoryFields(flight: flight, caption: caption, showDate: showDate)
        let card = TravelStoryCard(flight: fields, format: format, photo: photo, route: globe ? route : nil)
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    Picker("Image format", selection: $format) {
                        Text("Story · 9:16").tag(ReviewFormat.story)
                        Text("Post · 4:5").tag(ReviewFormat.feed)
                    }
                    .pickerStyle(.segmented)
                    GeometryReader { proxy in
                        StoryPlayback(card: card, replay: replay, reduceMotion: reduceMotion).scaleEffect(proxy.size.width / 360, anchor: .topLeading)
                    }
                    .aspectRatio(360 / card.height, contentMode: .fit)
                    .frame(maxWidth: 300)
                    .clipShape(.rect(cornerRadius: 18))
                    if route != nil {
                        Toggle("Route globe", isOn: $globe)
                        if globe {
                            HStack {
                                Text("Illustrated route · 5 seconds").font(.footnote)
                                Spacer()
                                if !reduceMotion {
                                    Button("Replay", systemImage: "play.fill") { replay += 1 }
                                }
                            }
                        }
                    } else {
                        Text("Airport coordinates unavailable for this route. You can still share a photo story.")
                            .font(.footnote)
                    }
                    HStack {
                        PhotosPicker(selection: $selection, matching: .images) {
                            Label(photoLabel, systemImage: "photo")
                        }
                        if selection != nil {
                            Spacer()
                            if photo == nil { ProgressView() }
                            Button("Remove") { selection = nil; photo = nil }
                        }
                    }
                    TextField("Add a caption", text: $caption, axis: .vertical)
                        .textFieldStyle(.roundedBorder)
                        .onChange(of: caption) { _, value in caption = String(value.prefix(TravelStoryFields.captionLimit)) }
                    if flight.date != nil { Toggle("Show flight date", isOn: $showDate) }
                    if flight.src == .calendar {
                        Text("From your calendar. Check the route before sharing.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    if globe && route != nil {
                        Button {
                            errorMessage = nil
                            progress = 0
                            exporting = true
                            exportTask = Task {
                                defer { exporting = false }
                                do {
                                    movie = try await StoryMovie.make(card) { progress = $0 }
                                } catch {
                                    if !Task.isCancelled { errorMessage = "Couldn’t export video. Try sharing an image." }
                                }
                            }
                        } label: {
                            Label("Share video", systemImage: "film").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(selection != nil && photo == nil)
                    }
                    if let errorMessage { Text(verbatim: errorMessage).foregroundStyle(.red) }
                    Button {
                        let renderer = ImageRenderer(content: card)
                        renderer.scale = 3
                        guard let image = renderer.uiImage else {
                            errorMessage = "Couldn’t render this story. Try again."
                            return
                        }
                        share = ShareImageItem(image: image, text: "FlightNudge")
                    } label: {
                        Label("Share image", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(selection != nil && photo == nil)
                }
                .padding()
            }
            .disabled(exporting)
            .overlay {
                if exporting {
                    VStack {
                        ProgressView("Creating video", value: Double(progress), total: 120)
                        Button("Cancel") { exportTask?.cancel() }
                    }
                    .padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16)).padding()
                }
            }
            .onDisappear { exportTask?.cancel() }
            .sheet(item: $movie) { item in StoryMovieSheet(movie: item) }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("Travel story")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
            }
            .sheet(item: $share) { item in
                ImageActivitySheet(image: item.image, text: item.text)
            }
            .task(id: selection) {
                photo = nil
                guard let selection else { return }
                errorMessage = nil
                let data = try? await selection.loadTransferable(type: Data.self)
                guard !Task.isCancelled else { return }
                if let data, let source = CGImageSourceCreateWithData(data as CFData, nil),
                   let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 2560
                   ] as CFDictionary) {
                    photo = UIImage(cgImage: thumb)
                } else {
                    self.selection = nil
                    errorMessage = "Couldn’t load that photo. Choose another."
                }
            }
        }
    }
}

private struct StoryPlayback: View {
    let card: TravelStoryCard
    let replay: Int
    let reduceMotion: Bool
    @State private var time = 1.0

    var body: some View {
        card.frameAt(reduceMotion ? 1 : time)
            .task(id: card.route == nil || reduceMotion ? -1 : replay) {
                guard card.route != nil, !reduceMotion else { return }
                let start = ContinuousClock.now
                while !Task.isCancelled {
                    let elapsed = start.duration(to: .now).components
                    time = min(1, (Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18) / 5)
                    if time >= 1 { break }
                    try? await Task.sleep(for: .milliseconds(33))
                }
            }
    }
}

struct TravelStoryCard: View {
    let flight: TravelStoryFields
    let format: ReviewFormat
    let photo: UIImage?
    let route: StoryRoute?
    var time = 1.0

    func frameAt(_ time: Double) -> Self {
        var copy = self
        copy.time = time
        return copy
    }

    var height: CGFloat { CGFloat(format.pixelHeight) / 3 }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("FLIGHTNUDGE", systemImage: "airplane")
                .font(.system(size: 12, weight: .bold)).tracking(2)
            if let route {
                GeometryReader { proxy in
                    let d = min(proxy.size.width, proxy.size.height)
                    StoryGlobe(route: route, time: time)
                        .frame(width: d, height: d)
                        .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
                }
            } else {
                Spacer()
            }
            if !flight.caption.isEmpty {
                Text(verbatim: flight.caption)
                    .font(.system(size: 26, weight: .medium))
                    .lineLimit(4).minimumScaleFactor(0.6)
            }
            HStack {
                Text(verbatim: flight.dep)
                Image(systemName: "airplane").font(.system(size: 24))
                Text(verbatim: flight.arr)
            }
            .font(.system(size: 54, weight: .semibold))
            .lineLimit(1).minimumScaleFactor(0.6)
            HStack {
                if let date = flight.date { Text(verbatim: airTimeDate(date)) }
                Spacer()
                if let km = flight.distanceKm {
                    Text(verbatim: "≈ \(km.formatted()) km")
                }
            }
            .font(.system(size: 15, weight: .medium).monospacedDigit())
        }
        .foregroundStyle(.white)
        .padding(24)
        .frame(width: 360, height: height)
        .background {
            LinearGradient(colors: [Color(rgb: 0x102C49), Color(rgb: 0x408FA4), Color(rgb: 0xFFB482)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
                .overlay {
                    if let photo {
                        Image(uiImage: photo).resizable().scaledToFill()
                    }
                }
                .clipped()
                .overlay {
                    LinearGradient(colors: [.black.opacity(0.58), .clear, .black.opacity(0.85)],
                                   startPoint: .top, endPoint: .bottom)
                }
        }
        .environment(\.layoutDirection, .leftToRight)
    }
}
