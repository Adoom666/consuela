import Cocoa
import CoreAudio
import AudioToolbox

// MARK: - macOS System Output Mute & Volume Check
enum SystemAudio {
    static func isMuted() -> Bool {
        var deviceID = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &deviceID) == noErr,
              deviceID != kAudioObjectUnknown else {
            return false
        }

        // Check explicit mute property (master element 0, then channel 1)
        for element: UInt32 in [kAudioObjectPropertyElementMain, 1] {
            var muteAddr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyMute,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: element
            )
            if AudioObjectHasProperty(deviceID, &muteAddr) {
                var muted: UInt32 = 0
                var mSize = UInt32(MemoryLayout<UInt32>.size)
                if AudioObjectGetPropertyData(deviceID, &muteAddr, 0, nil, &mSize, &muted) == noErr, muted != 0 {
                    return true
                }
            }
        }

        // Also treat virtual main volume <= 1% as muted
        var volAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectHasProperty(deviceID, &volAddr) {
            var vol: Float32 = 1.0
            var vSize = UInt32(MemoryLayout<Float32>.size)
            if AudioObjectGetPropertyData(deviceID, &volAddr, 0, nil, &vSize, &vol) == noErr, vol <= 0.01 {
                return true
            }
        }
        return false
    }
}

// MARK: - Cartoon Speech Bubble View (classic comic bubble with pointed tail)
final class SpeechBubbleView: NSView {
    var text: String = "" { didSet { needsDisplay = true } }
    var tailOnRight: Bool = true { didSet { needsDisplay = true } }

    override var isOpaque: Bool { false }

    static func preferredSize(for text: String, maxWidth: CGFloat = 260) -> NSSize {
        let font = NSFont(name: "AvenirNext-DemiBold", size: 15) ?? NSFont.boldSystemFont(ofSize: 15)
        let attrs: [NSAttributedString.Key: Any] = [.font: font]
        let rect = (text as NSString).boundingRect(
            with: NSSize(width: maxWidth - 36, height: 400),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: attrs
        )
        let w = max(92, min(maxWidth, ceil(rect.width) + 38)) + 18 // +18 for comic tail
        let h = max(48, ceil(rect.height) + 28)
        return NSSize(width: w, height: h)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.clear.set()
        dirtyRect.fill()
        guard !text.isEmpty, let ctx = NSGraphicsContext.current?.cgContext else { return }

        let tailW: CGFloat = 20
        let pad: CGFloat = 4
        let bodyX: CGFloat = tailOnRight ? pad : (pad + tailW)
        let bodyW = bounds.width - tailW - pad * 2
        let bodyY: CGFloat = pad
        let bodyH = bounds.height - pad * 2
        let r: CGFloat = min(16, bodyH * 0.42)

        let path = CGMutablePath()
        let left = bodyX
        let right = bodyX + bodyW
        let bottom = bodyY
        let top = bodyY + bodyH
        let tailMidY = bottom + min(bodyH * 0.38, 24)
        let tailHalf: CGFloat = 7.5

        // Build continuous closed rounded rect + seamless comic tail pointing toward her mouth
        path.move(to: CGPoint(x: left + r, y: top))
        path.addLine(to: CGPoint(x: right - r, y: top))
        path.addArc(tangent1End: CGPoint(x: right, y: top), tangent2End: CGPoint(x: right, y: top - r), radius: r)

        if tailOnRight {
            path.addLine(to: CGPoint(x: right, y: tailMidY + tailHalf))
            path.addLine(to: CGPoint(x: right + tailW, y: tailMidY - 8))
            path.addLine(to: CGPoint(x: right, y: tailMidY - tailHalf))
        }

        path.addLine(to: CGPoint(x: right, y: bottom + r))
        path.addArc(tangent1End: CGPoint(x: right, y: bottom), tangent2End: CGPoint(x: right - r, y: bottom), radius: r)
        path.addLine(to: CGPoint(x: left + r, y: bottom))
        path.addArc(tangent1End: CGPoint(x: left, y: bottom), tangent2End: CGPoint(x: left, y: bottom + r), radius: r)

        if !tailOnRight {
            path.addLine(to: CGPoint(x: left, y: tailMidY - tailHalf))
            path.addLine(to: CGPoint(x: left - tailW, y: tailMidY - 8))
            path.addLine(to: CGPoint(x: left, y: tailMidY + tailHalf))
        }

        path.addLine(to: CGPoint(x: left, y: top - r))
        path.addArc(tangent1End: CGPoint(x: left, y: top), tangent2End: CGPoint(x: left + r, y: top), radius: r)
        path.closeSubpath()

        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -2), blur: 6, color: NSColor.black.withAlphaComponent(0.28).cgColor)
        ctx.addPath(path)
        ctx.setFillColor(NSColor.white.cgColor)
        ctx.fillPath()
        ctx.restoreGState()

        ctx.saveGState()
        ctx.addPath(path)
        ctx.setStrokeColor(NSColor(calibratedWhite: 0.08, alpha: 1.0).cgColor)
        ctx.setLineWidth(2.8)
        ctx.setLineJoin(.round)
        ctx.strokePath()
        ctx.restoreGState()

        // Draw crisp cartoon dialogue text centered inside the bubble body
        let font = NSFont(name: "AvenirNext-DemiBold", size: 15) ?? NSFont.boldSystemFont(ofSize: 15)
        let para = NSMutableParagraphStyle()
        para.alignment = .center
        para.lineBreakMode = .byWordWrapping
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor(calibratedWhite: 0.08, alpha: 1.0),
            .paragraphStyle: para,
        ]
        let textW = bodyW - 24
        let measured = (text as NSString).boundingRect(
            with: NSSize(width: textW, height: bodyH - 12),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: attrs
        )
        let textRect = NSRect(
            x: bodyX + 12,
            y: bodyY + (bodyH - measured.height) * 0.5 - 1,
            width: textW,
            height: ceil(measured.height) + 4
        )
        (text as NSString).draw(in: textRect, withAttributes: attrs)
    }
}

// MARK: - Sprite View (frameless transparent sprite + flip, tilt, bob, glow, scaled heat/cool particles)
final class SpriteView: NSView {
    var image: NSImage? { didSet { needsDisplay = true } }
    var flipX: Bool = false { didSet { needsDisplay = true } }
    var xOffset: CGFloat = 0 { didSet { needsDisplay = true } }
    var yOffset: CGFloat = 0 { didSet { needsDisplay = true } }
    var rotationDeg: CGFloat = 0 { didSet { needsDisplay = true } }
    var glowColor: NSColor? = nil { didSet { needsDisplay = true } }
    var glowAlpha: CGFloat = 0 { didSet { needsDisplay = true } }
    var particleMode: String = "" { didSet { needsDisplay = true } } // "heat" | "cool" | "inferno" | "smoke" | ""
    var particleTick: Int = 0 { didSet { needsDisplay = true } }

    override var isOpaque: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.clear.set()
        dirtyRect.fill()
        guard let img = image else { return }
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()

        let scaleRef = max(0.25, bounds.height / 215.0)
        let padY: CGFloat = max(4.0, 10.0 * scaleRef)
        let availH = max(16.0, bounds.height - padY)
        let imgSize = img.size
        let aspect = imgSize.height > 0 ? (imgSize.width / imgSize.height) : (353.0 / 512.0)
        let drawH = availH
        let drawW = min(bounds.width - max(4.0, 12.0 * scaleRef), drawH * aspect)
        let originX = (bounds.width - drawW) * 0.5 + xOffset * scaleRef
        let originY = yOffset * scaleRef

        // Optional soft radial glow (e.g. warm light for lights_on, heat/cool aura)
        if let gc = glowColor, glowAlpha > 0.01 {
            let cx = bounds.width * 0.5
            let cy = drawH * 0.58 + originY
            let radius = drawW * 0.62
            let colors = [gc.withAlphaComponent(glowAlpha).cgColor, gc.withAlphaComponent(0).cgColor] as CFArray
            if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0.0, 1.0]) {
                ctx.drawRadialGradient(
                    grad,
                    startCenter: CGPoint(x: cx, y: cy),
                    startRadius: 4 * scaleRef,
                    endCenter: CGPoint(x: cx, y: cy),
                    endRadius: radius,
                    options: []
                )
            }
        }

        // Draw blazing backdrop inferno flames BEHIND Kerry when shredding!
        if particleMode == "inferno" {
            ctx.saveGState()
            let t = CGFloat(particleTick) / 30.0
            for i in 0..<10 {
                let fi = CGFloat(i)
                let spread = (fi / 9.0) * 0.78 + 0.11
                let cycle = (t * (1.7 + CGFloat(i % 3) * 0.25) + fi * 0.19).truncatingRemainder(dividingBy: 1.0)
                let px = bounds.width * spread + sin(t * 7.5 + fi * 1.9) * 10.0 * scaleRef
                let py = bounds.height * 0.04 + cycle * (bounds.height * 0.62)
                let alpha = (1.0 - cycle * 0.85) * 0.92
                let sz: CGFloat = (1.15 - cycle * 0.55) * 20.0 * scaleRef
                // Outer crimson-red flame tongue
                ctx.setFillColor(NSColor(calibratedRed: 0.98, green: 0.20, blue: 0.03, alpha: alpha).cgColor)
                ctx.beginPath()
                ctx.move(to: CGPoint(x: px, y: py + sz * 1.85))
                ctx.addQuadCurve(to: CGPoint(x: px, y: py - sz * 0.5), control: CGPoint(x: px + sz * 0.95, y: py + sz * 0.2))
                ctx.addQuadCurve(to: CGPoint(x: px, y: py + sz * 1.85), control: CGPoint(x: px - sz * 0.95, y: py + sz * 0.2))
                ctx.fillPath()
                // Mid bright orange flame
                ctx.setFillColor(NSColor(calibratedRed: 1.0, green: 0.52, blue: 0.05, alpha: alpha).cgColor)
                ctx.beginPath()
                ctx.move(to: CGPoint(x: px, y: py + sz * 1.25))
                ctx.addQuadCurve(to: CGPoint(x: px, y: py - sz * 0.35), control: CGPoint(x: px + sz * 0.58, y: py + sz * 0.1))
                ctx.addQuadCurve(to: CGPoint(x: px, y: py + sz * 1.25), control: CGPoint(x: px - sz * 0.58, y: py + sz * 0.1))
                ctx.fillPath()
                // Inner bright yellow core
                ctx.setFillColor(NSColor(calibratedRed: 1.0, green: 0.92, blue: 0.25, alpha: alpha).cgColor)
                ctx.fillEllipse(in: CGRect(x: px - sz * 0.26, y: py - sz * 0.2, width: sz * 0.52, height: sz * 0.72))
            }
            ctx.restoreGState()
        }

        // Pivot around bottom center (feet) for natural sway/lean
        let pivotX = bounds.width * 0.5
        let pivotY = originY
        ctx.translateBy(x: pivotX, y: pivotY)
        if abs(rotationDeg) > 0.01 {
            ctx.rotate(by: rotationDeg * .pi / 180.0)
        }
        if flipX {
            ctx.scaleBy(x: -1, y: 1)
        }
        let drawRect = NSRect(x: originX - pivotX, y: 0, width: drawW, height: drawH)
        img.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1.0)
        ctx.restoreGState()

        // Animated 30fps foreground particle overlay for heat (rising flames), cool (falling snowflakes), inferno embers, and Psychonaut backpack smoke
        if particleMode == "heat" || particleMode == "cool" || particleMode == "inferno" || particleMode == "smoke" {
            ctx.saveGState()
            let t = CGFloat(particleTick) / 30.0
            let fxX: CGFloat = flipX ? (bounds.width * 0.24) : (bounds.width * 0.76)
            if particleMode == "smoke" {
                // Billowing teal-green cartoon smoke puffs rising from the Psychonaut's backpack exhaust pipe!
                let pipeX: CGFloat = flipX ? (bounds.width * 0.68) : (bounds.width * 0.32)
                let pipeY: CGFloat = bounds.height * 0.78
                for i in 0..<10 {
                    let fi = CGFloat(i)
                    let cycle = (t * 0.75 + fi * 0.10).truncatingRemainder(dividingBy: 1.0)
                    let driftDir: CGFloat = flipX ? 1.0 : -1.0
                    let px = pipeX + (driftDir * cycle * 26.0 + sin(t * 2.8 + fi * 1.4) * (6.0 + cycle * 10.0)) * scaleRef
                    let py = pipeY + cycle * (bounds.height * 0.24)
                    let alpha = sin(cycle * .pi) * 0.82
                    let r: CGFloat = (6.5 + cycle * 15.5) * scaleRef
                    // Dark teal outer comic puff
                    ctx.setFillColor(NSColor(calibratedRed: 0.04, green: 0.42, blue: 0.38, alpha: alpha * 0.75).cgColor)
                    ctx.fillEllipse(in: CGRect(x: px - r * 1.12, y: py - r * 1.02, width: r * 2.24, height: r * 2.04))
                    // Bright cyan-emerald inner smoke puff
                    ctx.setFillColor(NSColor(calibratedRed: 0.22, green: 0.92, blue: 0.78, alpha: alpha * 0.90).cgColor)
                    ctx.fillEllipse(in: CGRect(x: px - r * 0.88, y: py - r * 0.82, width: r * 1.76, height: r * 1.64))
                    // Pale mint highlight wisp
                    ctx.setFillColor(NSColor(calibratedRed: 0.70, green: 1.0, blue: 0.92, alpha: alpha * 0.65).cgColor)
                    ctx.fillEllipse(in: CGRect(x: px - r * 0.45, y: py - r * 0.22, width: r * 0.85, height: r * 0.75))
                }
            } else if particleMode == "inferno" {
                // Foreground tongues along his boots + rising glowing embers!
                for i in 0..<7 {
                    let fi = CGFloat(i)
                    let cycle = (t * 2.1 + fi * 0.17).truncatingRemainder(dividingBy: 1.0)
                    let px = bounds.width * (0.14 + (fi / 6.0) * 0.72) + sin(t * 9.0 + fi * 2.1) * 7.0 * scaleRef
                    let py = bounds.height * 0.02 + cycle * (bounds.height * 0.28)
                    let alpha = (1.0 - cycle) * 0.88
                    let sz: CGFloat = (1.0 - cycle * 0.5) * 14.0 * scaleRef
                    ctx.setFillColor(NSColor(calibratedRed: 1.0, green: 0.36, blue: 0.04, alpha: alpha).cgColor)
                    ctx.beginPath()
                    ctx.move(to: CGPoint(x: px, y: py + sz * 1.5))
                    ctx.addQuadCurve(to: CGPoint(x: px, y: py - sz * 0.4), control: CGPoint(x: px + sz * 0.8, y: py))
                    ctx.addQuadCurve(to: CGPoint(x: px, y: py + sz * 1.5), control: CGPoint(x: px - sz * 0.8, y: py))
                    ctx.fillPath()
                    ctx.setFillColor(NSColor(calibratedRed: 1.0, green: 0.92, blue: 0.30, alpha: alpha).cgColor)
                    ctx.fillEllipse(in: CGRect(x: px - sz * 0.24, y: py - sz * 0.2, width: sz * 0.48, height: sz * 0.65))
                }
                for i in 0..<8 {
                    let fi = CGFloat(i)
                    let cycle = (t * 1.3 + fi * 0.13).truncatingRemainder(dividingBy: 1.0)
                    let px = bounds.width * (0.12 + (fi / 7.0) * 0.76) + sin(t * 6.0 + fi * 2.7) * 14.0 * scaleRef
                    let py = bounds.height * 0.15 + cycle * (bounds.height * 0.80)
                    let alpha = (1.0 - cycle) * 0.95
                    let er: CGFloat = (2.2 + CGFloat(i % 2)) * scaleRef
                    ctx.setFillColor(NSColor(calibratedRed: 1.0, green: 0.82, blue: 0.18, alpha: alpha).cgColor)
                    ctx.fillEllipse(in: CGRect(x: px - er, y: py - er, width: er * 2, height: er * 2))
                }
            } else if particleMode == "heat" {
                for i in 0..<5 {
                    let fi = CGFloat(i)
                    let cycle = (t * 1.45 + fi * 0.23).truncatingRemainder(dividingBy: 1.0)
                    let px = fxX + (sin(t * 5.0 + fi * 1.7) * 14.0 + (fi - 2.0) * 9.0) * scaleRef
                    let py = bounds.height * 0.36 + cycle * (bounds.height * 0.44)
                    let alpha = (1.0 - cycle) * 0.92
                    let sz: CGFloat = (1.0 - cycle * 0.45) * 12.0 * scaleRef
                    ctx.setFillColor(NSColor(calibratedRed: 1.0, green: 0.36, blue: 0.06, alpha: alpha).cgColor)
                    ctx.beginPath()
                    ctx.move(to: CGPoint(x: px, y: py + sz * 1.35))
                    ctx.addQuadCurve(to: CGPoint(x: px, y: py - sz * 0.5), control: CGPoint(x: px + sz * 0.85, y: py))
                    ctx.addQuadCurve(to: CGPoint(x: px, y: py + sz * 1.35), control: CGPoint(x: px - sz * 0.85, y: py))
                    ctx.fillPath()
                    ctx.setFillColor(NSColor(calibratedRed: 1.0, green: 0.88, blue: 0.22, alpha: alpha).cgColor)
                    ctx.fillEllipse(in: CGRect(x: px - sz * 0.28, y: py - sz * 0.25, width: sz * 0.56, height: sz * 0.75))
                }
            } else if particleMode == "cool" {
                for i in 0..<6 {
                    let fi = CGFloat(i)
                    let cycle = (t * 0.95 + fi * 0.19).truncatingRemainder(dividingBy: 1.0)
                    let px = fxX + (sin(t * 3.2 + fi * 1.5) * 16.0 + (fi - 2.5) * 8.0) * scaleRef
                    let py = bounds.height * 0.82 - cycle * (bounds.height * 0.54)
                    let alpha = sin(cycle * .pi) * 0.95
                    let r: CGFloat = (5.5 + (i % 2 == 0 ? 2.0 : 0.0)) * scaleRef
                    ctx.setStrokeColor(NSColor(calibratedRed: 0.65, green: 0.93, blue: 1.0, alpha: alpha).cgColor)
                    ctx.setLineWidth(max(1.0, 1.6 * scaleRef))
                    for k in 0..<3 {
                        let ang = CGFloat(k) * (.pi / 3.0) + t * 1.2 + fi
                        let dx = cos(ang) * r
                        let dy = sin(ang) * r
                        ctx.move(to: CGPoint(x: px - dx, y: py - dy))
                        ctx.addLine(to: CGPoint(x: px + dx, y: py + dy))
                    }
                    ctx.strokePath()
                }
            }
            ctx.restoreGState()
        }
    }
}

// MARK: - Menu Size Slider View (Small Consuela ───●─── Large Consuela, no numbers)
final class SizeSliderMenuView: NSView {
    let slider: NSSlider
    private let onValueChanged: (Double) -> Void

    init(icon: NSImage, initialValue: Double, onValueChanged: @escaping (Double) -> Void) {
        self.onValueChanged = onValueChanged
        self.slider = NSSlider(value: initialValue, minValue: 1.0, maxValue: 100.0, target: nil, action: nil)
        super.init(frame: NSRect(x: 0, y: 0, width: 248, height: 46))

        let smallIcon = NSImageView(frame: NSRect(x: 16, y: 14, width: 14, height: 18))
        smallIcon.image = icon
        smallIcon.imageScaling = .scaleProportionallyUpOrDown
        addSubview(smallIcon)

        slider.frame = NSRect(x: 36, y: 12, width: 164, height: 22)
        slider.isContinuous = true
        slider.target = self
        slider.action = #selector(sliderMoved(_:))
        addSubview(slider)

        let largeIcon = NSImageView(frame: NSRect(x: 206, y: 5, width: 28, height: 36))
        largeIcon.image = icon
        largeIcon.imageScaling = .scaleProportionallyUpOrDown
        addSubview(largeIcon)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func sliderMoved(_ sender: NSSlider) {
        onValueChanged(sender.doubleValue)
    }
}
