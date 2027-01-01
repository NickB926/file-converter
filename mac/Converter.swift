import CoreGraphics
import Foundation
import ImageIO

enum Kind: String { case image = "Image", audio = "Audio", video = "Video" }

enum ConvertError: LocalizedError {
    case message(String), cancelled
    var errorDescription: String? {
        switch self {
        case .message(let text): return text
        case .cancelled: return "Cancelled"
        }
    }
}

/// Converts one file at a time. Images use macOS' own codecs; everything else uses ffmpeg.
/// Mirrors src/Converter.cs, so change both together.
final class Converter {
    static let imageIn: Set<String> = ["png", "jpg", "jpeg", "jfif", "webp", "bmp", "gif", "tif", "tiff", "ico",
        "heic", "heif", "avif", "jxl", "dng", "cr2", "cr3", "nef", "arw", "orf", "rw2", "raf", "psd", "tga", "jp2", "exr", "ppm", "pcx"]
    static let audioIn: Set<String> = ["mp3", "wav", "flac", "m4a", "aac", "ogg", "opus", "wma", "aif", "aiff", "ac3", "amr"]
    static let videoIn: Set<String> = ["mp4", "mkv", "webm", "mov", "avi", "wmv", "flv", "m4v", "mpg", "mpeg", "ts", "mts", "3gp", "ogv"]

    static let imageOut = ["png", "jpg", "webp", "avif", "bmp", "gif", "tiff", "ico"]
    static let audioOut = ["mp3", "wav", "flac", "m4a", "ogg", "opus"]
    static let videoOut = ["mp4", "mkv", "webm", "mov", "avi"]

    let ffmpeg: URL? = Converter.findFfmpeg()
    private let lock = NSLock()
    private var running: Process?
    private var stop = false

    var cancelled: Bool { lock.lock(); defer { lock.unlock() }; return stop }
    func reset() { lock.lock(); stop = false; lock.unlock() }
    func cancel() { lock.lock(); stop = true; running?.terminate(); lock.unlock() }

    private static func findFfmpeg() -> URL? {
        // Apps opened from Finder don't see the shell's PATH, so look in the usual places too.
        // Homebrew keeps ffmpeg-full apart; prefer it, as plain ffmpeg lacks the WebP, AVIF and OGG encoders.
        var dirs = [Bundle.main.bundleURL.deletingLastPathComponent().path, "/opt/homebrew/opt/ffmpeg-full/bin",
                    "/usr/local/opt/ffmpeg-full/bin", "/opt/homebrew/bin", "/usr/local/bin", "/opt/local/bin"]
        dirs += (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        if ProcessInfo.processInfo.environment["FILECONVERTER_NO_FFMPEG"] != nil { return nil }
        return dirs.filter { $0.hasPrefix("/") }.map { URL(fileURLWithPath: $0).appendingPathComponent("ffmpeg") }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    static func kind(of url: URL) -> Kind? {
        let ext = url.pathExtension.lowercased()
        if imageIn.contains(ext) { return .image }
        if audioIn.contains(ext) { return .audio }
        if videoIn.contains(ext) { return .video }
        return nil
    }

    static func needsFfmpeg(_ target: String) -> Bool {
        target == "webp" || target == "avif" || !imageOut.contains(target)
    }

    /// Returns nil when the conversion is possible, otherwise a short reason.
    func whyNot(_ url: URL, _ target: String) -> String? {
        guard let kind = Converter.kind(of: url) else { return "Unsupported file" }
        let gif = url.pathExtension.lowercased() == "gif"
        if gif && target == "gif" { return "Already a GIF" }
        let image = Converter.imageOut.contains(target), audio = Converter.audioOut.contains(target), video = Converter.videoOut.contains(target)
        let ok: Bool
        switch kind {
        case .image: ok = image || (gif && video)
        case .audio: ok = audio
        case .video: ok = video || audio || target == "gif"
        }
        if !ok { return "\(kind.rawValue) can't become \(target.uppercased())" }
        if ffmpeg == nil && (kind != .image || Converter.needsFfmpeg(target)) { return "Needs ffmpeg" }
        return nil
    }

    /// Converts a file and returns the file written. Never overwrites an existing file.
    func convert(_ source: URL, to target: String, folder: URL?, quality: Int, progress: ((Int) -> Void)? = nil) throws -> URL {
        if let why = whyNot(source, target) { throw ConvertError.message(why) }
        guard FileManager.default.fileExists(atPath: source.path) else { throw ConvertError.message("File not found") }
        let dir = folder ?? source.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        // Work in a temporary file so a failed or cancelled job never leaves a half-written result.
        let temp = dir.appendingPathComponent("~convert-\(UUID().uuidString).\(target)")
        defer { try? FileManager.default.removeItem(at: temp) }

        let animated = source.pathExtension.lowercased() == "gif" && (target == "webp" || Converter.videoOut.contains(target))
        if Converter.kind(of: source) == .image && !animated {
            try convertImage(source, target, temp, quality)
        } else {
            try runFfmpeg(source, try Converter.mediaArgs(target, quality), temp, progress)
        }
        if cancelled { throw ConvertError.cancelled }

        let name = source.deletingPathExtension().lastPathComponent
        var n = 0
        while true {
            let result = dir.appendingPathComponent(name + (n == 0 ? "" : " (\(n))") + "." + target)
            n += 1
            if FileManager.default.fileExists(atPath: result.path) { continue }
            do { try FileManager.default.moveItem(at: temp, to: result); return result }
            catch { if !FileManager.default.fileExists(atPath: result.path) { throw error } }
        }
    }

    // MARK: Images

    private func convertImage(_ source: URL, _ target: String, _ output: URL, _ quality: Int) throws {
        let image = try load(source)
        switch target {
        case "png": try Converter.save(image, "public.png", output)
        case "tiff": try Converter.save(image, "public.tiff", output, [kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFCompression: 5]])
        case "gif": try Converter.save(image, "com.compuserve.gif", output)
        case "bmp": try Converter.save(try Converter.redraw(image, white: true), "com.microsoft.bmp", output)
        case "jpg":
            try Converter.save(try Converter.redraw(image, white: true), "public.jpeg", output,
                               [kCGImageDestinationLossyCompressionQuality: Double(quality) / 100])
        case "ico": try Converter.saveIcon(image, output)
        default:
            try withTempPng { png in
                try Converter.save(image, "public.png", png)
                var args = ["-c:v", "libwebp", "-quality", "\(quality)"]
                if target == "avif" {
                    // State the colour matrix explicitly; viewers guess differently when it is missing.
                    let color = "scale=out_color_matrix=bt709:out_range=pc,format=yuv444p,setparams=range=pc:colorspace=bt709:color_primaries=bt709:color_trc=iec61966-2-1"
                    args = ["-c:v", "libaom-av1", "-still-picture", "1", "-cpu-used", "6", "-crf", "\(Converter.scale(quality, 55, 8))"]
                    // AVIF stores transparency as a second greyscale picture.
                    args += Converter.hasAlpha(image)
                        ? ["-filter_complex", "[0:v]format=rgba,split[c][t];[c]\(color)[v];[t]alphaextract,format=gray,setparams=colorspace=bt709[a]", "-map", "[v]", "-map", "[a]"]
                        : ["-vf", color]
                }
                try runFfmpeg(png, args, output, nil)
            }
        }
    }

    private func withTempPng(_ work: (URL) throws -> Void) throws {
        let png = FileManager.default.temporaryDirectory.appendingPathComponent("convert-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: png) }
        try work(png)
    }

    private func load(_ url: URL) throws -> CGImage {
        if let image = Converter.decode(url) { return image }
        // macOS has no codec for this one: let ffmpeg try.
        var result: CGImage?
        if ffmpeg != nil {
            do {
                try withTempPng { png in
                    try runFfmpeg(url, ["-frames:v", "1", "-update", "1"], png, nil)
                    result = Converter.decode(png)
                }
            } catch ConvertError.cancelled { throw ConvertError.cancelled } catch {}
        }
        guard let image = result else { throw ConvertError.message("This image is damaged or not supported") }
        return image
    }

    private static func decode(_ url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(source) > 0 else { return nil }
        func properties(_ i: Int) -> [CFString: Any] { CGImageSourceCopyPropertiesAtIndex(source, i, nil) as? [CFString: Any] ?? [:] }
        func width(_ i: Int) -> Int { properties(i)[kCGImagePropertyPixelWidth] as? Int ?? 0 }
        // Icons hold several sizes; use the biggest. Everything else uses the main picture.
        let index = url.pathExtension.lowercased() == "ico"
            ? (0..<CGImageSourceGetCount(source)).max { width($0) < width($1) } ?? 0
            : CGImageSourceGetPrimaryImageIndex(source)

        let info = properties(index)
        let image: CGImage?
        if (info[kCGImagePropertyOrientation] as? Int ?? 1) != 1 {
            // A "thumbnail" at full size is ImageIO's way of applying the photo's rotation.
            let side = max(width(index), info[kCGImagePropertyPixelHeight] as? Int ?? 0)
            image = CGImageSourceCreateThumbnailAtIndex(source, index, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: side] as CFDictionary)
        } else {
            image = CGImageSourceCreateImageAtIndex(source, index, nil)
        }
        return image.flatMap { try? redraw($0, white: false) }
    }

    /// Redraws as plain 8-bit sRGB, optionally on white for formats without transparency.
    private static func redraw(_ image: CGImage, white: Bool, side: Int? = nil) throws -> CGImage {
        let w = side ?? image.width, h = side ?? image.height
        let alpha: CGImageAlphaInfo = white ? .noneSkipLast : .premultipliedLast
        guard let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: alpha.rawValue)
        else { throw ConvertError.message("Image is too large") }
        if white {
            context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: w, height: h))
        }
        let scale = side == nil ? 1 : Double(w) / Double(max(image.width, image.height))
        let dw = Double(image.width) * scale, dh = Double(image.height) * scale
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: (Double(w) - dw) / 2, y: (Double(h) - dh) / 2, width: dw, height: dh))
        guard let result = context.makeImage() else { throw ConvertError.message("Image is too large") }
        return result
    }

    private static func hasAlpha(_ image: CGImage) -> Bool {
        guard let data = image.dataProvider?.data as Data? else { return false }
        return data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            for y in 0..<image.height {
                for x in 0..<image.width where bytes[y * image.bytesPerRow + x * 4 + 3] != 255 { return true }
            }
            return false
        }
    }

    private static func save(_ image: CGImage, _ type: String, _ url: URL, _ options: [CFString: Any] = [:]) throws {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, type as CFString, 1, nil)
        else { throw ConvertError.message("Can't write to this folder") }
        CGImageDestinationAddImage(destination, image, options as CFDictionary)
        if !CGImageDestinationFinalize(destination) { throw ConvertError.message("Couldn't save the image") }
    }

    private static func saveIcon(_ image: CGImage, _ url: URL) throws {
        let biggest = max(image.width, image.height)
        let sizes = [16, 24, 32, 48, 64, 128, 256].filter { $0 == 16 || $0 <= biggest }
        let pictures: [Data] = try sizes.map { size in
            let data = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)
            else { throw ConvertError.message("Couldn't save the icon") }
            CGImageDestinationAddImage(destination, try redraw(image, white: false, side: size), nil)
            if !CGImageDestinationFinalize(destination) { throw ConvertError.message("Couldn't save the icon") }
            return data as Data
        }
        var file = Data()
        func put16(_ v: Int) { withUnsafeBytes(of: UInt16(v).littleEndian) { file.append(contentsOf: $0) } }
        func put32(_ v: Int) { withUnsafeBytes(of: UInt32(v).littleEndian) { file.append(contentsOf: $0) } }
        put16(0); put16(1); put16(sizes.count)
        var offset = 6 + 16 * sizes.count
        for (size, picture) in zip(sizes, pictures) {
            file.append(contentsOf: [UInt8(size % 256), UInt8(size % 256), 0, 0])
            put16(1); put16(32); put32(picture.count); put32(offset)
            offset += picture.count
        }
        pictures.forEach { file.append($0) }
        try file.write(to: url)
    }

    // MARK: Audio and video

    /// Maps quality 1-100 onto an encoder's own range.
    private static func scale(_ quality: Int, _ worst: Double, _ best: Double) -> Int {
        Int((worst + (best - worst) * Double(quality) / 100).rounded())
    }

    private static func mediaArgs(_ target: String, _ q: Int) throws -> [String] {
        let kbps = "\(scale(q, 64, 256))k"
        let audio = ["-map", "0:a:0", "-c:a"]
        let video = ["-map", "0:v:0", "-map", "0:a?", "-vf", "scale=trunc(iw/2)*2:trunc(ih/2)*2", "-pix_fmt", "yuv420p", "-c:v"]
        switch target {
        case "mp3": return audio + ["libmp3lame", "-b:a", kbps]
        case "wav": return audio + ["pcm_s16le"]
        case "flac": return audio + ["flac"]
        case "m4a": return audio + ["aac", "-b:a", kbps]
        case "ogg": return audio + ["libvorbis", "-q:a", "\(scale(q, 0, 9))"]
        case "opus": return audio + ["libopus", "-b:a", kbps]
        case "mp4", "mov", "mkv":
            return video + ["libx264", "-crf", "\(scale(q, 38, 16))", "-c:a", "aac", "-b:a", kbps]
                + (target == "mkv" ? [] : ["-movflags", "+faststart"])
        case "webm":
            return video + ["libvpx-vp9", "-row-mt", "1", "-cpu-used", "3", "-b:v", "0", "-crf", "\(scale(q, 55, 20))", "-c:a", "libopus", "-b:a", kbps]
        case "avi": return video + ["mpeg4", "-q:v", "\(scale(q, 20, 2))", "-c:a", "libmp3lame", "-b:a", kbps]
        case "webp": return ["-c:v", "libwebp_anim", "-loop", "0", "-quality", "\(q)"]
        case "gif":
            return ["-filter_complex", "[0:v:0]fps=12,scale='min(640,iw)':-2:flags=lanczos,split[a][b];[a]palettegen[p];[b][p]paletteuse", "-loop", "0"]
        default: throw ConvertError.message("Unknown format \(target)")
        }
    }

    private func runFfmpeg(_ input: URL, _ args: [String], _ output: URL, _ progress: ((Int) -> Void)?) throws {
        let process = Process(), pipe = Pipe()
        process.executableURL = ffmpeg
        process.arguments = ["-hide_banner", "-nostdin", "-y", "-i", input.path] + args + [output.path]
        process.standardError = pipe
        process.standardOutput = FileHandle.nullDevice
        lock.lock()
        if stop { lock.unlock(); throw ConvertError.cancelled }
        do { try process.run() } catch { lock.unlock(); throw ConvertError.message("Couldn't start ffmpeg") }
        running = process
        lock.unlock()

        let time = try! NSRegularExpression(pattern: #"(Duration: |time=)(\d+):(\d+):(\d+\.?\d*)"#)
        var last = "", reason: String?, total = 0.0, buffer = Data()
        func read(_ line: String) {
            let text = line.trimmingCharacters(in: .whitespaces)
            if !text.isEmpty { last = text }
            if line.contains("matches no streams") { reason = "This file has no matching audio or video" }
            if line.contains("Unknown encoder") || line.contains("Encoder not found") || line.contains("Option not found") {
                reason = "Your ffmpeg can't make \(output.pathExtension.uppercased()); install ffmpeg-full"
            }
            guard let m = time.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) else { return }
            let part = (1...4).map { String(line[Range(m.range(at: $0), in: line)!]) }
            let seconds = Double(part[1])! * 3600 + Double(part[2])! * 60 + Double(part[3])!
            if part[0].hasPrefix("D") { if total == 0 { total = seconds } }
            else if total > 0 { progress?(min(99, Int(seconds * 100 / total))) }
        }
        while true {
            let data = pipe.fileHandleForReading.availableData
            if data.isEmpty { break }
            buffer.append(data)
            // ffmpeg ends progress lines with a carriage return.
            while let end = buffer.firstIndex(where: { $0 == 10 || $0 == 13 }) {
                read(String(decoding: buffer[buffer.startIndex..<end], as: UTF8.self))
                buffer.removeSubrange(buffer.startIndex...end)
            }
        }
        read(String(decoding: buffer, as: UTF8.self))
        process.waitUntilExit()
        lock.lock(); running = nil; lock.unlock()
        if cancelled { throw ConvertError.cancelled }
        if process.terminationStatus != 0 { throw ConvertError.message(reason ?? (last.isEmpty ? "ffmpeg failed" : last)) }
    }
}
