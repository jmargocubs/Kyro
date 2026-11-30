#if KYRO_STANDALONE_TESTS
import Foundation
import ImageIO

@main @MainActor enum KyroMusicChoiceOCRHostChecks {
    static func main() throws {
        precondition(!KyroMusicChoiceOCR.productionEnabled, "Failed-accuracy prototype must remain disabled")
        guard CommandLine.arguments.count > 1 else { print("Pass authorized Music Choice image paths."); exit(64) }
        for path in CommandLine.arguments.dropFirst() {
            guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { fatalError("Unreadable image") }
            let start = ProcessInfo.processInfo.systemUptime
            let (reading, lines) = try KyroMusicChoiceOCR.recognize(image)
            print("IMAGE \(URL(fileURLWithPath: path).lastPathComponent) \(image.width)x\(image.height) vision_ms=\(Int((ProcessInfo.processInfo.systemUptime - start) * 1000))")
            for line in lines { print("TEXT \(String(format: "%.2f", line.confidence)) x=\(String(format: "%.2f", line.box.minX)) y=\(String(format: "%.2f", line.box.midY)) \(line.text)") }
            if let reading {
                if path.contains("broadcast-titanium") {
                    precondition(reading.track.title == "Titanium" && reading.track.artist == "David Guetta / Sia")
                    precondition(reading.track.album == "Nothing But The Beat" && reading.track.releaseYear == 2012)
                }
                if path.contains("broadcast-chris-young") {
                    precondition(reading.track.title == "I'm Comin' Over" && reading.track.album == "I'm Comin' Over" && reading.track.releaseYear == 2015)
                }
                print("READ title=\(reading.track.title) artist=\(reading.track.artist ?? "") album=\(reading.track.album ?? "") year=\(reading.track.releaseYear ?? 0) layout=\(reading.layout)")
                var confirmation = KyroMusicChoiceOCR.Confirmation()
                precondition(!confirmation.consume(reading, sourceTime: 1))
                precondition(!confirmation.consume(reading, sourceTime: 1))
                precondition(confirmation.consume(reading, sourceTime: 16))
                precondition(!confirmation.consume(nil, sourceTime: 31))
                precondition(!confirmation.consume(reading, sourceTime: 46))
            } else { print("READ rejected") }
            fflush(stdout)
            if path.contains("broadcast-titanium") { precondition(reading != nil) }
            // The re-encoded low-resolution photo produced conflicting Nothing/Noting album text.
            // This is a negative transport fixture, not a claimed successful end-to-end recognition.
            if path.contains("decoded-frame") { precondition(reading == nil) }
            let trivia = lines.filter { $0.text.lowercased().contains("fact") || $0.text.lowercased().contains("did you know") || $0.text.lowercased().contains("music") || $0.text.lowercased().contains("choice") }
            precondition(KyroMusicChoiceOCR.parse(trivia) == nil)
        }
        precondition(KyroMusicChoiceOCR.parse([]) == nil)
        print("Confirmation/reset checks passed for every accepted reading; unknown layouts fail closed.")
    }
}
#endif
