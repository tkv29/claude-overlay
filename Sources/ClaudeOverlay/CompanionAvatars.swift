import AppKit
import SwiftUI

/// A companion character: one of the built-in vector characters, or an image/GIF the user dropped
/// into the companions folder.
struct CompanionCharacter: Identifiable, Hashable {
    let id: String
    let name: String
    let url: URL?

    static let dog = CompanionCharacter(id: "dog", name: "Buddy the dog", url: nil)
    static let wizard = CompanionCharacter(id: "wizard", name: "Alder the wizard", url: nil)

    var shortName: String { name.components(separatedBy: " ").first ?? name }

    static var folder: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("Claude Overlay/Companions", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func all() -> [CompanionCharacter] {
        let exts: Set<String> = ["png", "gif", "jpg", "jpeg", "heic", "webp"]
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        let custom = files
            .filter { exts.contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .map { CompanionCharacter(id: "file:\($0.lastPathComponent)",
                                      name: $0.deletingPathExtension().lastPathComponent, url: $0) }
        return [.dog, .wizard] + custom
    }

    static func find(_ id: String) -> CompanionCharacter {
        all().first { $0.id == id } ?? .dog
    }
}

/// Renders a character. `talking` animates while Claude is working; `poke`/`celebrate` are the
/// times of the last click and the last finished reply (each plays a short one-off animation).
struct AvatarView: View {
    let character: CompanionCharacter
    let talking: Bool
    var poke: Date? = nil
    var celebrate: Date? = nil

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60)) { timeline in
            let m = Motion(date: timeline.date, talking: talking, poke: poke, celebrate: celebrate)
            GeometryReader { g in
                let h = g.size.height
                ZStack(alignment: .bottom) {
                    if character.url != nil {
                        Ellipse()
                            .fill(Color.black.opacity(0.22 * m.shadow))
                            .frame(width: g.size.width * 0.5 * m.shadow, height: h * 0.05)
                    }
                    art(t: timeline.date.timeIntervalSinceReferenceDate)
                        .padding(.bottom, character.url != nil ? h * 0.025 : 0)
                        .scaleEffect(x: m.scaleX, y: m.scaleY, anchor: .bottom)
                        .rotationEffect(.degrees(m.rotation), anchor: .bottom)
                        .offset(y: -m.lift * h)
                }
                .frame(width: g.size.width, height: h)
            }
        }
    }

    @ViewBuilder
    private func art(t: Double) -> some View {
        if let url = character.url {
            if url.pathExtension.lowercased() == "gif" {
                AnimatedImage(url: url)
            } else if let img = ImageCache.image(for: url) {
                Image(nsImage: img).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
            }
        } else {
            Canvas { ctx, size in
                ctx.scaleBy(x: size.width / 200, y: size.height / 200)
                if character.id == "wizard" {
                    WizardArt.draw(ctx, t: t, talking: talking)
                } else {
                    DogArt.draw(ctx, t: t, talking: talking)
                }
            }
        }
    }
}

/// Procedural body motion, so even a still picture feels alive.
private struct Motion {
    var scaleX = 1.0, scaleY = 1.0, rotation = 0.0, lift = 0.0
    var shadow: Double { max(0.45, 1 - lift * 3) }

    init(date: Date, talking: Bool, poke: Date?, celebrate: Date?) {
        let t = date.timeIntervalSinceReferenceDate

        // Idle: breathing (squash & stretch from the feet) + slow sway.
        let breath = sin(t * 2.1)
        scaleY = 1 + 0.02 * breath
        scaleX = 1 - 0.012 * breath
        rotation = sin(t * 0.7) * 1.8

        // Every ~7 s a curious head tilt.
        let phase = t.truncatingRemainder(dividingBy: 7.0)
        if phase < 1.0 { rotation += sin(phase * .pi) * 7 }

        // Working: bouncy hops with a wiggle; squash on landing.
        if talking {
            let hop = abs(sin(t * 5.5))
            lift += 0.06 * hop
            rotation += sin(t * 2.75) * 4.5
            let landing = pow(1 - hop, 6)
            scaleY *= 1 - 0.07 * landing
            scaleX *= 1 + 0.05 * landing
        }

        // Click: one big jump with a spin-wobble.
        if let poke {
            let p = date.timeIntervalSince(poke) / 0.65
            if p >= 0, p < 1 {
                lift += sin(p * .pi) * 0.2
                rotation += sin(p * 2 * .pi) * 8
                let squash = p < 0.12 ? (0.12 - p) / 0.12 : (p > 0.88 ? (p - 0.88) / 0.12 : 0)
                scaleY *= 1 - 0.12 * squash
                scaleX *= 1 + 0.08 * squash
            }
        }

        // Reply finished: two happy little hops.
        if let celebrate {
            let p = date.timeIntervalSince(celebrate) / 1.1
            if p >= 0, p < 1 {
                lift += abs(sin(p * 2 * .pi)) * 0.09 * (1 - p * 0.5)
                rotation += sin(p * 4 * .pi) * 3
            }
        }
    }
}

enum ImageCache {
    nonisolated(unsafe) static var images: [URL: NSImage] = [:]
    nonisolated(unsafe) static var bitmaps: [URL: NSBitmapImageRep] = [:]

    static func image(for url: URL) -> NSImage? {
        if let img = images[url] { return img }
        let img = NSImage(contentsOf: url)
        images[url] = img
        return img
    }

    /// Alpha (0…1) of the image at a unit point (0,0 = top-left, 1,1 = bottom-right).
    static func alpha(of url: URL, atUnit p: CGPoint) -> CGFloat {
        guard p.x >= 0, p.x <= 1, p.y >= 0, p.y <= 1 else { return 0 }
        let rep: NSBitmapImageRep
        if let cached = bitmaps[url] {
            rep = cached
        } else {
            guard let img = image(for: url), let tiff = img.tiffRepresentation,
                  let r = NSBitmapImageRep(data: tiff) else { return 1 }
            bitmaps[url] = r
            rep = r
        }
        let x = min(rep.pixelsWide - 1, max(0, Int(p.x * CGFloat(rep.pixelsWide))))
        let y = min(rep.pixelsHigh - 1, max(0, Int(p.y * CGFloat(rep.pixelsHigh))))
        return rep.colorAt(x: x, y: y)?.alphaComponent ?? 0
    }
}

/// NSImageView animates GIFs natively; it must not swallow clicks meant for SwiftUI gestures.
struct AnimatedImage: NSViewRepresentable {
    let url: URL

    final class PassThroughImageView: NSImageView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> NSImageView {
        let v = PassThroughImageView()
        v.imageScaling = .scaleProportionallyUpOrDown
        v.animates = true
        v.image = NSImage(contentsOf: url)
        v.toolTip = url.path
        v.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        v.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        return v
    }

    func updateNSView(_ v: NSImageView, context: Context) {
        // The view is reused when the character changes – reload when the file differs.
        if v.toolTip != url.path {
            v.image = NSImage(contentsOf: url)
            v.toolTip = url.path
        }
    }
}

// MARK: - Drawing helpers (200 × 200 canvas, y down)

private func ellipse(_ cx: CGFloat, _ cy: CGFloat, _ w: CGFloat, _ h: CGFloat, rot: CGFloat = 0) -> Path {
    Path(ellipseIn: CGRect(x: -w / 2, y: -h / 2, width: w, height: h))
        .applying(CGAffineTransform(rotationAngle: rot * .pi / 180))
        .applying(CGAffineTransform(translationX: cx, y: cy))
}

private func star(_ cx: CGFloat, _ cy: CGFloat, _ r: CGFloat) -> Path {
    var p = Path()
    for i in 0..<10 {
        let a = CGFloat(i) * .pi / 5 - .pi / 2
        let rr = i % 2 == 0 ? r : r * 0.45
        let pt = CGPoint(x: cx + cos(a) * rr, y: cy + sin(a) * rr)
        if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
    }
    p.closeSubpath()
    return p
}

private func vgrad(_ top: Color, _ bottom: Color, _ y0: CGFloat, _ y1: CGFloat) -> GraphicsContext.Shading {
    .linearGradient(Gradient(colors: [top, bottom]), startPoint: CGPoint(x: 100, y: y0), endPoint: CGPoint(x: 100, y: y1))
}

private func hex(_ v: UInt32, _ a: Double = 1) -> Color {
    Color(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255, opacity: a)
}

private func isBlinking(_ t: Double) -> Bool { t.truncatingRemainder(dividingBy: 4.3) < 0.13 }

private func drawEyes(_ c: GraphicsContext, left: CGPoint, right: CGPoint, size: CGSize, blink: Bool, color: Color) {
    for p in [left, right] {
        if blink {
            var line = Path()
            line.move(to: CGPoint(x: p.x - size.width / 2 - 1, y: p.y))
            line.addLine(to: CGPoint(x: p.x + size.width / 2 + 1, y: p.y))
            c.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: 2.6, lineCap: .round))
        } else {
            c.fill(ellipse(p.x, p.y, size.width, size.height), with: .color(color))
            c.fill(ellipse(p.x - size.width * 0.22, p.y - size.height * 0.24, size.width * 0.36, size.width * 0.36),
                   with: .color(.white))
        }
    }
}

// MARK: - Buddy the dog

private enum DogArt {
    static func draw(_ base: GraphicsContext, t: Double, talking: Bool) {
        let bob = sin(t * 2.2) * 1.5
        let wag = talking ? sin(t * 16) * 28 : sin(t * 3.2) * 12
        let mouth = talking ? abs(sin(t * 11)) : 0
        let flap = talking ? sin(t * 8) * 4 : 0

        base.fill(ellipse(100, 190, 96, 12), with: .color(.black.opacity(0.18)))
        var c = base
        c.translateBy(x: 0, y: bob)

        let fur = hex(0xE2AC6E), furDark = hex(0xC4874F), ear = hex(0x8A5530), cream = hex(0xF7E8CC), ink = hex(0x2A1A12)

        // Tail
        let tail = Path(roundedRect: CGRect(x: -6.5, y: -46, width: 13, height: 48), cornerRadius: 6.5)
            .applying(CGAffineTransform(rotationAngle: CGFloat(35 + wag) * .pi / 180))
            .applying(CGAffineTransform(translationX: 134, y: 160))
        c.fill(tail, with: .color(furDark))

        // Body, belly, paws
        c.fill(ellipse(100, 150, 86, 82), with: vgrad(fur, furDark, 110, 190))
        c.fill(ellipse(100, 158, 46, 54), with: .color(cream))
        for x in [80.0, 120.0] {
            c.fill(ellipse(x, 184, 30, 17), with: .color(fur))
            for dx in [-5.0, 0.0, 5.0] {
                var toe = Path()
                toe.move(to: CGPoint(x: x + dx, y: 186))
                toe.addLine(to: CGPoint(x: x + dx, y: 191))
                c.stroke(toe, with: .color(furDark), style: StrokeStyle(lineWidth: 1.4, lineCap: .round))
            }
        }

        // Collar + tag
        c.fill(Path(roundedRect: CGRect(x: 69, y: 112, width: 62, height: 11), cornerRadius: 5.5), with: .color(hex(0xD9473F)))
        c.fill(ellipse(100, 127, 13, 13), with: .color(hex(0xF2C14E)))
        c.stroke(ellipse(100, 127, 13, 13), with: .color(hex(0xC99A2E)), lineWidth: 1.2)

        // Head
        c.fill(ellipse(100, 74, 90, 84), with: vgrad(hex(0xEBB97E), fur, 32, 116))
        c.fill(ellipse(118, 61, 26, 29), with: .color(hex(0xA86A3A, 0.85))) // eye patch

        // Ears
        c.fill(ellipse(59, 84, 27, 56, rot: 18 + flap), with: vgrad(ear, hex(0x6E4223), 56, 112))
        c.fill(ellipse(141, 84, 27, 56, rot: -18 - flap), with: vgrad(ear, hex(0x6E4223), 56, 112))

        // Muzzle, cheeks
        c.fill(ellipse(100, 93, 54, 38), with: .color(cream))
        c.fill(ellipse(77, 92, 11, 6), with: .color(hex(0xF08A8A, 0.35)))
        c.fill(ellipse(123, 92, 11, 6), with: .color(hex(0xF08A8A, 0.35)))

        // Eyes + brows
        drawEyes(c, left: CGPoint(x: 84, y: 62), right: CGPoint(x: 116, y: 62),
                 size: CGSize(width: 11, height: 13), blink: isBlinking(t), color: ink)
        for (a, b, ctrl) in [((77.0, 50.0), (91.0, 49.0), (84.0, 44.0)), ((109.0, 49.0), (123.0, 50.0), (116.0, 44.0))] {
            var brow = Path()
            brow.move(to: CGPoint(x: a.0, y: a.1 - (talking ? 2 : 0)))
            brow.addQuadCurve(to: CGPoint(x: b.0, y: b.1 - (talking ? 2 : 0)), control: CGPoint(x: ctrl.0, y: ctrl.1 - (talking ? 2 : 0)))
            c.stroke(brow, with: .color(ear), style: StrokeStyle(lineWidth: 2.6, lineCap: .round))
        }

        // Mouth
        if mouth > 0.08 {
            c.fill(ellipse(100, 101 + mouth * 3, 20, 6 + 11 * mouth), with: .color(hex(0x7A2430)))
            c.fill(ellipse(100, 105 + mouth * 6, 11, 5 + 4 * mouth), with: .color(hex(0xF07C8C)))
        } else {
            var m = Path()
            m.move(to: CGPoint(x: 100, y: 90))
            m.addLine(to: CGPoint(x: 100, y: 97))
            m.move(to: CGPoint(x: 90, y: 99))
            m.addQuadCurve(to: CGPoint(x: 100, y: 97), control: CGPoint(x: 95, y: 102))
            m.addQuadCurve(to: CGPoint(x: 110, y: 99), control: CGPoint(x: 105, y: 102))
            c.stroke(m, with: .color(ink), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
        }

        // Nose
        c.fill(ellipse(100, 85, 19, 12), with: .color(ink))
        c.fill(ellipse(96, 82, 6, 3), with: .color(.white.opacity(0.7)))
    }
}

// MARK: - Alder the wizard

private enum WizardArt {
    static func draw(_ base: GraphicsContext, t: Double, talking: Bool) {
        let bob = sin(t * 1.8) * 1.5
        let mouth = talking ? abs(sin(t * 11)) : 0
        let pulse = talking ? (sin(t * 6) + 1) / 2 : 0.25

        base.fill(ellipse(100, 190, 110, 12), with: .color(.black.opacity(0.18)))
        var c = base
        c.translateBy(x: 0, y: bob)

        let robe = hex(0x4A55D6), robeDark = hex(0x2B2F8F), skin = hex(0xF3CBA5), gold = hex(0xFFD54A)
        let beard = hex(0xF7F7F7), beardShade = hex(0xD9DCE3), ink = hex(0x2A2233)

        // Staff + glowing orb
        var staff = Path()
        staff.move(to: CGPoint(x: 154, y: 62))
        staff.addLine(to: CGPoint(x: 154, y: 188))
        c.stroke(staff, with: .color(hex(0x8B5A2B)), style: StrokeStyle(lineWidth: 6, lineCap: .round))
        c.fill(ellipse(154, 54, 30 + 10 * pulse, 30 + 10 * pulse), with: .color(hex(0x6FE3FF, 0.25 * pulse + 0.08)))
        c.fill(ellipse(154, 54, 17, 17), with: .radialGradient(
            Gradient(colors: [.white, hex(0x6FE3FF), hex(0x2D7DD2)]),
            center: CGPoint(x: 151, y: 51), startRadius: 0, endRadius: 10))
        if talking {
            for i in 0..<4 {
                let a = t * 2.5 + Double(i) * .pi / 2
                c.fill(star(154 + cos(a) * 18, 54 + sin(a) * 18, 3.2), with: .color(gold))
            }
        }

        // Robe with stars
        var body = Path()
        body.move(to: CGPoint(x: 74, y: 108))
        body.addLine(to: CGPoint(x: 126, y: 108))
        body.addQuadCurve(to: CGPoint(x: 156, y: 188), control: CGPoint(x: 146, y: 140))
        body.addLine(to: CGPoint(x: 44, y: 188))
        body.addQuadCurve(to: CGPoint(x: 74, y: 108), control: CGPoint(x: 54, y: 140))
        c.fill(body, with: vgrad(robe, robeDark, 108, 188))
        c.fill(star(78, 160, 5.5), with: .color(gold))
        c.fill(star(124, 172, 4.5), with: .color(gold))
        c.fill(star(100, 178, 3.5), with: .color(gold))

        // Sleeves + hands
        c.fill(ellipse(64, 140, 26, 44, rot: 18), with: .color(robeDark))
        c.fill(ellipse(58, 162, 14, 14), with: .color(skin))
        c.fill(ellipse(142, 128, 26, 40, rot: -40), with: .color(robeDark))
        c.fill(ellipse(153, 118, 15, 15), with: .color(skin))

        // Head + beard
        c.fill(ellipse(100, 86, 52, 52), with: .color(skin))
        var b = Path()
        b.move(to: CGPoint(x: 75, y: 86))
        b.addQuadCurve(to: CGPoint(x: 100, y: 160), control: CGPoint(x: 72, y: 138))
        b.addQuadCurve(to: CGPoint(x: 125, y: 86), control: CGPoint(x: 128, y: 138))
        b.addQuadCurve(to: CGPoint(x: 75, y: 86), control: CGPoint(x: 100, y: 112))
        c.fill(b, with: vgrad(beard, beardShade, 90, 160))

        // Mouth (peeks out when talking) + moustache
        c.fill(ellipse(100, 106, 11, 2 + 6 * mouth), with: .color(hex(0x6B2A35)))
        let m = talking ? sin(t * 11) * 1.5 : 0
        c.fill(ellipse(91, 101 + m, 20, 9, rot: 14), with: .color(beard))
        c.fill(ellipse(109, 101 + m, 20, 9, rot: -14), with: .color(beard))
        c.stroke(ellipse(91, 101 + m, 20, 9, rot: 14), with: .color(beardShade), lineWidth: 0.8)
        c.stroke(ellipse(109, 101 + m, 20, 9, rot: -14), with: .color(beardShade), lineWidth: 0.8)

        // Nose, cheeks, eyes, brows
        c.fill(ellipse(100, 93, 10, 9), with: .color(hex(0xE3A984)))
        c.fill(ellipse(85, 94, 9, 6), with: .color(hex(0xF08A8A, 0.4)))
        c.fill(ellipse(115, 94, 9, 6), with: .color(hex(0xF08A8A, 0.4)))
        drawEyes(c, left: CGPoint(x: 91, y: 84), right: CGPoint(x: 109, y: 84),
                 size: CGSize(width: 6.5, height: 7.5), blink: isBlinking(t + 1.7), color: ink)
        let lift: CGFloat = talking ? 2 : 0
        c.fill(ellipse(89, 76 - lift, 15, 6, rot: -10), with: .color(beard))
        c.fill(ellipse(111, 76 - lift, 15, 6, rot: 10), with: .color(beard))

        // Hat: cone, moon + stars, brim
        var cone = Path()
        cone.move(to: CGPoint(x: 72, y: 66))
        cone.addQuadCurve(to: CGPoint(x: 122, y: 6), control: CGPoint(x: 86, y: 22))
        cone.addQuadCurve(to: CGPoint(x: 128, y: 66), control: CGPoint(x: 118, y: 36))
        cone.closeSubpath()
        c.fill(cone, with: vgrad(robe, robeDark, 6, 66))
        c.fill(ellipse(104, 34, 14, 14), with: .color(gold))
        c.fill(ellipse(108, 31, 12, 12), with: .color(hex(0x434ECB)))
        c.fill(star(96, 52, 4.5), with: .color(gold))
        c.fill(star(115, 50, 3), with: .color(gold))
        c.fill(ellipse(100, 66, 84, 17), with: vgrad(hex(0x3C46C2), robeDark, 58, 74))
    }
}
