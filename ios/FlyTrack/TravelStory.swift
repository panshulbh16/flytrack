import FlyTrackCore
import ImageIO
import PhotosUI
import SwiftUI
import UIKit

/// A transient composition. Only the rendered pixels go to the share sheet.
struct TravelStoryEditor: View {
    let story: TravelSequence
    @State private var milestoneIndex = 0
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
        let awards = story.milestones
        let card = TravelStoryCard(story: story, format: format, photo: photo,
                                   caption: caption.split(whereSeparator: { $0.isWhitespace }).joined(separator: " "),
                                   globe: globe, showDate: showDate,
                                   milestone: awards.indices.contains(milestoneIndex) ? awards[milestoneIndex] : nil)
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
                    if story.recap {
                        Text(story.year == nil ? "Totals cover your selection." : "Air Time totals include all logged flights for this year. Up to six routes are featured.")
                            .font(.footnote)
                        if !awards.isEmpty {
                            Picker("Milestone", selection: $milestoneIndex) {
                                ForEach(awards.indices, id: \.self) { index in
                                    Text(verbatim: awards[index]).tag(index)
                                }
                                Text("None").tag(-1)
                            }
                        }
                    }
                    if story.legs.contains(where: { $0.route != nil }) {
                        Toggle("Route globe", isOn: $globe)
                    }
                    if story.legs.contains(where: { $0.route == nil }) {
                        Text("Flights without coordinates appear without a globe.").font(.footnote)
                    }
                    if card.animates {
                        HStack {
                            Text("Illustrated routes · \(story.seconds) seconds").font(.footnote)
                            Spacer()
                            if !reduceMotion {
                                Button("Replay", systemImage: "play.fill") { replay += 1 }
                            }
                        }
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
                    if story.legs.first?.date != nil { Toggle("Show flight date", isOn: $showDate) }
                    if story.hasCalendar {
                        Text("Includes calendar entries. Check the routes before sharing.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    if card.animates {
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
                        ProgressView("Creating video", value: Double(progress), total: Double(story.frames))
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
            .task(id: !card.animates || reduceMotion ? -1 : replay) {
                guard card.animates, !reduceMotion else { return }
                let start = ContinuousClock.now
                while !Task.isCancelled {
                    let elapsed = start.duration(to: .now).components
                    time = min(1, (Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18) / Double(card.story.seconds))
                    if time >= 1 { break }
                    try? await Task.sleep(for: .milliseconds(33))
                }
            }
    }
}

struct TravelStoryCard: View {
    let story: TravelSequence
    let format: ReviewFormat
    let photo: UIImage?
    let caption: String
    let globe: Bool
    let showDate: Bool
    let milestone: String?
    var time = 1.0

    func frameAt(_ time: Double) -> Self {
        var copy = self
        copy.time = time
        return copy
    }

    var height: CGFloat { CGFloat(format.pixelHeight) / 3 }
    var animates: Bool { story.recap ? !story.legs.isEmpty : globe && story.legs.first?.route != nil }

    private var title: String {
        if let year = story.year { return String(year) + (story.yearToDate ? " so far" : " in the air") }
        return "My journey"
    }

    private var captionText: some View {
        Text(verbatim: caption)
            .font(.system(size: story.recap ? 20 : 26, weight: .medium))
            .lineLimit(story.recap ? 2 : 4).minimumScaleFactor(0.6)
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(verbatim: title).font(.system(size: 34, weight: .bold))
            Text(verbatim: "\(story.flights) " + (story.flights == 1 ? "flight" : "flights"))
                .font(.system(size: 45, weight: .semibold))
            HStack {
                if story.airports > 0 { Text(verbatim: "\(story.airports) airports") }
                if let km = story.distance { Text(verbatim: "≈ \(km.formatted()) km") }
            }
            .font(.system(size: 17, weight: .medium))
            if let milestone {
                Label(milestone, systemImage: "medal.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color(rgb: 0xFFE2AB))
            }
            if !story.legs.isEmpty {
                Divider().overlay(.white.opacity(0.45))
                Text(story.year == nil ? "FLIGHTS IN ORDER" : "FEATURED ROUTES")
                    .font(.system(size: 11, weight: .semibold)).tracking(1.4)
                let columns = [GridItem(.flexible()), GridItem(.flexible())]
                LazyVGrid(columns: columns, alignment: .leading, spacing: 6) {
                    ForEach(story.legs.indices, id: \.self) { i in
                        let leg = story.legs[i]
                        Text(verbatim: leg.label + (leg.frequency.map { "  ×\($0)" } ?? ""))
                            .font(.system(size: 15, weight: .medium))
                    }
                }
            }
        }
        .lineLimit(1).minimumScaleFactor(0.65)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("FLIGHTNUDGE", systemImage: "airplane")
                    .font(.system(size: 12, weight: .bold)).tracking(2)
                Spacer()
                if story.recap, let scene = story.scene(time) {
                    Text(verbatim: (story.year.map { "\($0)  ·  " } ?? "") + "\(scene.index + 1) / \(story.legs.count)")
                        .font(.system(size: 14, weight: .semibold))
                }
            }
            if let scene = story.scene(time) {
                let leg = story.legs[scene.index]
                if globe, let route = leg.route {
                    GeometryReader { proxy in
                        let d = min(proxy.size.width, proxy.size.height)
                        StoryGlobe(route: route, time: scene.progress)
                            .frame(width: d, height: d)
                            .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
                    }
                } else {
                    Spacer()
                }
                if !caption.isEmpty { captionText }
                HStack {
                    Text(verbatim: leg.dep)
                    Image(systemName: "airplane").font(.system(size: 24))
                    Text(verbatim: leg.arr)
                }
                .font(.system(size: 54, weight: .semibold))
                .lineLimit(1).minimumScaleFactor(0.6)
                HStack {
                    if showDate, let date = leg.date { Text(verbatim: airTimeDate(date)) }
                    if let count = leg.frequency { Text(verbatim: count == 1 ? "1 flight" : "\(count) flights") }
                    Spacer()
                    if let km = leg.km { Text(verbatim: "≈ \(km.formatted()) km") }
                }
                .font(.system(size: 15, weight: .medium).monospacedDigit())
            } else {
                Spacer()
                if !caption.isEmpty { captionText }
                summary
            }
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
                    LinearGradient(colors: [.black.opacity(0.58), .black.opacity(story.recap ? 0.48 : 0), .black.opacity(0.85)],
                                   startPoint: .top, endPoint: .bottom)
                }
        }
        .environment(\.layoutDirection, .leftToRight)
    }
}
