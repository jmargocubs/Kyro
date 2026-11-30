// Generates SYNTHETIC Music Choice-style frames for OCR + catalogue accuracy checks.
// These are locally rendered test images, not broadcast captures. Each song is drawn in
// one of two observed layouts, then degraded (downscale, JPEG, blur, H.264, SD squeeze).
//
//   xcrun swiftc -parse-as-library -O scripts/make-musicchoice-ocr-fixtures.swift -o <tool>
//   <tool> <output-dir> [holdout]   → PNG/JPEG frames + manifest.tsv
import AppKit
import AVFoundation
import CoreImage
import CoreText
import ImageIO
import UniformTypeIdentifiers

struct Song {
    let artist, title, album: String
    let year: Int
    let layout: String   // quoted-header | labeled-band
    let channel: String
    let exists: Bool     // false: fabricated, must be refused
}

let songs: [Song] = [
    .init(artist: "The Weeknd", title: "Blinding Lights", album: "After Hours", year: 2020, layout: "quoted-header", channel: "HIT LIST", exists: true),
    .init(artist: "Mark Ronson / Bruno Mars", title: "Uptown Funk", album: "Uptown Special", year: 2015, layout: "labeled-band", channel: "POP HITS", exists: true),
    .init(artist: "Adele", title: "Rolling in the Deep", album: "21", year: 2011, layout: "quoted-header", channel: "ADULT ALTERNATIVE", exists: true),
    .init(artist: "Dua Lipa", title: "Don't Start Now", album: "Future Nostalgia", year: 2020, layout: "labeled-band", channel: "DANCE / EDM", exists: true),
    .init(artist: "The Killers", title: "Mr. Brightside", album: "Hot Fuss", year: 2004, layout: "quoted-header", channel: "ALTERNATIVE", exists: true),
    .init(artist: "Taylor Swift", title: "Love Story", album: "Fearless", year: 2008, layout: "labeled-band", channel: "TODAY'S COUNTRY", exists: true),
    .init(artist: "Lady Gaga / Bradley Cooper", title: "Shallow", album: "A Star Is Born Soundtrack", year: 2018, layout: "quoted-header", channel: "HIT LIST", exists: true),
    .init(artist: "Lil Nas X / Billy Ray Cyrus", title: "Old Town Road", album: "7", year: 2019, layout: "labeled-band", channel: "HIP-HOP AND R&B", exists: true),
    .init(artist: "Queen", title: "Bohemian Rhapsody", album: "A Night at the Opera", year: 1975, layout: "quoted-header", channel: "CLASSIC ROCK", exists: true),
    .init(artist: "Olivia Rodrigo", title: "drivers license", album: "SOUR", year: 2021, layout: "labeled-band", channel: "TEEN BEATS", exists: true),
    .init(artist: "Beyoncé / JAY-Z", title: "Crazy in Love", album: "Dangerously in Love", year: 2003, layout: "quoted-header", channel: "R&B SOUL", exists: true),
    .init(artist: "Outkast", title: "Hey Ya!", album: "Speakerboxxx/The Love Below", year: 2003, layout: "labeled-band", channel: "HIP-HOP CLASSICS", exists: true),
    .init(artist: "The Velvet Quarry", title: "Glass Harbor Lights", album: "Northbound Static", year: 2019, layout: "quoted-header", channel: "ROCK", exists: false),
    .init(artist: "Juniper Vale", title: "Midnight Ferris Wheel", album: "Paper Satellites", year: 2022, layout: "labeled-band", channel: "INDIE", exists: false),
]

/// Added after the matcher rules were tuned on `songs`; reported without further tuning.
let holdout: [Song] = [
    .init(artist: "Dua Lipa / DaBaby", title: "Levitating", album: "Future Nostalgia", year: 2020, layout: "quoted-header", channel: "HIT LIST", exists: true),
    .init(artist: "Coldplay", title: "Viva la Vida", album: "Viva la Vida or Death and All His Friends", year: 2008, layout: "labeled-band", channel: "ALTERNATIVE", exists: true),
    .init(artist: "Billie Eilish", title: "bad guy", album: "WHEN WE ALL FALL ASLEEP, WHERE DO WE GO?", year: 2019, layout: "quoted-header", channel: "POP HITS", exists: true),
    .init(artist: "The White Stripes", title: "Seven Nation Army", album: "Elephant", year: 2003, layout: "labeled-band", channel: "ROCK", exists: true),
    .init(artist: "Luis Fonsi / Daddy Yankee", title: "Despacito", album: "VIDA", year: 2019, layout: "quoted-header", channel: "POP LATINO", exists: true),
    .init(artist: "Beyoncé", title: "Single Ladies (Put a Ring on It)", album: "I Am... Sasha Fierce", year: 2008, layout: "labeled-band", channel: "R&B SOUL", exists: true),
    .init(artist: "AC/DC", title: "Thunderstruck", album: "The Razors Edge", year: 1990, layout: "quoted-header", channel: "CLASSIC ROCK", exists: true),
    .init(artist: "Marisol Keane", title: "Copper Lantern Parade", album: "Tidewater Hymns", year: 2021, layout: "labeled-band", channel: "INDIE", exists: false),
]

let width = 1280, height = 720

func context(_ w: Int, _ h: Int) -> CGContext {
    CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
}

/// Draws text with its top-left at (x, yTop), both as fractions of the frame, top-origin.
func text(_ c: CGContext, _ s: String, x: Double, yTop: Double, size: Double, bold: Bool = true,
          color: NSColor = .white, family: String = "Helvetica") {
    let font = NSFont(name: bold ? family + "-Bold" : family, size: size) ?? NSFont.boldSystemFont(ofSize: size)
    let line = CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: color]))
    c.textPosition = CGPoint(x: x * Double(width), y: Double(height) * (1 - yTop) - font.ascender)
    CTLineDraw(line, c)
}

func render(_ song: Song) -> CGImage {
    let c = context(width, height)
    let full = CGRect(x: 0, y: 0, width: width, height: height)
    func rect(_ x: Double, _ yTop: Double, _ w: Double, _ h: Double) -> CGRect {
        CGRect(x: x * Double(width), y: Double(height) * (1 - yTop - h), width: w * Double(width), height: h * Double(height))
    }
    if song.layout == "quoted-header" {
        c.setFillColor(NSColor(red: 0.05, green: 0.06, blue: 0.12, alpha: 1).cgColor); c.fill(full)
        c.setFillColor(NSColor(red: 0.45, green: 0.95, blue: 0.65, alpha: 1).cgColor); c.fill(rect(0.08, 0.04, 0.84, 0.06))
        text(c, song.channel, x: 0.10, yTop: 0.045, size: 34, color: .black)
        c.setFillColor(NSColor(white: 0.45, alpha: 1).cgColor); c.fill(rect(0.10, 0.12, 0.10, 0.17))
        text(c, song.artist, x: 0.22, yTop: 0.12, size: 28)
        text(c, "\"\(song.title)\"", x: 0.22, yTop: 0.18, size: 28)
        text(c, "\(song.album) (\(song.year))", x: 0.22, yTop: 0.24, size: 28)
        c.setStrokeColor(NSColor(white: 0.5, alpha: 1).cgColor); c.stroke(rect(0.08, 0.32, 0.84, 0.6))
        text(c, "MC", x: 0.18, yTop: 0.46, size: 110, family: "Georgia")
        text(c, "Music Choice", x: 0.17, yTop: 0.68, size: 44, family: "Georgia")
        text(c, "DID YOU KNOW?", x: 0.58, yTop: 0.40, size: 30, color: NSColor(red: 0.45, green: 0.95, blue: 0.65, alpha: 1))
        for (i, line) in ["\(song.artist.split(separator: "/").first!.trimmingCharacters(in: .whitespaces)) first", "performed this song live",
                          "on a late-night show", "before its official release."].enumerated() {
            text(c, line, x: 0.58, yTop: 0.47 + Double(i) * 0.06, size: 24)
        }
    } else {
        c.setFillColor(NSColor(red: 0.35, green: 0.08, blue: 0.42, alpha: 1).cgColor); c.fill(full)
        text(c, "MUSIC", x: 0.10, yTop: 0.06, size: 48, family: "Futura")
        text(c, "CHOICE", x: 0.10, yTop: 0.13, size: 48, family: "Futura")
        text(c, song.channel, x: 0.58, yTop: 0.10, size: 42)
        c.setFillColor(NSColor(white: 1, alpha: 1).cgColor); c.fill(rect(0.10, 0.24, 0.45, 0.38))
        c.setFillColor(NSColor(red: 0.6, green: 0.2, blue: 0.6, alpha: 1).cgColor); c.fill(rect(0.11, 0.26, 0.43, 0.34))
        text(c, "ARTIST FACT", x: 0.58, yTop: 0.24, size: 34)
        for (i, line) in ["This track spent several", "weeks on the charts and", "was certified multi-platinum."].enumerated() {
            text(c, line, x: 0.58, yTop: 0.31 + Double(i) * 0.06, size: 26)
        }
        text(c, "Song :  \(song.title)", x: 0.10, yTop: 0.68, size: 30)
        text(c, "Artist :  \(song.artist)", x: 0.10, yTop: 0.74, size: 30)
        text(c, "Album :  \(song.album)", x: 0.10, yTop: 0.80, size: 30)
        c.setFillColor(NSColor(white: 0.85, alpha: 1).cgColor); c.fill(rect(0.70, 0.64, 0.16, 0.28))
    }
    return c.makeImage()!
}

func scaled(_ image: CGImage, _ w: Int, _ h: Int) -> CGImage {
    let c = context(w, h); c.interpolationQuality = .medium
    c.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h)); return c.makeImage()!
}

func write(_ image: CGImage, _ url: URL, jpeg: Double?) {
    let type = jpeg == nil ? UTType.png : UTType.jpeg
    let dest = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, image, jpeg.map { [kCGImageDestinationLossyCompressionQuality: $0] as CFDictionary })
    precondition(CGImageDestinationFinalize(dest))
}

func reload(_ url: URL) -> CGImage {
    CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithURL(url as CFURL, nil)!, 0, nil)!
}

let ci = CIContext()
func filtered(_ image: CGImage, blur: Double = 0, noise: Double = 0) -> CGImage {
    var out = CIImage(cgImage: image)
    if blur > 0 { out = out.clampedToExtent().applyingGaussianBlur(sigma: blur).cropped(to: CIImage(cgImage: image).extent) }
    if noise > 0, let random = CIFilter(name: "CIRandomGenerator")?.outputImage {
        let grain = random.cropped(to: out.extent).applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: noise, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: noise, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: noise, w: 0), "inputBiasVector": CIVector(x: -noise / 2, y: -noise / 2, z: -noise / 2, w: 0)])
        out = grain.applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: out])
    }
    return ci.createCGImage(out, from: CIImage(cgImage: image).extent)!
}

/// Encodes 3 s of the still at a low H.264 bitrate, then decodes a non-keyframe with AVFoundation.
func h264(_ image: CGImage, _ url: URL, w: Int, h: Int, bitrate: Int) async throws -> CGImage {
    try? FileManager.default.removeItem(at: url)
    let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: w, AVVideoHeightKey: h,
        AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: bitrate, AVVideoMaxKeyFrameIntervalKey: 30]])
    let adapter = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32ARGB, kCVPixelBufferWidthKey as String: w,
        kCVPixelBufferHeightKey as String: h])
    writer.add(input); writer.startWriting(); writer.startSession(atSourceTime: .zero)
    var buffer: CVPixelBuffer?
    CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_32ARGB, nil, &buffer)
    CVPixelBufferLockBaseAddress(buffer!, [])
    let c = CGContext(data: CVPixelBufferGetBaseAddress(buffer!), width: w, height: h, bitsPerComponent: 8,
                      bytesPerRow: CVPixelBufferGetBytesPerRow(buffer!), space: CGColorSpaceCreateDeviceRGB(),
                      bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue)!
    c.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    CVPixelBufferUnlockBaseAddress(buffer!, [])
    for i in 0..<45 {
        while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
        precondition(adapter.append(buffer!, withPresentationTime: CMTime(value: Int64(i), timescale: 15)))
    }
    input.markAsFinished(); await writer.finishWriting()
    precondition(writer.status == .completed)
    let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
    generator.requestedTimeToleranceBefore = .zero; generator.requestedTimeToleranceAfter = .zero
    let frame = try await generator.image(at: CMTime(value: 37, timescale: 15)).image
    try? FileManager.default.removeItem(at: url)
    return frame
}

@main enum Make {
    static func main() async throws {
        let out = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let isHoldout = CommandLine.arguments.count > 2 && CommandLine.arguments[2] == "holdout"
        let set = isHoldout ? holdout : songs
        var manifest = "file\texists\ttitle\tartist\talbum\tyear\tlayout\tdegradation\n"
        for (index, song) in set.enumerated() {
            let base = String(format: "%@%02d-%@", isHoldout ? "hold" : "syn", index + 1, song.layout)
            let clean = render(song)
            var variants: [(String, URL)] = []
            func save(_ name: String, _ image: CGImage, jpeg: Double?) {
                let url = out.appendingPathComponent("\(base)-\(name).\(jpeg == nil ? "png" : "jpg")")
                write(image, url, jpeg: jpeg); variants.append((name, url))
            }
            save("clean720", clean, jpeg: nil)
            save("jpeg360q30", scaled(clean, 640, 360), jpeg: 0.30)
            save("blur270", filtered(scaled(clean, 480, 270), blur: 0.7), jpeg: 0.55)
            save("h264-360-250k", try await h264(clean, out.appendingPathComponent("tmp.mov"), w: 640, h: 360, bitrate: 250_000), jpeg: nil)
            save("sd480-noise", filtered(scaled(clean, 720, 480), noise: 0.12), jpeg: 0.35)
            for (name, url) in variants {
                _ = reload(url)
                manifest += [url.lastPathComponent, song.exists ? "1" : "0", song.title, song.artist, song.album,
                             String(song.year), song.layout, name].joined(separator: "\t") + "\n"
            }
        }
        try manifest.write(to: out.appendingPathComponent("manifest.tsv"), atomically: true, encoding: .utf8)
        print("Wrote \(set.count * 5) synthetic frames to \(out.path)")
    }
}
