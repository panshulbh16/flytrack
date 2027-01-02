import FlyTrackCore
import ImageIO
import PhotosUI
import SwiftUI
import UIKit

/// A transient composition. Only the rendered pixels go to the share sheet.
struct TravelStoryEditor: View {
    let flight: PastFlight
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
        let card = TravelStoryCard(flight: fields, format: format, photo: photo)
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    Picker("Image format", selection: $format) {
                        Text("Story · 9:16").tag(ReviewFormat.story)
                        Text("Post · 4:5").tag(ReviewFormat.feed)
                    }
                    .pickerStyle(.segmented)
                    GeometryReader { proxy in
                        card.scaleEffect(proxy.size.width / 360, anchor: .topLeading)
                    }
                    .aspectRatio(360 / card.height, contentMode: .fit)
                    .frame(maxWidth: 300)
                    .clipShape(.rect(cornerRadius: 18))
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
                        Label("Share story", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(selection != nil && photo == nil)
                }
                .padding()
            }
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

private struct TravelStoryCard: View {
    let flight: TravelStoryFields
    let format: ReviewFormat
    let photo: UIImage?
    var height: CGFloat { CGFloat(format.pixelHeight) / 3 }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("FLIGHTNUDGE", systemImage: "airplane")
                .font(.system(size: 12, weight: .bold)).tracking(2)
            Spacer()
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
