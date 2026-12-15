#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation
import QuartzCore

/// Generates the 1024x1024 macOS app icon for VPS Panel.
/// Design: Modern macOS squircle tile (824x824 centered on 1024x1024) with
/// two stacked server rack blades over a Lucide-style activity pulse waveform.

let canvasSize: CGFloat = 1024
let tileSize: CGFloat = 824
let tileOrigin = (canvasSize - tileSize) / 2.0 // 100.0
let tileRect = CGRect(x: tileOrigin, y: tileOrigin, width: tileSize, height: tileSize)
let cornerRadius: CGFloat = tileSize * 0.225 // 185.4, standard macOS continuous squircle

func makeColor(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1.0) -> CGColor {
    CGColor(srgbRed: r / 255.0, green: g / 255.0, blue: b / 255.0, alpha: a)
}

func makeContinuousSquircleMask(size: CGSize, rect: CGRect, radius: CGFloat) -> CGImage {
    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(
        data: nil,
        width: Int(size.width),
        height: Int(size.height),
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!

    let container = CALayer()
    container.frame = CGRect(origin: .zero, size: size)
    container.backgroundColor = CGColor.clear

    let tileLayer = CALayer()
    tileLayer.frame = rect
    tileLayer.cornerRadius = radius
    tileLayer.cornerCurve = .continuous
    tileLayer.backgroundColor = CGColor.white
    container.addSublayer(tileLayer)

    container.render(in: ctx)
    return ctx.makeImage()!
}

func renderIcon(to outputPath: String) throws {
    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(
        data: nil,
        width: Int(canvasSize),
        height: Int(canvasSize),
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!

    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high

    // 1. Soft macOS icon drop shadow inside the 100px transparent margin
    do {
        let shadowLayer = CALayer()
        shadowLayer.frame = CGRect(x: 0, y: 0, width: canvasSize, height: canvasSize)
        shadowLayer.backgroundColor = CGColor.clear

        let card = CALayer()
        card.frame = tileRect
        card.cornerRadius = cornerRadius
        card.cornerCurve = .continuous
        card.backgroundColor = makeColor(11, 17, 32, 1.0)
        card.shadowColor = CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1.0)
        card.shadowOpacity = 0.36
        card.shadowOffset = CGSize(width: 0, height: -14)
        card.shadowRadius = 22
        shadowLayer.addSublayer(card)

        let contact = CALayer()
        contact.frame = tileRect
        contact.cornerRadius = cornerRadius
        contact.cornerCurve = .continuous
        contact.backgroundColor = makeColor(11, 17, 32, 1.0)
        contact.shadowColor = CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1.0)
        contact.shadowOpacity = 0.20
        contact.shadowOffset = CGSize(width: 0, height: -3)
        contact.shadowRadius = 6
        shadowLayer.addSublayer(contact)

        shadowLayer.render(in: ctx)
    }

    // 2. Render tile interior into offscreen context
    let tileCtx = CGContext(
        data: nil,
        width: Int(canvasSize),
        height: Int(canvasSize),
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    tileCtx.setAllowsAntialiasing(true)
    tileCtx.setShouldAntialias(true)

    // Deep slate-navy vertical gradient
    let bgGrad = CGGradient(
        colorsSpace: colorSpace,
        colors: [
            makeColor(34, 48, 74),
            makeColor(17, 25, 42),
            makeColor(9, 14, 26)
        ] as CFArray,
        locations: [0.0, 0.52, 1.0]
    )!
    tileCtx.drawLinearGradient(
        bgGrad,
        start: CGPoint(x: canvasSize / 2, y: tileRect.maxY),
        end: CGPoint(x: canvasSize / 2, y: tileRect.minY),
        options: []
    )

    // Ambient radial glows for subtle atmospheric depth
    let blueGlow = CGGradient(
        colorsSpace: colorSpace,
        colors: [makeColor(56, 189, 248, 0.14), makeColor(56, 189, 248, 0.0)] as CFArray,
        locations: [0.0, 1.0]
    )!
    tileCtx.drawRadialGradient(
        blueGlow,
        startCenter: CGPoint(x: canvasSize * 0.34, y: canvasSize * 0.70),
        startRadius: 0,
        endCenter: CGPoint(x: canvasSize * 0.34, y: canvasSize * 0.70),
        endRadius: 430,
        options: []
    )

    let emeraldGlow = CGGradient(
        colorsSpace: colorSpace,
        colors: [makeColor(16, 185, 129, 0.18), makeColor(16, 185, 129, 0.0)] as CFArray,
        locations: [0.0, 1.0]
    )!
    tileCtx.drawRadialGradient(
        emeraldGlow,
        startCenter: CGPoint(x: canvasSize * 0.52, y: canvasSize * 0.33),
        startRadius: 0,
        endCenter: CGPoint(x: canvasSize * 0.52, y: canvasSize * 0.33),
        endRadius: 360,
        options: []
    )

    // 3. Motif on a 24x24 Lucide-proportioned grid (576x576 centered, 24px/unit, 2px-at-24px stroke = 48px)
    let unit: CGFloat = 24.0
    let glyphSize = 24.0 * unit // 576
    let glyphLeft = (canvasSize - glyphSize) / 2.0 // 224
    let glyphTop = (canvasSize - glyphSize) / 2.0  // 224
    let strokeW = 2.0 * unit // 48px

    func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
        CGPoint(
            x: glyphLeft + x * unit,
            y: canvasSize - (glyphTop + y * unit)
        )
    }

    func rectFromGrid(x: CGFloat, y: CGFloat, w: CGFloat, h: CGFloat) -> CGRect {
        CGRect(
            x: glyphLeft + x * unit,
            y: canvasSize - (glyphTop + (y + h) * unit),
            width: w * unit,
            height: h * unit
        )
    }

    // Two stacked server rack blades in upper zone (x=2..22, aligned with pulse)
    let blade1Rect = rectFromGrid(x: 2.0, y: 1.8, w: 20.0, h: 4.5)
    let blade2Rect = rectFromGrid(x: 2.0, y: 7.7, w: 20.0, h: 4.5)
    let bladeRadius = 1.45 * unit

    let blade1Path = CGPath(roundedRect: blade1Rect, cornerWidth: bladeRadius, cornerHeight: bladeRadius, transform: nil)
    let blade2Path = CGPath(roundedRect: blade2Rect, cornerWidth: bladeRadius, cornerHeight: bladeRadius, transform: nil)

    let blades: [(path: CGPath, centerY: CGFloat, ledColor: CGColor, ledCore: CGColor)] = [
        (blade1Path, 4.05, makeColor(16, 185, 129), makeColor(110, 231, 183)),
        (blade2Path, 9.95, makeColor(14, 165, 233), makeColor(125, 211, 252))
    ]

    for blade in blades {
        // Subtle drop shadow under each hardware blade
        tileCtx.saveGState()
        tileCtx.setShadow(offset: CGSize(width: 0, height: -8), blur: 18, color: makeColor(0, 0, 0, 0.45))
        tileCtx.setFillColor(makeColor(226, 232, 240, 1.0))
        tileCtx.addPath(blade.path)
        tileCtx.fillPath()
        tileCtx.restoreGState()

        // Anodized silver-slate metallic gradient fill
        tileCtx.saveGState()
        tileCtx.addPath(blade.path)
        tileCtx.clip()
        let grad = CGGradient(
            colorsSpace: colorSpace,
            colors: [makeColor(248, 250, 252, 0.98), makeColor(203, 213, 225, 0.94)] as CFArray,
            locations: [0.0, 1.0]
        )!
        let box = blade.path.boundingBox
        tileCtx.drawLinearGradient(
            grad,
            start: CGPoint(x: box.midX, y: box.maxY),
            end: CGPoint(x: box.midX, y: box.minY),
            options: []
        )

        // Subtle top inner specular highlight inside blade
        tileCtx.setStrokeColor(makeColor(255, 255, 255, 0.65))
        tileCtx.setLineWidth(3.0)
        tileCtx.addPath(blade.path)
        tileCtx.strokePath()
        tileCtx.restoreGState()

        // Status LED dot on left of blade
        let ledCenter = pt(5.0, blade.centerY)
        let ledRadius = 0.95 * unit
        tileCtx.saveGState()
        tileCtx.setFillColor(blade.ledColor)
        tileCtx.fillEllipse(in: CGRect(
            x: ledCenter.x - ledRadius,
            y: ledCenter.y - ledRadius,
            width: ledRadius * 2,
            height: ledRadius * 2
        ))
        // Subtle bright core highlight on LED
        let coreRadius = 0.42 * unit
        tileCtx.setFillColor(blade.ledCore)
        tileCtx.fillEllipse(in: CGRect(
            x: ledCenter.x - coreRadius * 1.15,
            y: ledCenter.y - coreRadius * 0.65,
            width: coreRadius * 2,
            height: coreRadius * 2
        ))
        tileCtx.restoreGState()

        // Clean recessed horizontal drive/vent slot bar on right of blade
        tileCtx.saveGState()
        tileCtx.setLineWidth(1.25 * unit)
        tileCtx.setLineCap(.round)
        tileCtx.setStrokeColor(makeColor(30, 41, 59, 0.44))
        tileCtx.move(to: pt(8.5, blade.centerY))
        tileCtx.addLine(to: pt(19.0, blade.centerY))
        tileCtx.strokePath()
        tileCtx.restoreGState()
    }

    // Bold unobstructed Lucide-style pulse waveform in lower zone (y=15.0..22.2)
    let pulsePath = CGMutablePath()
    pulsePath.move(to: pt(2.0, 18.8))
    pulsePath.addLine(to: pt(6.5, 18.8))
    pulsePath.addLine(to: pt(9.4, 15.0))
    pulsePath.addLine(to: pt(13.4, 22.2))
    pulsePath.addLine(to: pt(16.4, 16.8))
    pulsePath.addLine(to: pt(18.4, 18.8))
    pulsePath.addLine(to: pt(22.0, 18.8))

    // Soft emerald glow behind pulse
    tileCtx.saveGState()
    tileCtx.setShadow(offset: .zero, blur: 26, color: makeColor(16, 185, 129, 0.78))
    tileCtx.setLineWidth(strokeW)
    tileCtx.setLineCap(.round)
    tileCtx.setLineJoin(.round)
    tileCtx.setStrokeColor(makeColor(52, 211, 153, 1.0))
    tileCtx.addPath(pulsePath)
    tileCtx.strokePath()
    tileCtx.restoreGState()

    // Crisp emerald-mint gradient stroke over glow
    tileCtx.saveGState()
    tileCtx.setLineWidth(strokeW)
    tileCtx.setLineCap(.round)
    tileCtx.setLineJoin(.round)
    tileCtx.addPath(pulsePath)
    tileCtx.replacePathWithStrokedPath()
    tileCtx.clip()
    let pulseGrad = CGGradient(
        colorsSpace: colorSpace,
        colors: [makeColor(167, 243, 208, 1.0), makeColor(52, 211, 153, 1.0), makeColor(16, 185, 129, 1.0)] as CFArray,
        locations: [0.0, 0.5, 1.0]
    )!
    tileCtx.drawLinearGradient(
        pulseGrad,
        start: CGPoint(x: canvasSize / 2, y: pt(12, 14.0).y),
        end: CGPoint(x: canvasSize / 2, y: pt(12, 23.2).y),
        options: []
    )
    tileCtx.restoreGState()

    // 4. Composite masked tile + top-lit inner bevel onto final canvas
    let tileImage = tileCtx.makeImage()!
    let squircleMask = makeContinuousSquircleMask(
        size: CGSize(width: canvasSize, height: canvasSize),
        rect: tileRect,
        radius: cornerRadius
    )

    ctx.saveGState()
    ctx.clip(to: CGRect(x: 0, y: 0, width: canvasSize, height: canvasSize), mask: squircleMask)
    ctx.draw(tileImage, in: CGRect(x: 0, y: 0, width: canvasSize, height: canvasSize))

    // Subtle glass inner rim highlight (brighter on top edge)
    let rimLayer = CALayer()
    rimLayer.frame = CGRect(x: 0, y: 0, width: canvasSize, height: canvasSize)
    let innerBorder = CALayer()
    innerBorder.frame = tileRect
    innerBorder.cornerRadius = cornerRadius
    innerBorder.cornerCurve = .continuous
    innerBorder.borderWidth = 3.0
    innerBorder.borderColor = makeColor(255, 255, 255, 0.16)
    rimLayer.addSublayer(innerBorder)
    rimLayer.render(in: ctx)
    ctx.restoreGState()

    // Write PNG
    let outImage = ctx.makeImage()!
    let rep = NSBitmapImageRep(cgImage: outImage)
    rep.size = NSSize(width: canvasSize, height: canvasSize)
    guard let pngData = rep.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "IconGen", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to encode PNG"])
    }
    let outURL = URL(fileURLWithPath: outputPath)
    try FileManager.default.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    try pngData.write(to: outURL)
    print("Wrote \(outputPath)")
}

let output = CommandLine.arguments.dropFirst().first ?? "Resources/icon/AppIcon-1024.png"
try renderIcon(to: output)
