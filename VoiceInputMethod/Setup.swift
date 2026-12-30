import AppKit
import Carbon.HIToolbox

@main
enum Setup {
    @MainActor static func main() throws {
        if CommandLine.arguments.count == 3 && CommandLine.arguments[1] == "icon" {
            let icon = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
                NSColor.black.set()
                NSBezierPath(roundedRect: NSRect(x: 6, y: 6, width: 6, height: 11), xRadius: 3, yRadius: 3).fill()
                let path = NSBezierPath()
                path.lineWidth = 1.6
                path.lineCapStyle = .round
                path.move(to: NSPoint(x: 3.5, y: 9))
                path.appendArc(withCenter: NSPoint(x: 9, y: 9), radius: 5.5, startAngle: 180, endAngle: 360)
                path.move(to: NSPoint(x: 9, y: 3.5))
                path.line(to: NSPoint(x: 9, y: 1))
                path.stroke()
                return true
            }
            try icon.tiffRepresentation!.write(to: URL(fileURLWithPath: CommandLine.arguments[2]))
            return
        }
        let original = VoiceInputSource.current
        if CommandLine.arguments.last == "enable" {
            let status = VoiceInputSource.enable()
            print("Enable status: \(status)")
            // TIS announces newly enabled sources on the next run-loop iteration.
            for _ in 0..<30 where VoiceInputSource.find() == nil {
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
            }
            if let original, VoiceInputSource.selected, VoiceInputSource.identifier(original) != VoiceBridge.inputID {
                _ = TISSelectInputSource(original)
            }
        }
        print("Registered: \(VoiceInputSource.find(includeDisabled: true) != nil), enabled: \(VoiceInputSource.find() != nil), selected: \(VoiceInputSource.selected)")
        if let original {
            print("Input source unchanged: \(VoiceInputSource.identifier(original) == VoiceInputSource.current.flatMap(VoiceInputSource.identifier))")
        }
        if VoiceInputSource.find() == nil { exit(1) }
    }
}
