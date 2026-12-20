import SwiftUI
import UIKit

struct AsyncThumbnail: View {
    let url: URL
    let maxPixel: Int
    var contentMode: ContentMode = .fill

    @State private var image: UIImage?

    var body: some View {
        ZStack {
            Theme.surface
            if let image = image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
            } else {
                ProgressView().tint(Theme.blue)
            }
        }
        .task(id: url) {
            let u = url
            let m = maxPixel
            let result = await Task.detached(priority: .utility) {
                Thumbnails.image(url: u, maxPixel: m)
            }.value
            image = result
        }
    }
}

struct ShareItem: Identifiable {
    let id = UUID()
    let url: URL
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

struct CapturesView: View {
    @EnvironmentObject private var store: CaptureStore

    var body: some View {
        NavigationStack {
            ScreenContainer(title: "Gallery", subtitle: "Originals are kept inside AstroNight") {
                if store.records.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("No captures yet").font(.headline).foregroundColor(.white)
                        Text("Take a photo in the Camera tab and it will appear here.")
                            .font(.footnote)
                            .foregroundColor(Theme.dim)
                    }
                    .card()
                } else {
                    VStack(spacing: 12) {
                        ForEach(store.records) { record in
                            NavigationLink(value: record) {
                                CaptureRow(record: record)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .navigationDestination(for: CaptureRecord.self) { record in
                CaptureDetailView(recordID: record.id)
            }
            .toolbar(.hidden, for: .navigationBar)
        }
    }
}

struct CaptureRow: View {
    let record: CaptureRecord
    @EnvironmentObject private var store: CaptureStore

    var body: some View {
        HStack(spacing: 12) {
            if let file = record.previewFile {
                AsyncThumbnail(url: store.url(for: file, in: record), maxPixel: 200)
                    .frame(width: 64, height: 64)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(record.format.title).font(.headline).foregroundColor(.white)
                Text(record.date.formatted(date: .abbreviated, time: .shortened))
                    .font(.footnote)
                    .foregroundColor(Theme.dim)
                Text("\(record.width) x \(record.height) · \(SizeEstimator.text(Double(record.totalBytes)))")
                    .font(.footnote)
                    .foregroundColor(Theme.dim)
            }
            Spacer()
            Image(systemName: "chevron.right").foregroundColor(Theme.dim)
        }
        .card()
    }
}

struct CaptureDetailView: View {
    let recordID: String

    @EnvironmentObject private var store: CaptureStore
    @EnvironmentObject private var settings: CaptureSettings
    @Environment(\.dismiss) private var dismiss

    @State private var exportFormat: ExportFormat = .jpeg
    @State private var quality: Double = 0.9
    @State private var isExporting = false
    @State private var exportMessage: String?
    @State private var shareItem: ShareItem?
    @State private var confirmDelete = false
    @State private var prepared = false

    private var record: CaptureRecord? {
        store.records.first { $0.id == recordID }
    }

    var body: some View {
        ZStack {
            Theme.black.ignoresSafeArea()
            if let record = record {
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 16) {
                        preview(record)
                        infoCard(record)
                        exportCard(record)
                        deleteButton
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
                }
            } else {
                Text("This capture no longer exists.")
                    .foregroundColor(Theme.dim)
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { prepare() }
        .sheet(item: $shareItem) { item in
            ShareSheet(items: [item.url])
        }
        .confirmationDialog("Delete this capture?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                if let record = record {
                    store.delete(record)
                    dismiss()
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The original files inside AstroNight will be removed. Copies already saved to Photos stay there.")
        }
    }

    private func prepare() {
        guard !prepared, let record = record else { return }
        prepared = true
        quality = settings.quality
        if record.processedFile == nil && record.hasRaw {
            exportFormat = .dng
        } else if record.processedFile?.kind == .heif {
            exportFormat = .heif
        } else {
            exportFormat = .jpeg
        }
    }

    private func preview(_ record: CaptureRecord) -> some View {
        Group {
            if let file = record.previewFile {
                AsyncThumbnail(url: store.url(for: file, in: record), maxPixel: 1200, contentMode: .fit)
                    .frame(maxWidth: .infinity)
                    .frame(height: 280)
                    .clipShape(RoundedRectangle(cornerRadius: 14))
            }
        }
    }

    private func infoCard(_ record: CaptureRecord) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel("DETAILS")
            InfoRow("Captured", record.date.formatted(date: .abbreviated, time: .shortened))
            InfoRow("Native format", record.format.title)
            InfoRow("Resolution", "\(record.width) x \(record.height)")
            InfoRow("Lens", record.lens)
            if let detail = record.lensDetail { InfoRow("Lens (from photo)", detail) }
            if let iso = record.iso { InfoRow("ISO", "\(Int(iso.rounded()))") }
            if let shutter = record.shutter { InfoRow("Shutter", CameraFormat.shutter(shutter)) }
            InfoRow("Saved to Photos", record.savedToPhotos ? "Yes" : "No")
            ForEach(record.files, id: \.name) { file in
                InfoRow(file.kind.label, SizeEstimator.text(Double(file.bytes)))
            }
            Text("Original files are never modified. Exports are always new copies.")
                .font(.footnote)
                .foregroundColor(Theme.dim)
        }
        .card()
    }

    private func exportCard(_ record: CaptureRecord) -> some View {
        let available = ExportFormat.allCases.filter { ImageExporter.isAvailable($0, for: record) }
        return VStack(alignment: .leading, spacing: 10) {
            SectionLabel("EXPORT")
            Picker("Format", selection: $exportFormat) {
                ForEach(available) { format in
                    Text(format.title).tag(format)
                }
            }
            .pickerStyle(.segmented)

            Text(ImageExporter.describe(exportFormat, record: record))
                .font(.footnote)
                .foregroundColor(Theme.dim)

            if exportFormat.usesQuality {
                ControlSlider(
                    title: "Quality",
                    valueText: "\(Int((quality * 100).rounded()))%",
                    value: $quality,
                    range: 0.5...1.0
                )
            }

            InfoRow("Estimated size",
                    "~" + SizeEstimator.text(ImageExporter.estimatedBytes(for: exportFormat, record: record, quality: quality)))

            HStack(spacing: 10) {
                Button("Export / Share") { runExport(record, thenSave: false) }
                    .buttonStyle(AccentButtonStyle())
                Button("Save to Photos") { runExport(record, thenSave: true) }
                    .buttonStyle(AccentButtonStyle())
            }
            .disabled(isExporting)
            .opacity(isExporting ? 0.5 : 1)

            if isExporting {
                HStack(spacing: 8) {
                    ProgressView().tint(Theme.blue)
                    Text("Exporting...").font(.footnote).foregroundColor(Theme.dim)
                }
            }
            if let text = exportMessage {
                Text(text).font(.footnote).foregroundColor(.white)
            }
        }
        .card()
    }

    private var deleteButton: some View {
        Button("Delete capture") { confirmDelete = true }
            .font(.system(size: 14, weight: .semibold))
            .foregroundColor(Color(red: 1.0, green: 0.45, blue: 0.5))
            .padding(.bottom, 20)
    }

    private func runExport(_ record: CaptureRecord, thenSave: Bool) {
        isExporting = true
        exportMessage = nil
        let format = exportFormat
        let q = quality
        let store = self.store
        Task.detached(priority: .userInitiated) {
            do {
                let result = try ImageExporter.export(record: record, store: store, format: format, quality: q)
                await MainActor.run {
                    handleExported(result, format: format, thenSave: thenSave)
                }
            } catch {
                let text = error.localizedDescription
                await MainActor.run {
                    isExporting = false
                    exportMessage = text
                }
            }
        }
    }

    private func handleExported(_ result: ExportResult, format: ExportFormat, thenSave: Bool) {
        if thenSave {
            PhotoLibrarySaver.save(files: [(url: result.url, isRaw: format == .dng)]) { outcome in
                DispatchQueue.main.async {
                    isExporting = false
                    switch outcome {
                    case .success: exportMessage = "Saved to Photos. \(result.note)"
                    case .failure(let error): exportMessage = "Could not save to Photos: \(error.localizedDescription)"
                    }
                }
            }
        } else {
            isExporting = false
            exportMessage = result.note
            shareItem = ShareItem(url: result.url)
        }
    }
}
