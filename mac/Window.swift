import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct Item: Identifiable {
    let id = UUID()
    let url: URL
    let size: String
    var status = ""
    var color = Color.secondary
}

struct FormatGroup: Identifiable {
    let name: String
    let formats: [String]
    var id: String { name }

    static let all = [FormatGroup(name: "Images", formats: Converter.imageOut),
                      FormatGroup(name: "Audio", formats: Converter.audioOut),
                      FormatGroup(name: "Video", formats: Converter.videoOut)]

    /// Formats matching a search. A group name such as "audio" matches its whole group.
    static func matching(_ search: String) -> [FormatGroup] {
        var q = search.trimmingCharacters(in: .whitespaces).lowercased()
        if q.hasPrefix(".") { q.removeFirst() }
        if q == "jpeg" { q = "jpg" }
        if q == "tif" { q = "tiff" }
        if q.isEmpty { return all }
        return all.compactMap { group in
            if group.name.lowercased().hasPrefix(q) { return group }
            let found = group.formats.filter { $0.contains(q) }
            return found.isEmpty ? nil : FormatGroup(name: group.name, formats: found)
        }
    }
}

/// Everything the window shows. Only touched on the main thread.
final class Model: ObservableObject {
    let converter = Converter()
    @Published var items: [Item] = []
    @Published var selected = Set<UUID>()
    @Published var target = "png" { didSet { refresh() } }
    @Published var quality = 90.0
    @Published var folder: URL?
    @Published var busy = false
    @Published var progress = 0.0
    @Published var summary = ""
    @Published var lastResult: URL?
    @Published var picking = false
    @Published var search = "" { didSet { highlight = firstMatch } }
    @Published var highlight: String?
    var finished: (() -> Void)?

    func usable(_ format: String) -> Bool { converter.ffmpeg != nil || !Converter.needsFfmpeg(format) }
    var choices: [String] { FormatGroup.matching(search).flatMap(\.formats).filter(usable) }
    var canConvert: Bool { items.contains { converter.whyNot($0.url, target) == nil } }

    private var firstMatch: String? {
        let q = search.trimmingCharacters(in: CharacterSet(charactersIn: " .")).lowercased()
        if q.isEmpty && choices.contains(target) { return target }
        return choices.first { $0.hasPrefix(q) } ?? choices.first
    }

    func openPicker() { search = ""; picking = true }
    func choose(_ format: String?) {
        guard let format = format else { return }
        target = format
        picking = false
    }
    func moveHighlight(_ step: Int) {
        guard let now = highlight, let at = choices.firstIndex(of: now) else { return }
        highlight = choices[max(0, min(choices.count - 1, at + step))]
    }

    func add(_ urls: [URL]) {
        var known = Set(items.map(\.url.path)), skipped = 0
        for url in urls.map(\.standardizedFileURL) {
            var isFolder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder) else { skipped += 1; continue }
            // A dropped folder adds the supported files directly inside it.
            let found = isFolder.boolValue
                ? ((try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? [])
                    .filter { Converter.kind(of: $0) != nil }.sorted { $0.path < $1.path }
                : [url]
            for file in found where known.insert(file.path).inserted {
                let bytes = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
                items.append(Item(url: file, size: ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)))
            }
        }
        refresh()
        if skipped > 0 { summary = "\(skipped) item(s) could not be opened" }
    }

    func removeSelected() { items.removeAll { selected.contains($0.id) }; selected = []; refresh() }
    func clear() { items = []; selected = []; refresh() }

    /// Shows up front which files can become the chosen format.
    func refresh() {
        for i in items.indices {
            let why = converter.whyNot(items[i].url, target)
            items[i].status = why ?? "Ready"
            items[i].color = why == nil ? .secondary : .red
        }
        progress = 0
        summary = ""
    }

    private func set(_ id: UUID, _ status: String, _ color: Color) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        items[i].status = status
        items[i].color = color
    }

    func start() {
        let work = items.filter { self.converter.whyNot($0.url, self.target) == nil }
        let target = self.target, folder = self.folder, quality = Int(self.quality), converter = self.converter
        guard !busy, !work.isEmpty else { return }
        busy = true
        lastResult = nil
        progress = 0
        converter.reset()
        work.forEach { set($0.id, "Waiting", .secondary) }

        DispatchQueue.global(qos: .userInitiated).async {
            func post(_ change: @escaping () -> Void) { DispatchQueue.main.async(execute: change) }
            var done = 0, failed = 0
            for (n, item) in work.enumerated() {
                if converter.cancelled { post { self.set(item.id, "Cancelled", .secondary) }; continue }
                post { self.set(item.id, "Converting...", .accentColor); self.summary = "Converting \(n + 1) of \(work.count)" }
                do {
                    let result = try autoreleasepool {
                        try converter.convert(item.url, to: target, folder: folder, quality: quality) { percent in
                            post {
                                self.set(item.id, "Converting... \(percent)%", .accentColor)
                                self.progress = (Double(n) + Double(percent) / 100) / Double(work.count)
                            }
                        }
                    }
                    done += 1
                    post { self.lastResult = result; self.set(item.id, "Done: \(result.lastPathComponent)", .green) }
                } catch ConvertError.cancelled {
                    post { self.set(item.id, "Cancelled", .secondary) }
                } catch {
                    failed += 1
                    post { self.set(item.id, "Failed: \(error.localizedDescription)", .red) }
                }
                post { self.progress = Double(n + 1) / Double(work.count) }
            }
            let text = "\(done) converted" + (failed > 0 ? ", \(failed) failed" : "") + (converter.cancelled ? ", cancelled" : "")
            post { self.busy = false; self.summary = text; self.finished?() }
        }
    }

    func pickFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        if panel.runModal() == .OK { add(panel.urls) }
    }

    func pickFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Save here"
        if panel.runModal() == .OK { folder = panel.url }
    }
}

struct FormatPicker: View {
    @ObservedObject var model: Model
    @FocusState private var typing: Bool
    @State private var keys: Any?

    var body: some View {
        let groups = FormatGroup.matching(model.search)
        VStack(alignment: .leading, spacing: 8) {
            TextField("Search formats", text: $model.search).textFieldStyle(.roundedBorder).focused($typing)
            if groups.isEmpty { Text("No matching format").foregroundColor(.secondary).padding(.leading, 6) }
            ScrollViewReader { scroll in
                ScrollView {
                    VStack(alignment: .leading, spacing: 1) {
                        ForEach(groups) { group in
                            Text(group.name).font(.caption.bold()).foregroundColor(.secondary).padding(.top, 5).padding(.leading, 6)
                            ForEach(group.formats, id: \.self) { format in
                                Button { model.choose(format) } label: {
                                    Text(format.uppercased()).padding(.vertical, 3).padding(.leading, 16)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .background(RoundedRectangle(cornerRadius: 4)
                                            .fill(model.highlight == format ? Color.accentColor.opacity(0.25) : .clear))
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain).disabled(!model.usable(format)).id(format)
                            }
                        }
                    }
                }
                .onChange(of: model.highlight) { format in if let format = format { scroll.scrollTo(format) } }
            }
        }
        .padding(10).frame(width: 210, height: 340, alignment: .top)
        .onAppear {
            typing = true
            keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                switch event.keyCode {
                case 125: model.moveHighlight(1)
                case 126: model.moveHighlight(-1)
                case 36, 76: model.choose(model.highlight)
                case 53: model.picking = false
                default: return event
                }
                return nil
            }
        }
        .onDisappear { if let keys = keys { NSEvent.removeMonitor(keys) }; keys = nil }
    }
}

struct ContentView: View {
    @ObservedObject var model: Model

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Button("Add files...") { model.pickFiles() }.disabled(model.busy)
                Button("Remove selected") { model.removeSelected() }.disabled(model.busy || model.selected.isEmpty)
                Button("Clear list") { model.clear() }.disabled(model.busy || model.items.isEmpty)
                Spacer()
                if !model.items.isEmpty { Text("\(model.items.count) file\(model.items.count == 1 ? "" : "s")").foregroundColor(.secondary) }
            }
            List(model.items, selection: $model.selected) { item in
                HStack {
                    Text(item.url.lastPathComponent).lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading)
                    Text(item.size).foregroundColor(.secondary).frame(width: 80, alignment: .trailing)
                    Text(item.status).foregroundColor(item.color).lineLimit(1).help(item.status)
                        .frame(width: 280, alignment: .leading).padding(.leading, 14)
                }
                .help(item.url.path)
            }
            .border(Color(nsColor: .separatorColor))
            .overlay {
                if model.items.isEmpty {
                    Text("Drop files here, or click Add files").font(.title3).foregroundColor(.secondary).allowsHitTesting(false)
                }
            }
            HStack {
                Text("Convert to")
                Button { model.openPicker() } label: {
                    HStack { Text(model.target.uppercased()); Spacer(); Image(systemName: "chevron.down").font(.caption) }.frame(width: 90)
                }
                .popover(isPresented: $model.picking, arrowEdge: .top) { FormatPicker(model: model) }
                Text("Quality").padding(.leading, 16)
                    .help("Higher looks or sounds better but makes bigger files. Ignored by lossless formats such as PNG and WAV.")
                Slider(value: $model.quality, in: 1...100)
                Text("\(Int(model.quality))").monospacedDigit().frame(width: 30, alignment: .trailing)
            }
            .disabled(model.busy)
            HStack {
                Text("Save to")
                Text(model.folder?.path ?? "Same folder as each original file").lineLimit(1).truncationMode(.middle).foregroundColor(.secondary)
                Spacer()
                Button("Choose...") { model.pickFolder() }
                Button("Use original folder") { model.folder = nil }.disabled(model.folder == nil)
            }
            .disabled(model.busy)
            if model.converter.ffmpeg == nil {
                Text("WebP/AVIF output, audio and video need ffmpeg. Install it with Homebrew (brew install ffmpeg-full) or put ffmpeg next to this app, then reopen the app.")
                    .foregroundColor(.orange).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.summary.isEmpty ? " " : model.summary).foregroundColor(.secondary)
                    ProgressView(value: model.progress)
                }
                if let result = model.lastResult, !model.busy {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([result]) }
                }
                Button(model.busy ? "Cancel" : "Convert") { model.busy ? model.converter.cancel() : model.start() }
                    .controlSize(.large).buttonStyle(.borderedProminent).disabled(!model.busy && !model.canConvert)
            }
        }
        .padding(16).frame(minWidth: 680, minHeight: 440)
        .onDrop(of: [UTType.fileURL], isTargeted: nil) { providers in
            if model.busy { return false }
            for provider in providers {
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    if let url = url { DispatchQueue.main.async { if !model.busy { model.add([url]) } } }
                }
            }
            return true
        }
    }
}
