import Foundation
import UIKit
import Display
import TelegramCore
import AccountContext
import EmojiTextAttachmentView
import TextFormat

// NyxGram: the pinned gifts float around the avatar in soap bubbles, ported 1:1 from the Android
// client 1.0.18 (org.telegram.ui.Stars.ProfileGiftsView): the same orbits on a tilted disk, depth,
// soft contacts, film, glow, sheen, pattern sparkles and the light on the avatar's rim. A bubble is
// picked up on touch, follows the finger, flies on when let go and springs back to its orbit; a tap
// opens the gift. Android refracts the header through each bubble (RenderNode glass); iOS has no
// such API, so the film is tinted as Android draws it without glass.

// MARK: - Constants (Android ProfileGiftsView)

private let nyxBubbleDiameter: CGFloat = 44.0
private let nyxArtworkSize: CGFloat = 21.0
private let nyxDefaultBubbleColor: UInt32 = 0x8E8E93
private let nyxGlowWidths: [CGFloat] = [0.7, 0.54, 0.4, 0.27, 0.15]
private let nyxGlowAlphas: [CGFloat] = [0.08, 0.1, 0.13, 0.17, 0.24]

private let ringWidth: Double = 0.98
private let ringHeight: Double = 0.95
private let ringSlope: Double = -0.38
private let depthScale: Double = 0.35
private let liftScale: Double = 1.0
private let orbitSpeed: Double = 0.32
private let paceDrive: Double = 2.0
private let driftSpring: Double = 9.0
private let driftDamping: Double = 4.5
private let returnSpring: Double = 11.0
private let returnDamping: Double = 0.62
private let returnDeflate: Double = 14.0
private let maxAcross: Double = 1.2
private let maxAlong: Double = 3.5
private let spacing: Double = 0.42
private let spacingPush: Double = 6.0
private let maxDrift: Double = 1.13
private let maxStretch: Double = 0.3
private let stretchEase: Double = 0.12
private let stretchSpeed: Double = 1400.0
private let flickWindow: Double = 0.04
private let maxReleaseSpeed: Double = 5000.0
private let maxKnock: Double = 400.0
private let bounce: Double = 0.1
private let cushion: Double = 22.0
private let minShare: Double = 0.45
private let avatarLightReach: CGFloat = 2.8
private let avatarWashDepth: CGFloat = 0.36
private let avatarWashRings: Int = 12
private let sparkleCount: Int = 13

// MARK: - Colors

private struct NyxRGBA {
    var r: CGFloat
    var g: CGFloat
    var b: CGFloat

    init(rgb: UInt32) {
        self.r = CGFloat((rgb >> 16) & 0xFF) / 255.0
        self.g = CGFloat((rgb >> 8) & 0xFF) / 255.0
        self.b = CGFloat(rgb & 0xFF) / 255.0
    }

    init(r: CGFloat, g: CGFloat, b: CGFloat) {
        self.r = r
        self.g = g
        self.b = b
    }

    static let white = NyxRGBA(r: 1.0, g: 1.0, b: 1.0)

    func blend(_ other: NyxRGBA, _ t: CGFloat) -> NyxRGBA {
        return NyxRGBA(r: self.r + (other.r - self.r) * t, g: self.g + (other.g - self.g) * t, b: self.b + (other.b - self.b) * t)
    }

    func color(_ alpha: CGFloat) -> UIColor {
        return UIColor(red: self.r, green: self.g, blue: self.b, alpha: max(0.0, min(1.0, alpha)))
    }

    func cgColor(_ alpha: CGFloat) -> CGColor {
        return self.color(alpha).cgColor
    }

    var hsv: (h: CGFloat, s: CGFloat, v: CGFloat) {
        var h: CGFloat = 0.0
        var s: CGFloat = 0.0
        var v: CGFloat = 0.0
        var a: CGFloat = 0.0
        UIColor(red: self.r, green: self.g, blue: self.b, alpha: 1.0).getHue(&h, saturation: &s, brightness: &v, alpha: &a)
        return (h, s, v)
    }

    static func fromHSV(_ h: CGFloat, _ s: CGFloat, _ v: CGFloat) -> NyxRGBA {
        var r: CGFloat = 0.0
        var g: CGFloat = 0.0
        var b: CGFloat = 0.0
        var a: CGFloat = 0.0
        UIColor(hue: h, saturation: s, brightness: v, alpha: 1.0).getRed(&r, green: &g, blue: &b, alpha: &a)
        return NyxRGBA(r: r, g: g, b: b)
    }
}

/// Android filmColorOf: the backdrop's hue, a little fuller and light.
private func nyxFilmColor(_ color: NyxRGBA) -> NyxRGBA {
    let hsv = color.hsv
    let s = min(max(hsv.s, hsv.s * 1.35), max(hsv.s, 0.62))
    let v = max(hsv.v, 0.93)
    return NyxRGBA.fromHSV(hsv.h, s, v)
}

/// Android lightColorOf.
private func nyxLightColor(_ color: NyxRGBA) -> NyxRGBA {
    let hsv = color.hsv
    return NyxRGBA.fromHSV(hsv.h, min(hsv.s, 0.7), max(hsv.v, 0.95))
}

private func clamp01(_ value: CGFloat) -> CGFloat {
    return max(0.0, min(1.0, value))
}

private func lerp(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat {
    return a + (b - a) * t
}

/// A small seeded generator (each gift's sparkles are always the same, as on Android).
private struct NyxRandom {
    private var state: UInt64

    init(seed: UInt64) {
        self.state = seed &+ 0x9E3779B97F4A7C15
    }

    mutating func next() -> UInt64 {
        self.state = self.state &+ 0x9E3779B97F4A7C15
        var z = self.state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }

    mutating func nextDouble() -> Double {
        return Double(self.next() >> 11) / Double(UInt64(1) << 53)
    }

    mutating func nextBool() -> Bool {
        return self.next() & 1 == 1
    }
}

// MARK: - Orbit (Android ProfileGiftsView.Orbit)

private final class NyxOrbit {
    enum State {
        case free
        case held
        case returning
    }

    var x: Double = 0.0
    var y: Double = 0.0
    var vx: Double = 0.0
    var vy: Double = 0.0
    var lift: Double = 0.0
    var squash: Double = 0.0
    var squashAngle: Double = 0.0
    var stretchVx: Double = 0.0
    var stretchVy: Double = 0.0
    var state: State = .free
    var sunk = false

    private let base: Double
    private let swing: Double
    private let pace: Double
    private let phase: Double
    private let speed: Double
    private let surge: Double
    private let surgePace: Double
    private let surgePhase: Double
    let enterDelay: CGFloat

    init(random: inout NyxRandom, angle: Double, time: Double) {
        self.base = 0.93 + 0.14 * random.nextDouble()
        self.swing = 0.05 + 0.09 * random.nextDouble()
        self.pace = 0.3 + 0.35 * random.nextDouble()
        self.phase = random.nextDouble() * 2.0 * Double.pi
        self.speed = orbitSpeed * (0.6 + 0.8 * random.nextDouble())
        self.surge = 0.15 + 0.2 * random.nextDouble()
        self.surgePace = 0.15 + 0.25 * random.nextDouble()
        self.surgePhase = random.nextDouble() * 2.0 * Double.pi
        self.enterDelay = CGFloat(1.6 * random.nextDouble())
        let r = self.radiusAt(time)
        let now = self.speedAt(time)
        self.setDisk(u: r * cos(angle), v: r * sin(angle), vu: -now * sin(angle), vv: now * cos(angle))
    }

    func speedAt(_ time: Double) -> Double {
        return self.speed * (1.0 + self.surge * sin(self.surgePace * time + self.surgePhase))
    }

    func radiusAt(_ time: Double) -> Double {
        return self.base + self.swing * sin(self.pace * time + self.phase)
    }

    var u: Double {
        return self.x / ringWidth
    }

    var v: Double {
        return (self.y - ringSlope * self.x) / ringHeight
    }

    var vu: Double {
        return self.vx / ringWidth
    }

    var vv: Double {
        return (self.vy - ringSlope * self.vx) / ringHeight
    }

    func setDisk(u: Double, v: Double, vu: Double, vv: Double) {
        self.x = ringWidth * u
        self.y = ringHeight * v + ringSlope * self.x
        self.vx = ringWidth * vu
        self.vy = ringHeight * vv + ringSlope * self.vx
    }

    var depth: Double {
        return max(-1.0, min(1.0, self.v))
    }

    var perspectiveScale: Double {
        let held = min(1.0, self.lift)
        return 1.0 + depthScale * (self.depth * (1.0 - held) + 0.7 * held)
    }

    var radiusScale: Double {
        return self.perspectiveScale * (1.0 + liftScale * self.lift)
    }

    var isLifted: Bool {
        return self.state == .held || self.state == .returning
    }

    var isPassing: Bool {
        return self.state == .held || self.state == .returning
    }

    var isInFront: Bool {
        return !self.sunk && (self.isLifted || self.v >= 0.0)
    }

    func press(_ amount: Double, _ nx: Double, _ ny: Double) {
        if amount > self.squash {
            self.squash = amount
            self.squashAngle = atan2(ny, nx)
        }
    }
}

// MARK: - Sparkles (Android ProfileGiftsView.Sparkles)

private struct NyxSparkles {
    var x: [CGFloat] = []
    var y: [CGFloat] = []
    var z: [CGFloat] = []
    var size: [CGFloat] = []
    var rotation: [CGFloat] = []
    var twinkleSpeed: [CGFloat] = []
    var twinklePhase: [CGFloat] = []
    let speed: CGFloat
    let tiltCos: CGFloat
    let tiltSin: CGFloat
    let startAngle: CGFloat

    init(seed: Int64) {
        var random = NyxRandom(seed: UInt64(bitPattern: seed &* 31 &+ 7))
        for _ in 0 ..< sparkleCount {
            let h = 2.0 * random.nextDouble() - 1.0
            let a = random.nextDouble() * 2.0 * Double.pi
            let w = (1.0 - h * h).squareRoot()
            self.x.append(CGFloat(w * cos(a)))
            self.y.append(CGFloat(h))
            self.z.append(CGFloat(w * sin(a)))
            self.size.append(CGFloat(0.075 + 0.075 * random.nextDouble()))
            self.rotation.append(CGFloat((random.nextDouble() - 0.5) * 70.0))
            self.twinkleSpeed.append(CGFloat(1.1 + 1.6 * random.nextDouble()))
            self.twinklePhase.append(CGFloat(random.nextDouble() * 6.28))
        }
        self.speed = CGFloat((0.22 + 0.16 * random.nextDouble()) * (random.nextBool() ? 1.0 : -1.0))
        let tilt = (random.nextDouble() - 0.5) * 1.1
        self.tiltCos = CGFloat(cos(tilt))
        self.tiltSin = CGFloat(sin(tilt))
        self.startAngle = CGFloat(random.nextDouble() * 6.28)
    }
}

// MARK: - One gift's bubble

private final class NyxGiftBubble {
    let id: Int64
    let slug: String
    let gift: ProfileGiftsContext.State.StarGift
    let color: NyxRGBA
    let edgeColor: NyxRGBA
    let patternColor: NyxRGBA
    let filmColor: NyxRGBA
    let rimColor: NyxRGBA
    let glowColor: NyxRGBA
    let sparkles: NyxSparkles

    var orbit: NyxOrbit
    var alpha: CGFloat = 0.0
    var artworkScale: CGFloat = 1.0
    var inFront = false
    var bounds = CGRect()
    var enterStart: Double

    let rootLayer = CALayer()
    let bubbleLayer = CALayer()
    let glowLayers: [CAShapeLayer]
    let clipLayer = CALayer()
    let clipMask = CAShapeLayer()
    let tintLayer = CAShapeLayer()
    let filmLayer = CAGradientLayer()
    let liftFilmLayer = CAGradientLayer()
    let sparkleLayers: [CALayer]
    let sparkleMasks: [CALayer]
    let sheenLayers: [CAGradientLayer]
    let sheenMasks: [(CAShapeLayer, CAShapeLayer)]
    let rimLayer = CAShapeLayer()
    let rimLightLayer = CAGradientLayer()
    let rimLightMask = CAShapeLayer()
    let artworkLayer: InlineStickerItemLayer?
    let patternSourceLayer: InlineStickerItemLayer?

    let lightLayer = CAGradientLayer()
    let lightMask = CALayer()
    let lightRings: [CAShapeLayer]

    init?(context: AccountContext, gift: ProfileGiftsContext.State.StarGift, orbit: NyxOrbit, now: Double) {
        guard case let .unique(unique) = gift.gift else {
            return nil
        }
        self.id = unique.id
        self.slug = unique.slug
        self.gift = gift
        self.orbit = orbit
        self.enterStart = now

        var modelFile: TelegramMediaFile?
        var patternFile: TelegramMediaFile?
        var center = NyxRGBA(rgb: nyxDefaultBubbleColor)
        var edge = center
        var pattern = NyxRGBA.white
        var hasBackdrop = false
        for attribute in unique.attributes {
            switch attribute {
            case let .model(_, file, _, _):
                modelFile = file
            case let .pattern(_, file, _):
                patternFile = file
            case let .backdrop(_, _, innerColor, outerColor, patternColorValue, _, _):
                center = NyxRGBA(rgb: UInt32(bitPattern: innerColor))
                edge = NyxRGBA(rgb: UInt32(bitPattern: outerColor))
                pattern = NyxRGBA(rgb: UInt32(bitPattern: patternColorValue))
                hasBackdrop = true
            default:
                break
            }
        }
        if !hasBackdrop {
            edge = center
        }
        self.color = center
        self.edgeColor = edge
        self.patternColor = pattern
        let tint = nyxFilmColor(center.blend(edge, 0.5))
        self.filmColor = tint
        self.rimColor = tint.blend(.white, 0.25)
        let tintHsv = tint.hsv
        self.glowColor = NyxRGBA.fromHSV(tintHsv.h, tintHsv.s, max(tintHsv.v, 0.92))
        self.sparkles = NyxSparkles(seed: unique.id)

        var glowLayers: [CAShapeLayer] = []
        for _ in 0 ..< nyxGlowWidths.count {
            let layer = CAShapeLayer()
            layer.fillColor = nil
            layer.lineJoin = .round
            layer.compositingFilter = "screenBlendMode"
            glowLayers.append(layer)
        }
        self.glowLayers = glowLayers

        var sparkleLayers: [CALayer] = []
        var sparkleMasks: [CALayer] = []
        for _ in 0 ..< sparkleCount {
            let layer = CALayer()
            let mask = CALayer()
            mask.contentsGravity = .resizeAspect
            layer.mask = mask
            layer.backgroundColor = pattern.blend(.white, 0.85).cgColor(1.0)
            sparkleLayers.append(layer)
            sparkleMasks.append(mask)
        }
        self.sparkleLayers = sparkleLayers
        self.sparkleMasks = sparkleMasks

        var sheenLayers: [CAGradientLayer] = []
        var sheenMasks: [(CAShapeLayer, CAShapeLayer)] = []
        for _ in 0 ..< 2 {
            let layer = CAGradientLayer()
            layer.type = .radial
            layer.colors = [UIColor(white: 1.0, alpha: 1.0).cgColor, UIColor(white: 1.0, alpha: 0x66 / 255.0).cgColor, UIColor(white: 1.0, alpha: 0.0).cgColor]
            layer.locations = [0.0, 0.45, 1.0]
            let mask = CALayer()
            let wide = CAShapeLayer()
            let thin = CAShapeLayer()
            for stroke in [wide, thin] {
                stroke.fillColor = nil
                stroke.lineJoin = .round
                mask.addSublayer(stroke)
            }
            layer.mask = mask
            sheenLayers.append(layer)
            sheenMasks.append((wide, thin))
        }
        self.sheenLayers = sheenLayers
        self.sheenMasks = sheenMasks

        var rings: [CAShapeLayer] = []
        for _ in 0 ..< avatarWashRings + 2 {
            let ring = CAShapeLayer()
            ring.fillColor = nil
            rings.append(ring)
        }
        self.lightRings = rings

        if let modelFile {
            let layer = InlineStickerItemLayer(
                context: .account(context),
                userLocation: .other,
                attemptSynchronousLoad: false,
                emoji: ChatTextInputTextCustomEmojiAttribute(interactivelySelectedFromPackId: nil, fileId: modelFile.fileId.id, file: modelFile),
                file: modelFile,
                cache: context.animationCache,
                renderer: context.animationRenderer,
                unique: true,
                placeholderColor: UIColor(white: 1.0, alpha: 0.2),
                pointSize: CGSize(width: nyxArtworkSize * 3.0, height: nyxArtworkSize * 3.0)
            )
            self.artworkLayer = layer
        } else {
            self.artworkLayer = nil
        }
        if let patternFile {
            let layer = InlineStickerItemLayer(
                context: .account(context),
                userLocation: .other,
                attemptSynchronousLoad: false,
                emoji: ChatTextInputTextCustomEmojiAttribute(interactivelySelectedFromPackId: nil, fileId: patternFile.fileId.id, file: patternFile),
                file: patternFile,
                cache: context.animationCache,
                renderer: context.animationRenderer,
                unique: false,
                placeholderColor: .clear,
                pointSize: CGSize(width: 36.0, height: 36.0)
            )
            self.patternSourceLayer = layer
        } else {
            self.patternSourceLayer = nil
        }

        self.setupLayers()
    }

    private func setupLayers() {
        let tint = self.filmColor
        self.filmLayer.type = .radial
        self.filmLayer.colors = [tint.cgColor(0.04), tint.cgColor(0.12), tint.cgColor(0.3), tint.cgColor(0.6), tint.cgColor(0.74), tint.cgColor(0.68), tint.cgColor(0.5)]
        self.filmLayer.locations = [0.0, 0.35, 0.6, 0.8, 0.9, 0.97, 1.0]
        self.filmLayer.startPoint = CGPoint(x: 0.5, y: 0.5)
        self.filmLayer.endPoint = CGPoint(x: 1.0, y: 1.0)

        self.liftFilmLayer.type = .radial
        self.liftFilmLayer.colors = [tint.cgColor(0.16), tint.cgColor(0.38), tint.cgColor(0.64), tint.blend(.white, 0.15).cgColor(0.82)]
        self.liftFilmLayer.locations = [0.0, 0.45, 0.75, 1.0]
        self.liftFilmLayer.startPoint = CGPoint(x: 0.5, y: 0.5)
        self.liftFilmLayer.endPoint = CGPoint(x: 1.0, y: 1.0)

        self.tintLayer.fillColor = tint.cgColor(0.1)

        self.rimLayer.fillColor = nil
        self.rimLayer.lineJoin = .round
        self.rimLightLayer.type = .axial
        self.rimLightLayer.colors = [UIColor(white: 1.0, alpha: 0xE6 / 255.0).cgColor, UIColor(white: 1.0, alpha: 0x1C / 255.0).cgColor, UIColor(white: 1.0, alpha: 0x14 / 255.0).cgColor, UIColor(white: 1.0, alpha: 0x8C / 255.0).cgColor]
        self.rimLightLayer.locations = [0.0, 0.38, 0.7, 1.0]
        self.rimLightMask.fillColor = nil
        self.rimLightMask.strokeColor = UIColor.white.cgColor
        self.rimLightMask.lineWidth = 1.0
        self.rimLightLayer.mask = self.rimLightMask

        let glint = self.glowColor
        self.lightLayer.type = .radial
        self.lightLayer.colors = [glint.cgColor(1.0), glint.cgColor(0.6), glint.cgColor(0.2), glint.cgColor(0.0)]
        self.lightLayer.locations = [0.0, 0.3, 0.62, 1.0]
        self.lightLayer.startPoint = CGPoint(x: 0.5, y: 0.5)
        self.lightLayer.endPoint = CGPoint(x: 1.0, y: 1.0)
        for ring in self.lightRings {
            self.lightMask.addSublayer(ring)
        }
        self.lightLayer.mask = self.lightMask
        self.lightLayer.compositingFilter = "screenBlendMode"

        for layer in self.glowLayers {
            self.bubbleLayer.addSublayer(layer)
        }
        self.clipLayer.mask = self.clipMask
        self.clipMask.fillColor = UIColor.white.cgColor
        self.clipLayer.addSublayer(self.tintLayer)
        self.clipLayer.addSublayer(self.filmLayer)
        self.clipLayer.addSublayer(self.liftFilmLayer)
        if let patternSourceLayer = self.patternSourceLayer {
            // renders the pattern once; the sparkles take its picture as their mask
            patternSourceLayer.opacity = 0.0
            patternSourceLayer.frame = CGRect(x: 0.0, y: 0.0, width: 12.0, height: 12.0)
            self.clipLayer.addSublayer(patternSourceLayer)
            for layer in self.sparkleLayers {
                self.clipLayer.addSublayer(layer)
            }
        }
        for layer in self.sheenLayers {
            self.clipLayer.addSublayer(layer)
        }
        self.bubbleLayer.addSublayer(self.clipLayer)
        self.bubbleLayer.addSublayer(self.rimLayer)
        self.bubbleLayer.addSublayer(self.rimLightLayer)
        self.rootLayer.addSublayer(self.bubbleLayer)
        if let artworkLayer = self.artworkLayer {
            self.rootLayer.addSublayer(artworkLayer)
        }
    }

    func setVisibleForAnimations(_ value: Bool) {
        self.artworkLayer?.isVisibleForAnimations = value
        self.patternSourceLayer?.isVisibleForAnimations = value
    }

    /// Lays the bubble out for this frame (Android Gift.draw / drawBubble / drawArtwork).
    func render(time: Double) {
        guard self.alpha > 0.0 else {
            self.rootLayer.isHidden = true
            return
        }
        self.rootLayer.isHidden = false
        let r = self.bounds.width * 0.5
        let extent = max(2.05 * r, 26.0 * self.artworkScale) + 1.0
        let size = CGSize(width: extent * 2.0, height: extent * 2.0)
        let center = CGPoint(x: self.bounds.midX, y: self.bounds.midY)
        let cx = extent
        let cy = extent
        let alpha = self.alpha
        let orbit = self.orbit

        // the film stretches with how fast it goes, smoothed
        let vx = orbit.stretchVx
        let vy = orbit.stretchVy
        let stretch = CGFloat(maxStretch * tanh(hypot(vx, vy) / stretchSpeed))
        let angle = CGFloat(atan2(vy, vx))
        let wobbleTime = time * 1000.0 * 0.0032 + Double(self.id % 337)
        let ripple = CGFloat(sin(wobbleTime))
        let wave = CGFloat(sin(wobbleTime * 1.61))
        let scale = 1.0 + stretch + 0.055 * ripple

        var transform = CGAffineTransform.identity
        let squash = CGFloat(orbit.squash)
        if squash > 0.002 {
            let normal = CGFloat(orbit.squashAngle)
            transform = transform.rotated(by: normal).scaledBy(x: 1.0 - squash, y: 1.0 + squash * 0.6).rotated(by: -normal)
        }
        transform = transform.rotated(by: angle).scaledBy(x: scale, y: 1.0 / scale).rotated(by: -angle)

        self.bubbleLayer.bounds = CGRect(origin: .zero, size: size)
        self.bubbleLayer.position = center
        self.bubbleLayer.setAffineTransform(transform)

        // four smooth lobes change curvature as the film wobbles
        let left = cx - r
        let right = cx + r
        let top = cy - r
        let bottom = cy + r
        let tx = cx + r * 0.17 * wave
        let bx = cx - r * 0.14 * ripple
        let ly = cy + r * 0.18 * ripple
        let ry = cy - r * 0.15 * wave
        let k = r * 0.55
        let outline = CGMutablePath()
        outline.move(to: CGPoint(x: tx, y: top))
        outline.addCurve(to: CGPoint(x: right, y: ry), control1: CGPoint(x: tx + k, y: top), control2: CGPoint(x: right, y: ry - k))
        outline.addCurve(to: CGPoint(x: bx, y: bottom), control1: CGPoint(x: right, y: ry + k), control2: CGPoint(x: bx + k, y: bottom))
        outline.addCurve(to: CGPoint(x: left, y: ly), control1: CGPoint(x: bx - k, y: bottom), control2: CGPoint(x: left, y: ly + k))
        outline.addCurve(to: CGPoint(x: tx, y: top), control1: CGPoint(x: left, y: ly - k), control2: CGPoint(x: tx - k, y: top))
        outline.closeSubpath()

        let lift = CGFloat(orbit.lift)
        let held = min(1.0, lift)
        let bubbleBounds = CGRect(origin: .zero, size: size)

        // the glow along the outline: a breath of its color at rest, lit up when picked up
        let glow = (0.12 + 0.55 * held) * alpha
        for (i, layer) in self.glowLayers.enumerated() {
            layer.frame = bubbleBounds
            layer.path = outline
            if glow <= 0.01 {
                layer.isHidden = true
                continue
            }
            layer.isHidden = false
            layer.lineWidth = r * nyxGlowWidths[i]
            layer.strokeColor = self.glowColor.cgColor(clamp01(nyxGlowAlphas[i] * glow))
        }

        self.clipLayer.frame = bubbleBounds
        self.clipMask.frame = bubbleBounds
        self.clipMask.path = outline
        self.tintLayer.frame = bubbleBounds
        self.tintLayer.path = outline
        self.tintLayer.fillColor = self.filmColor.cgColor((0.1 + 0.24 * lift) * alpha)

        let filmRadius = r * 1.03
        let filmFrame = CGRect(x: cx - filmRadius, y: cy - filmRadius, width: filmRadius * 2.0, height: filmRadius * 2.0)
        self.filmLayer.frame = filmFrame
        self.filmLayer.opacity = Float(alpha)
        self.liftFilmLayer.frame = filmFrame
        if lift > 0.01 {
            self.liftFilmLayer.isHidden = false
            self.liftFilmLayer.opacity = Float(alpha * held)
        } else {
            self.liftFilmLayer.isHidden = true
        }

        // the gift's pattern as sparkles afloat in the bubble, nearly white
        if let patternSourceLayer = self.patternSourceLayer {
            let contents = patternSourceLayer.contents
            let s = self.sparkles
            let sparkleAngle = s.startAngle + CGFloat(time) * s.speed
            let cosA = cos(sparkleAngle)
            let sinA = sin(sparkleAngle)
            let spread = r * 0.8
            for i in 0 ..< sparkleCount {
                let layer = self.sparkleLayers[i]
                let px = s.x[i] * cosA + s.z[i] * sinA
                let pz = s.z[i] * cosA - s.x[i] * sinA
                let py = s.y[i] * s.tiltCos - pz * s.tiltSin
                let near = (s.y[i] * s.tiltSin + pz * s.tiltCos + 1.0) * 0.5
                let twinkle = 0.72 + 0.28 * sin(CGFloat(time) * s.twinkleSpeed[i] + s.twinklePhase[i])
                let a = min(1.0, alpha * (0.3 + 0.6 * near) * twinkle)
                if contents == nil || a <= 4.0 / 255.0 {
                    layer.isHidden = true
                    continue
                }
                layer.isHidden = false
                let side = s.size[i] * (0.75 + 0.5 * near) * r
                layer.bounds = CGRect(x: 0.0, y: 0.0, width: side, height: side)
                layer.position = CGPoint(x: cx + px * spread, y: cy + py * spread)
                layer.setAffineTransform(CGAffineTransform(rotationAngle: s.rotation[i] * .pi / 180.0))
                layer.opacity = Float(a)
                let mask = self.sparkleMasks[i]
                mask.frame = layer.bounds
                mask.contents = contents
            }
        }

        // the soft sheen up and to the left, a fainter one opposite
        let sheens: [(CGFloat, CGFloat, CGFloat, CGFloat)] = [(-0.72, -0.68, 1.25, 0.5 * alpha), (0.64, 0.76, 0.95, 0.26 * alpha)]
        for (i, sheen) in sheens.enumerated() {
            let layer = self.sheenLayers[i]
            let reach = r * sheen.2
            let sx = cx + sheen.0 * r
            let sy = cy + sheen.1 * r
            let frame = CGRect(x: sx - reach, y: sy - reach, width: reach * 2.0, height: reach * 2.0)
            layer.frame = frame
            layer.startPoint = CGPoint(x: 0.5, y: 0.5)
            layer.endPoint = CGPoint(x: 1.0, y: 1.0)
            let (wide, thin) = self.sheenMasks[i]
            var shift = CGAffineTransform(translationX: -frame.minX, y: -frame.minY)
            let localOutline = outline.copy(using: &shift) ?? outline
            layer.mask?.frame = CGRect(origin: .zero, size: frame.size)
            wide.frame = CGRect(origin: .zero, size: frame.size)
            thin.frame = CGRect(origin: .zero, size: frame.size)
            wide.path = localOutline
            thin.path = localOutline
            wide.lineWidth = r * 0.5
            thin.lineWidth = r * 0.22
            wide.strokeColor = UIColor(white: 1.0, alpha: clamp01(sheen.3 * 0.25)).cgColor
            thin.strokeColor = UIColor(white: 1.0, alpha: clamp01(sheen.3 * 0.3)).cgColor
        }

        // the film's edge, and the light it catches
        self.rimLayer.frame = bubbleBounds
        self.rimLayer.path = outline
        self.rimLayer.lineWidth = 1.1
        self.rimLayer.strokeColor = self.rimColor.cgColor(min(1.0, 0.24 + 0.4 * lift) * alpha)
        self.rimLightLayer.frame = bubbleBounds
        self.rimLightLayer.startPoint = CGPoint(x: (cx - 0.72 * r) / size.width, y: (cy - 0.72 * r) / size.height)
        self.rimLightLayer.endPoint = CGPoint(x: (cx + 0.72 * r) / size.width, y: (cy + 0.72 * r) / size.height)
        self.rimLightMask.frame = bubbleBounds
        self.rimLightMask.path = outline
        self.rimLightLayer.opacity = Float(alpha * (0.35 + 0.3 * held))

        // the gift floats in its bubble, it is not pinned to its middle
        if let artworkLayer = self.artworkLayer {
            let artTime = time + Double(self.id % 89)
            let offset = CGPoint(x: 1.1 * CGFloat(sin(artTime * 1.3)) * self.artworkScale, y: 1.3 * CGFloat(cos(artTime * 1.05)) * self.artworkScale)
            artworkLayer.bounds = CGRect(x: 0.0, y: 0.0, width: nyxArtworkSize, height: nyxArtworkSize)
            artworkLayer.position = CGPoint(x: center.x + offset.x, y: center.y + offset.y)
            artworkLayer.setAffineTransform(CGAffineTransform(scaleX: self.artworkScale, y: self.artworkScale))
            artworkLayer.opacity = Float(alpha)
        }
    }
}

// MARK: - The view

/// The front half of the bubbles: the ones on the near side of the ring and the lifted ones, over the avatar,
/// and the light they cast on the avatar's rim. The header puts it above the avatar; touches go to the rear view.
public final class NyxGiftBubblesFrontView: UIView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        self.isUserInteractionEnabled = false
        self.clipsToBounds = false
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

private final class NyxDisplayLinkTarget: NSObject {
    private let f: () -> Void

    init(_ f: @escaping () -> Void) {
        self.f = f
    }

    @objc func tick() {
        self.f()
    }
}

final class NyxGiftBubblesController {
    private weak var rearView: UIView?
    let frontView = NyxGiftBubblesFrontView()
    private let context: AccountContext
    private var bubbles: [NyxGiftBubble] = []
    private var random = NyxRandom(seed: UInt64(bitPattern: Int64(Date().timeIntervalSince1970 * 1000.0)))
    private var physicsTime: Double = 0.0
    private var lastPhysicsFrame: Double = 0.0
    private var displayLink: CADisplayLink?
    var isInHierarchy = false {
        didSet {
            self.updateDisplayLink()
        }
    }

    var avatarCenter = CGPoint()
    var avatarSize = CGSize()
    /// 0 with the header open, 1 collapsed (the title moved to the navigation bar).
    var collapseFraction: CGFloat = 0.0
    var openGift: ((ProfileGiftsContext.State.StarGift) -> Void)?

    private var orbitCenterX: CGFloat = 0.0
    private var orbitCenterY: CGFloat = 0.0
    private var orbitRadiusX: CGFloat = 1.0
    private var orbitRadiusY: CGFloat = 1.0
    private var avatarRadius: CGFloat = 0.0

    // the finger
    private weak var movingGift: NyxGiftBubble?
    private var holding = false
    private var dragging = false
    private var downPoint = CGPoint()
    private var grab = CGPoint()
    private var heldX: CGFloat = 0.0
    private var heldY: CGFloat = 0.0
    private var heldVx: CGFloat = 0.0
    private var heldVy: CGFloat = 0.0
    private var lastMoveTime: Double = 0.0
    private var touchSamples: [(CGPoint, Double)] = []
    private var enterHidden = false

    init(context: AccountContext, rearView: UIView) {
        self.context = context
        self.rearView = rearView
    }

    deinit {
        self.displayLink?.invalidate()
    }

    private var width: CGFloat {
        return self.rearView?.bounds.width ?? 0.0
    }

    private var height: CGFloat {
        return self.rearView?.bounds.height ?? 0.0
    }

    private func updateDisplayLink() {
        let needed = self.isInHierarchy && !self.bubbles.isEmpty
        if needed, self.displayLink == nil {
            let target = NyxDisplayLinkTarget { [weak self] in
                self?.frame()
            }
            let link = CADisplayLink(target: target, selector: #selector(NyxDisplayLinkTarget.tick))
            link.add(to: .main, forMode: .common)
            self.displayLink = link
            self.lastPhysicsFrame = 0.0
        } else if !needed, let link = self.displayLink {
            link.invalidate()
            self.displayLink = nil
        }
        for bubble in self.bubbles {
            bubble.setVisibleForAnimations(needed)
        }
    }

    /// Android ProfileGiftsView.update(): the pinned unique gifts; kept ones keep their orbit.
    func update(gifts: [ProfileGiftsContext.State.StarGift]) {
        var result: [NyxGiftBubble] = []
        let now = CACurrentMediaTime()
        var seen = Set<Int64>()
        for gift in gifts {
            guard case let .unique(unique) = gift.gift, !seen.contains(unique.id) else {
                continue
            }
            seen.insert(unique.id)
            if let existing = self.bubbles.first(where: { $0.id == unique.id }) {
                result.append(existing)
                continue
            }
            let angle = self.freeAngle(count: gifts.count, placed: result)
            let time = self.physicsTime
            let orbit = NyxOrbit(random: &self.random, angle: angle, time: time)
            guard let bubble = NyxGiftBubble(context: self.context, gift: gift, orbit: orbit, now: self.enterHidden ? Double.greatestFiniteMagnitude : now) else {
                continue
            }
            result.append(bubble)
        }
        for bubble in self.bubbles where !result.contains(where: { $0 === bubble }) {
            bubble.rootLayer.removeFromSuperlayer()
            bubble.lightLayer.removeFromSuperlayer()
            if self.movingGift === bubble {
                self.movingGift = nil
                self.holding = false
                self.dragging = false
            }
        }
        self.bubbles = result
        self.updateDisplayLink()
        self.frame()
    }

    /// Android freeAngle: at random, only not on top of another gift.
    private func freeAngle(count: Int, placed: [NyxGiftBubble]) -> Double {
        let minGap = min(0.6, 2.0 * Double.pi / Double(max(1, count)) * minShare)
        var angle = self.random.nextDouble() * 2.0 * Double.pi
        for _ in 0 ..< 48 {
            var free = true
            for bubble in placed {
                let other = atan2(bubble.orbit.v, bubble.orbit.u)
                if abs(atan2(sin(angle - other), cos(angle - other))) < minGap {
                    free = false
                    break
                }
            }
            if free {
                break
            }
            angle = self.random.nextDouble() * 2.0 * Double.pi
        }
        return angle
    }

    func willAnimateIn() {
        self.enterHidden = true
        for bubble in self.bubbles {
            bubble.enterStart = Double.greatestFiniteMagnitude
        }
    }

    func animateIn() {
        self.enterHidden = false
        let now = CACurrentMediaTime()
        for bubble in self.bubbles {
            bubble.enterStart = now
        }
    }

    // MARK: Physics (Android advanceGifts / keepOnScreen / collide)

    private func advance(now: Double) {
        let elapsed = self.lastPhysicsFrame == 0.0 ? 0.0 : min(0.064, now - self.lastPhysicsFrame)
        self.lastPhysicsFrame = now
        if elapsed <= 0.0 {
            return
        }
        let steps = Int(ceil(elapsed * 240.0))
        let dt = elapsed / Double(steps)
        let rx = Double(self.orbitRadiusX)
        let ry = Double(self.orbitRadiusY)
        if self.holding, let held = self.movingGift {
            let body = held.orbit
            body.state = .held
            body.sunk = false
            body.x = Double(self.heldX - self.orbitCenterX) / rx
            body.y = Double(self.heldY - self.orbitCenterY) / ry
            body.vx = Double(self.heldVx) / rx
            body.vy = Double(self.heldVy) / ry
        }
        let count = self.bubbles.count
        for _ in 0 ..< steps {
            self.physicsTime += dt
            for i in 0 ..< count {
                let body = self.bubbles[i].orbit
                body.squash *= exp(-9.0 * dt)
                let ease = -expm1(-dt / stretchEase)
                body.stretchVx += (body.vx * rx - body.stretchVx) * ease
                body.stretchVy += (body.vy * ry - body.stretchVy) * ease
                if body.state == .held {
                    body.lift += (1.0 - body.lift) * -expm1(-18.0 * dt)
                    continue
                }
                let u = body.u
                let v = body.v
                let vu = body.vu
                let vv = body.vv
                let r = max(0.05, hypot(u, v))
                let nu = u / r
                let nv = v / r
                let tu = -nv
                let tv = nu
                let vr = vu * nu + vv * nv
                let vt = vu * tu + vv * tv
                let target = body.radiusAt(self.physicsTime)
                let pace = body.speedAt(self.physicsTime)
                let returning = body.state == .returning
                var ar = returning ? 0.0 : -vt * vt / r
                if returning {
                    ar += -returnSpring * returnSpring * (r - target) - 2.0 * returnDamping * returnSpring * vr
                } else {
                    ar += -driftSpring * (r - target) - driftDamping * vr
                }
                let at: Double
                if returning {
                    at = 2.0 * returnDamping * returnSpring * (pace - vt)
                } else {
                    at = paceDrive * (pace - vt)
                }
                var au = ar * nu + at * tu
                var av = ar * nv + at * tv
                if !body.isPassing {
                    for j in 0 ..< count where j != i {
                        let other = self.bubbles[j].orbit
                        if other.isPassing {
                            continue
                        }
                        let du = u - other.u
                        let dv = v - other.v
                        let d = hypot(du, dv)
                        if d < spacing && d > 1e-3 {
                            au += spacingPush * (spacing - d) * du / d
                            av += spacingPush * (spacing - d) * dv / d
                        }
                    }
                }
                var nvu = vu + au * dt
                var nvv = vv + av * dt
                if !returning {
                    let across = max(-maxAcross, min(maxAcross, nvu * nu + nvv * nv))
                    let along = max(-maxAlong, min(maxAlong, nvu * tu + nvv * tv))
                    nvu = across * nu + along * tu
                    nvv = across * nv + along * tv
                }
                body.setDisk(u: u + nvu * dt, v: v + nvv * dt, vu: nvu, vv: nvv)
                body.lift *= exp(-(returning ? returnDeflate : 5.2) * dt)
                if returning {
                    if !body.sunk && v < 0.0 && body.lift < 0.6 && self.isClearOfAvatar(body, rx: rx, ry: ry) {
                        body.sunk = true
                    }
                    if abs(r - target) < 0.12 && abs(vr) < 0.4 && abs(vt - pace) < 0.5 && body.lift < 0.3 {
                        body.state = .free
                        body.sunk = false
                    }
                }
            }
            self.collide(rx: rx, ry: ry, settle: -expm1(-30.0 * dt))
            let cushionEase = -expm1(-cushion * dt)
            for bubble in self.bubbles where bubble.orbit.state != .held {
                self.keepOnScreen(bubble.orbit, rx: rx, ry: ry, ease: bubble.orbit.state == .returning ? cushionEase : 1.0)
            }
        }
    }

    private func keepOnScreen(_ body: NyxOrbit, rx: Double, ry: Double, ease: Double) {
        let width = Double(self.width)
        let height = Double(self.height)
        if width <= 0.0 || height <= 0.0 || rx <= 0.0 || ry <= 0.0 {
            return
        }
        let soft = ease < 1.0
        let r = Double(nyxBubbleDiameter / 2.0) * (soft ? body.perspectiveScale : body.radiusScale) * 1.06 + 2.0
        let cx = Double(self.orbitCenterX)
        let cy = Double(self.orbitCenterY)
        let px = cx + body.x * rx
        let py = cy + body.y * ry
        let left = r
        let right = width - r
        let top = r
        let bottom = height - r
        if left < right {
            if px < left {
                body.x += ((left - cx) / rx - body.x) * ease
                if body.vx < 0.0 {
                    body.vx = 0.0
                }
                if !soft {
                    body.press(min(0.14, (left - px) / r * 0.5 + 0.04), -1.0, 0.0)
                }
            } else if px > right {
                body.x += ((right - cx) / rx - body.x) * ease
                if body.vx > 0.0 {
                    body.vx = 0.0
                }
                if !soft {
                    body.press(min(0.14, (px - right) / r * 0.5 + 0.04), 1.0, 0.0)
                }
            }
        }
        if top < bottom {
            if py < top {
                body.y += ((top - cy) / ry - body.y) * ease
                if body.vy < 0.0 {
                    body.vy = 0.0
                }
                if !soft {
                    body.press(min(0.14, (top - py) / r * 0.5 + 0.04), 0.0, -1.0)
                }
            } else if py > bottom {
                body.y += ((bottom - cy) / ry - body.y) * ease
                if body.vy > 0.0 {
                    body.vy = 0.0
                }
                if !soft {
                    body.press(min(0.14, (py - bottom) / r * 0.5 + 0.04), 0.0, 1.0)
                }
            }
        }
    }

    private func isClearOfAvatar(_ body: NyxOrbit, rx: Double, ry: Double) -> Bool {
        if self.avatarRadius <= 0.0 {
            return true
        }
        let ax = Double(self.orbitCenterX) + body.x * rx - Double(self.avatarCenter.x)
        let ay = Double(self.orbitCenterY) + body.y * ry - Double(self.avatarCenter.y)
        return hypot(ax, ay) > Double(self.avatarRadius) + Double(nyxBubbleDiameter / 2.0) * body.radiusScale
    }

    private func collide(rx: Double, ry: Double, settle: Double) {
        let base = Double(nyxBubbleDiameter / 2.0)
        let blow = 1300.0
        let avatarRadius = Double(self.avatarRadius)
        let cx = Double(self.orbitCenterX)
        let cy = Double(self.orbitCenterY)
        let acx = Double(self.avatarCenter.x)
        let acy = Double(self.avatarCenter.y)
        for i in 0 ..< self.bubbles.count {
            let a = self.bubbles[i].orbit
            let ra = base * a.radiusScale
            if !a.isPassing && a.isInFront && avatarRadius > 0.0 {
                let dx = cx + a.x * rx - acx
                let dy = cy + a.y * ry - acy
                let d = hypot(dx, dy)
                if d < avatarRadius + ra * 0.5 && d > 0.001 {
                    let nx = dx / d
                    let ny = dy / d
                    let closing = -(a.vx * rx * nx + a.vy * ry * ny)
                    if closing > 0.0 {
                        a.press(min(0.2, closing / blow), nx, ny)
                    }
                    let solid = avatarRadius * 0.62 + ra * 0.2
                    if a.state == .free && d < solid {
                        let depth = solid - d
                        a.x += depth * settle * nx / rx
                        a.y += depth * settle * ny / ry
                        if closing > 0.0 {
                            a.vx += 1.15 * closing * nx / rx
                            a.vy += 1.15 * closing * ny / ry
                        }
                        a.press(min(0.14, depth / ra), nx, ny)
                    }
                }
            }
            var j = i + 1
            while j < self.bubbles.count {
                defer {
                    j += 1
                }
                let b = self.bubbles[j].orbit
                if a.isInFront != b.isInFront || a.isPassing || b.isPassing {
                    continue
                }
                let rb = base * b.radiusScale
                let dx = (b.x - a.x) * rx
                let dy = (b.y - a.y) * ry
                let d = hypot(dx, dy)
                let touch = (ra + rb) * 0.92
                let contact = (ra + rb) * 0.7
                if d >= touch {
                    continue
                }
                let nx = d > 0.001 ? dx / d : 1.0
                let ny = d > 0.001 ? dy / d : 0.0
                var vn = (b.vx - a.vx) * rx * nx + (b.vy - a.vy) * ry * ny
                if vn < 0.0 {
                    let press = min(0.16, -vn / blow)
                    a.press(press, nx, ny)
                    b.press(press, nx, ny)
                    vn = max(vn, -maxKnock)
                }
                if d >= contact {
                    continue
                }
                let depth = contact - d
                let press = min(0.1, depth / (ra + rb) * 1.2)
                a.press(press, nx, ny)
                b.press(press, nx, ny)
                let move = depth * settle / 2.0
                a.x -= move * nx / rx
                a.y -= move * ny / ry
                b.x += move * nx / rx
                b.y += move * ny / ry
                if vn < 0.0 {
                    let impulse = -(1.0 + bounce) * vn / 2.0
                    a.vx -= impulse * nx / rx
                    a.vy -= impulse * ny / ry
                    b.vx += impulse * nx / rx
                    b.vy += impulse * ny / ry
                }
            }
        }
    }

    // MARK: Frame (Android prepareFrame + drawLayer + drawLight)

    func frame() {
        guard let rearView = self.rearView, rearView.bounds.width > 0.0 else {
            return
        }
        let now = CACurrentMediaTime()
        let width = rearView.bounds.width
        let realW = self.avatarSize.width
        let realH = self.avatarSize.height
        let sz: CGFloat = 96.0
        let aw = max(realW, sz)
        let ah = max(realH, sz)
        var acx = self.avatarCenter.x
        var acy = self.avatarCenter.y
        if realW < sz {
            acx = width / 2.0
        }
        if acy < 0.0 {
            acy = ah / 2.0
        }
        let orbitX = min((min(acx, width - acx) - 28.0) / CGFloat(ringWidth * maxDrift), aw * 2.1)
        self.orbitCenterX = acx
        self.orbitCenterY = acy
        self.orbitRadiusX = max(1.0, orbitX)
        self.orbitRadiusY = max(1.0, ah * 0.5)
        self.avatarRadius = min(realW, realH) / 2.0
        self.advance(now: now)

        // Android setCollapseProgress: (progress - 0.3) / 0.7 of the open header
        let open = 1.0 - clamp01(self.collapseFraction * 1.33)
        let collapseProgress = clamp01((open - 0.3) / 0.7)
        let closedAlpha = open
        let realCX = self.avatarCenter.x
        let realCY = self.avatarCenter.y

        for bubble in self.bubbles {
            let enterT = clamp01(CGFloat((now - bubble.enterStart) / 0.32))
            let enter = 1.0 - pow(1.0 - enterT, 3.0)
            var scale = lerp(0.5, 1.0, enter)
            bubble.alpha = enter * closedAlpha
            var gx = acx + self.orbitRadiusX * CGFloat(bubble.orbit.x)
            var gy = acy + self.orbitRadiusY * CGFloat(bubble.orbit.y)
            let collapseWithEnter = enter >= 1.0 ? collapseProgress : min(enter, collapseProgress)
            let delayFraction: CGFloat = 0.2
            let maxDelayFraction = 1.6 * delayFraction
            let intervalFraction = 1.0 - maxDelayFraction
            let delay = bubble.orbit.enterDelay * delayFraction
            let collapse = collapseWithEnter >= 1.0 - delay ? 1.0 : clamp01((collapseWithEnter - maxDelayFraction + delay) / intervalFraction)
            if collapse < 1.0 {
                let decelerated = 1.0 - (1.0 - collapse) * (1.0 - collapse)
                gx = lerp(realCX, gx, decelerated)
                gy = lerp(realCY, gy, collapse)
                scale = lerp(scale / 2.0, scale, collapse)
            }
            bubble.inFront = bubble.orbit.isInFront
            let rim = nyxBubbleDiameter / 2.0 * scale * CGFloat(bubble.orbit.radiusScale)
            bubble.bounds = CGRect(x: gx - rim, y: gy - rim, width: rim * 2.0, height: rim * 2.0)
            bubble.artworkScale = scale * CGFloat(bubble.orbit.perspectiveScale * (1.0 + 0.95 * bubble.orbit.lift))
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for bubble in self.bubbles {
            let host: CALayer = bubble.inFront ? self.frontView.layer : rearView.layer
            if bubble.rootLayer.superlayer !== host {
                bubble.rootLayer.removeFromSuperlayer()
                host.addSublayer(bubble.rootLayer)
            }
            bubble.rootLayer.frame = rearView.bounds
            bubble.rootLayer.zPosition = CGFloat(bubble.orbit.isLifted ? 2.0 + bubble.orbit.lift : bubble.orbit.depth)
            bubble.render(time: now)
            self.renderLight(bubble)
        }
        CATransaction.commit()
    }

    /// Android drawLight / drawAvatarLight, for the avatar: its rim burns in the bubble's color on the
    /// side facing it, the light washes in over the photo a third of the way to its middle.
    private func renderLight(_ bubble: NyxGiftBubble) {
        let layer = bubble.lightLayer
        if layer.superlayer !== self.frontView.layer {
            layer.removeFromSuperlayer()
            self.frontView.layer.insertSublayer(layer, at: 0)
        }
        layer.zPosition = -10.0
        let radius = self.avatarRadius
        let center = self.avatarCenter
        let bx = bubble.bounds.midX
        let by = bubble.bounds.midY
        let br = bubble.bounds.width / 2.0
        let lift = CGFloat(min(1.0, bubble.orbit.lift))
        let power = bubble.alpha * (0.62 + 0.6 * lift)
        let reach = br * avatarLightReach
        let dx = max(0.0, max((center.x - radius) - bx, bx - (center.x + radius)))
        let dy = max(0.0, max((center.y - radius) - by, by - (center.y + radius)))
        let gap = max(0.0, hypot(dx, dy) - br)
        guard bubble.alpha > 0.0, radius > 0.0, gap < reach else {
            layer.isHidden = true
            return
        }
        let near = 1.0 - gap / reach
        let intensity = near * (0.55 + 0.45 * near) * power
        guard intensity > 0.01 else {
            layer.isHidden = true
            return
        }
        layer.isHidden = false
        let lightRadius = br + reach
        let frame = CGRect(x: bx - lightRadius, y: by - lightRadius, width: lightRadius * 2.0, height: lightRadius * 2.0)
        layer.frame = frame
        self.lightMaskFrame(bubble, frame: frame)
        let local = CGPoint(x: center.x - frame.minX, y: center.y - frame.minY)

        // the wash: rings going in, each fainter
        let step = radius * avatarWashDepth / CGFloat(avatarWashRings)
        for ring in 0 ..< avatarWashRings {
            let shape = bubble.lightRings[ring]
            let fade = 1.0 - CGFloat(ring) / CGFloat(avatarWashRings)
            let a = clamp01(0.8 * fade * fade * intensity)
            let ringRadius = radius - step * (CGFloat(ring) + 0.5)
            shape.frame = CGRect(origin: .zero, size: frame.size)
            shape.lineWidth = step + 1.0
            shape.strokeColor = UIColor(white: 1.0, alpha: a).cgColor
            shape.path = CGPath(ellipseIn: CGRect(x: local.x - ringRadius, y: local.y - ringRadius, width: ringRadius * 2.0, height: ringRadius * 2.0), transform: nil)
        }
        // the rim, bright, and a thin glow just outside it
        let avatarRim: CGFloat = 1.7
        let rimShape = bubble.lightRings[avatarWashRings]
        let rimRadius = max(0.0, radius - avatarRim / 2.0)
        rimShape.frame = CGRect(origin: .zero, size: frame.size)
        rimShape.lineWidth = avatarRim
        rimShape.strokeColor = UIColor(white: 1.0, alpha: clamp01(1.5 * intensity)).cgColor
        rimShape.path = CGPath(ellipseIn: CGRect(x: local.x - rimRadius, y: local.y - rimRadius, width: rimRadius * 2.0, height: rimRadius * 2.0), transform: nil)
        let outerShape = bubble.lightRings[avatarWashRings + 1]
        let outerRadius = radius + avatarRim
        outerShape.frame = CGRect(origin: .zero, size: frame.size)
        outerShape.lineWidth = avatarRim * 2.5
        outerShape.strokeColor = UIColor(white: 1.0, alpha: clamp01(0.35 * intensity)).cgColor
        outerShape.path = CGPath(ellipseIn: CGRect(x: local.x - outerRadius, y: local.y - outerRadius, width: outerRadius * 2.0, height: outerRadius * 2.0), transform: nil)
    }

    private func lightMaskFrame(_ bubble: NyxGiftBubble, frame: CGRect) {
        bubble.lightMask.frame = CGRect(origin: .zero, size: frame.size)
    }

    // MARK: Touches (Android onGiftTouch)

    private func bubble(at point: CGPoint) -> NyxGiftBubble? {
        let ordered = self.bubbles.filter { $0.alpha > 0.0 }.sorted(by: { lhs, rhs in
            if lhs.inFront != rhs.inFront {
                return lhs.inFront
            }
            return lhs.rootLayer.zPosition > rhs.rootLayer.zPosition
        })
        for bubble in ordered {
            let d = hypot(point.x - bubble.bounds.midX, point.y - bubble.bounds.midY)
            if d <= bubble.bounds.width / 2.0 {
                return bubble
            }
        }
        return nil
    }

    func hasBubble(at point: CGPoint) -> Bool {
        return self.bubble(at: point) != nil
    }

    func touchBegan(at point: CGPoint) -> Bool {
        guard let hit = self.bubble(at: point) else {
            return false
        }
        self.resetDrag()
        self.movingGift = hit
        self.downPoint = point
        self.grab = CGPoint(x: point.x - hit.bounds.midX, y: point.y - hit.bounds.midY)
        self.heldX = hit.bounds.midX
        self.heldY = hit.bounds.midY
        self.heldVx = 0.0
        self.heldVy = 0.0
        self.holding = true
        self.dragging = false
        self.touchSamples = [(point, CACurrentMediaTime())]
        hit.orbit.state = .held
        hit.orbit.sunk = false
        return true
    }

    private func fingerVelocity() -> CGPoint {
        guard let last = self.touchSamples.last else {
            return CGPoint()
        }
        var first = last
        for sample in self.touchSamples.reversed() {
            first = sample
            if last.1 - sample.1 >= 0.08 {
                break
            }
        }
        let dt = last.1 - first.1
        if dt <= 0.0 {
            return CGPoint()
        }
        return CGPoint(x: (last.0.x - first.0.x) / CGFloat(dt), y: (last.0.y - first.0.y) / CGFloat(dt))
    }

    func touchMoved(to point: CGPoint) {
        guard self.movingGift != nil else {
            return
        }
        let now = CACurrentMediaTime()
        self.touchSamples.append((point, now))
        if self.touchSamples.count > 12 {
            self.touchSamples.removeFirst(self.touchSamples.count - 12)
        }
        let dx = point.x - self.downPoint.x
        let dy = point.y - self.downPoint.y
        if !self.dragging && dx * dx + dy * dy > 10.0 * 10.0 {
            self.dragging = true
        }
        if self.dragging {
            self.heldX = point.x - self.grab.x
            self.heldY = point.y - self.grab.y
            let velocity = self.fingerVelocity()
            self.heldVx = velocity.x
            self.heldVy = velocity.y
            self.lastMoveTime = now
        }
    }

    func touchEnded(at point: CGPoint, cancelled: Bool) {
        guard let gift = self.movingGift else {
            return
        }
        if cancelled {
            self.resetDrag()
            return
        }
        let wasDragging = self.dragging
        if wasDragging {
            var velocity = self.fingerVelocity()
            if CACurrentMediaTime() - self.lastMoveTime <= flickWindow && hypot(self.heldVx, self.heldVy) > hypot(velocity.x, velocity.y) {
                velocity = CGPoint(x: self.heldVx, y: self.heldVy)
            }
            self.release(gift, x: point.x - self.grab.x, y: point.y - self.grab.y, vx: velocity.x, vy: velocity.y)
        } else {
            self.release(gift, x: self.heldX, y: self.heldY, vx: 0.0, vy: 0.0)
        }
        self.resetDrag()
        if !wasDragging {
            self.openGift?(gift.gift)
        }
    }

    private func release(_ gift: NyxGiftBubble, x: CGFloat, y: CGFloat, vx: CGFloat, vy: CGFloat) {
        let body = gift.orbit
        let rx = Double(self.orbitRadiusX)
        let ry = Double(self.orbitRadiusY)
        body.x = Double(x - self.orbitCenterX) / rx
        body.y = Double(y - self.orbitCenterY) / ry
        let fingerSpeed = hypot(Double(vx), Double(vy))
        let scale = fingerSpeed > 0.0 ? min(fingerSpeed, maxReleaseSpeed) / fingerSpeed : 0.0
        body.state = .returning
        body.vx = Double(vx) * scale / rx
        body.vy = Double(vy) * scale / ry
    }

    private func resetDrag() {
        if let moving = self.movingGift, moving.orbit.state == .held {
            moving.orbit.state = .returning
        }
        self.movingGift = nil
        self.holding = false
        self.dragging = false
        self.heldVx = 0.0
        self.heldVy = 0.0
        self.touchSamples.removeAll()
    }
}
