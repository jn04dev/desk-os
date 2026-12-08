#!/usr/bin/env swift
import Accelerate
import CoreGraphics
import Foundation
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

// Reproducible macOS Big Sur / Sequoia / Tahoe AppIcon generator for DeskMacApp.
// Reads the crisp iOS artwork (`DeskApp/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png`),
// applies edge-preserving bilateral debanding + triangular PDF dithering across the dark radial glow
// to remove 8-bit concentric banding while preserving the amber `> |||` glyph razor-sharp,
// masks into Apple's official 824x824 continuous superellipse squircle (n = 5.0) on a transparent
// 1024x1024 RGBA canvas with a soft downward drop shadow and 1px top inner rim catchlight,
// and exports all 10 required macOS icon PNGs using Accelerate vImage Lanczos resampling.

let rootDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let sourceURL = rootDir.appendingPathComponent("DeskApp/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png")
let outputDir = rootDir.appendingPathComponent("DeskMacApp/Assets.xcassets/AppIcon.appiconset", isDirectory: true)

let canvasSize = 1024
let tileSize = 824
let tileOrigin = (canvasSize - tileSize) / 2 // 100px margin on all 4 sides

guard let src = CGImageSourceCreateWithURL(sourceURL as CFURL, nil),
      let srcCGImage = CGImageSourceCreateImageAtIndex(src, 0, nil)
else {
    fputs("ERROR: Failed to read source icon at \(sourceURL.path)\n", stderr)
    exit(1)
}

guard let srgbSpace = CGColorSpace(name: CGColorSpace.sRGB) else {
    fputs("ERROR: Failed to create sRGB color space\n", stderr)
    exit(1)
}

// 1. Render source artwork into a 1024x1024 8-bit RGBA sRGB buffer.
var srcPixels = [UInt8](repeating: 0, count: canvasSize * canvasSize * 4)
srcPixels.withUnsafeMutableBytes { rawBuf in
    guard let ctx = CGContext(
        data: rawBuf.baseAddress,
        width: canvasSize,
        height: canvasSize,
        bitsPerComponent: 8,
        bytesPerRow: canvasSize * 4,
        space: srgbSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        fputs("ERROR: Failed to create source decode context\n", stderr)
        exit(1)
    }
    ctx.interpolationQuality = .high
    ctx.draw(srcCGImage, in: CGRect(x: 0, y: 0, width: canvasSize, height: canvasSize))
}

// 2. Edge-preserving dark-background debanding in Float32 + triangular PDF (TPDF) dithering.
// Smooths ONLY low-luminance quantized radial plateaus while preserving the bright amber glyph
// and crisp glyph shadow edges untouched.
let pixelCount = canvasSize * canvasSize
var srcF = [Float](repeating: 0, count: pixelCount * 3)
for i in 0..<pixelCount {
    srcF[i * 3 + 0] = Float(srcPixels[i * 4 + 0]) / 255.0
    srcF[i * 3 + 1] = Float(srcPixels[i * 4 + 1]) / 255.0
    srcF[i * 3 + 2] = Float(srcPixels[i * 4 + 2]) / 255.0
}

// Separable bilateral-like pass (horizontal then vertical) gated strictly to dark background pixels.
func smoothstep(_ edge0: Float, _ edge1: Float, _ x: Float) -> Float {
    let t = max(0.0, min(1.0, (x - edge0) / (edge1 - edge0)))
    return t * t * (3.0 - 2.0 * t)
}

func bilateralPass(input: [Float], horizontal: Bool, radius: Int, sigmaRange: Float) -> [Float] {
    var out = input
    let invTwoSigmaRangeSq = 1.0 / (2.0 * sigmaRange * sigmaRange)
    let sigmaSpatial = Float(radius) * 0.55
    let invTwoSigmaSpatialSq = 1.0 / (2.0 * sigmaSpatial * sigmaSpatial)
    var spatialWeights = [Float](repeating: 0, count: radius * 2 + 1)
    for k in -radius...radius {
        spatialWeights[k + radius] = exp(-Float(k * k) * invTwoSigmaSpatialSq)
    }

    for y in 0..<canvasSize {
        for x in 0..<canvasSize {
            let idx = (y * canvasSize + x) * 3
            let r0 = input[idx]
            let g0 = input[idx + 1]
            let b0 = input[idx + 2]
            let peak = max(r0, max(g0, b0))

            // Only deband dark background & faint aura pixels; keep bright amber glyph 100% untouched.
            let darkMask = 1.0 - smoothstep(0.24, 0.40, peak)
            if darkMask <= 0.001 {
                continue
            }

            var sumR: Float = 0
            var sumG: Float = 0
            var sumB: Float = 0
            var sumW: Float = 0

            for k in -radius...radius {
                let nx = horizontal ? max(0, min(canvasSize - 1, x + k)) : x
                let ny = horizontal ? y : max(0, min(canvasSize - 1, y + k))
                let nIdx = (ny * canvasSize + nx) * 3
                let nr = input[nIdx]
                let ng = input[nIdx + 1]
                let nb = input[nIdx + 2]
                let dr = nr - r0
                let dg = ng - g0
                let db = nb - b0
                let colorDistSq = dr * dr + dg * dg + db * db
                let w = spatialWeights[k + radius] * exp(-colorDistSq * invTwoSigmaRangeSq)
                sumR += nr * w
                sumG += ng * w
                sumB += nb * w
                sumW += w
            }

            if sumW > 0 {
                let invW = 1.0 / sumW
                out[idx] = r0 + (sumR * invW - r0) * darkMask
                out[idx + 1] = g0 + (sumG * invW - g0) * darkMask
                out[idx + 2] = b0 + (sumB * invW - b0) * darkMask
            }
        }
    }
    return out
}

// Two gentle separable bilateral deband passes dissolve wide 8-bit plateaus cleanly.
let passH = bilateralPass(input: srcF, horizontal: true, radius: 14, sigmaRange: 0.022)
let debandedF = bilateralPass(input: passH, horizontal: false, radius: 14, sigmaRange: 0.022)

// Deterministic splitmix64 PRNG for reproducible triangular PDF (TPDF) dithering (~0.85 LSB).
var rngState: UInt64 = 0xD35C_2026_1128_0005
@inline(__always)
func nextUnitFloat() -> Float {
    rngState &+= 0x9E37_79B9_7F4A_7C15
    var z = rngState
    z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
    z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
    z = z ^ (z >> 31)
    return Float(z >> 40) / Float(1 << 24)
}

var cleanArtworkBytes = [UInt8](repeating: 255, count: pixelCount * 4)
for i in 0..<pixelCount {
    let r = debandedF[i * 3 + 0]
    let g = debandedF[i * 3 + 1]
    let b = debandedF[i * 3 + 2]
    let peak = max(r, max(g, b))
    let ditherMask = 1.0 - smoothstep(0.32, 0.55, peak)
    // Triangular PDF dither in [-0.85, +0.85] LSB before 8-bit quantization.
    let tpdf = (nextUnitFloat() - nextUnitFloat()) * (0.85 / 255.0) * ditherMask

    cleanArtworkBytes[i * 4 + 0] = UInt8(max(0, min(255, Int(((r + tpdf) * 255.0).rounded()))))
    cleanArtworkBytes[i * 4 + 1] = UInt8(max(0, min(255, Int(((g + tpdf) * 255.0).rounded()))))
    cleanArtworkBytes[i * 4 + 2] = UInt8(max(0, min(255, Int(((b + tpdf) * 255.0).rounded()))))
    cleanArtworkBytes[i * 4 + 3] = 255
}

func makeCGImage(from rgbaBytes: [UInt8], width: Int, height: Int, premultiplied: Bool) -> CGImage? {
    let data = Data(rgbaBytes)
    guard let provider = CGDataProvider(data: data as CFData) else { return nil }
    let alphaInfo: CGImageAlphaInfo = premultiplied ? .premultipliedLast : .last
    return CGImage(
        width: width,
        height: height,
        bitsPerComponent: 8,
        bitsPerPixel: 32,
        bytesPerRow: width * 4,
        space: srgbSpace,
        bitmapInfo: CGBitmapInfo(rawValue: alphaInfo.rawValue),
        provider: provider,
        decode: nil,
        shouldInterpolate: true,
        intent: .defaultIntent
    )
}

guard let cleanArtworkImage = makeCGImage(from: cleanArtworkBytes, width: canvasSize, height: canvasSize, premultiplied: true) else {
    fputs("ERROR: Failed to construct debanded artwork CGImage\n", stderr)
    exit(1)
}

// 3. Build Apple's exact macOS Big Sur / Sequoia 824x824 continuous squircle
// (`RoundedRectangle(cornerRadius: 185.4, style: .continuous)` = 22.5% of 824px, straight sides + G2 continuous corners)
// with soft downward drop shadow (offset y=+12px downward, blur 22px, opacity 28%)
// and ultra-subtle 1px top inner rim highlight.
let tileRect = CGRect(x: CGFloat(tileOrigin), y: CGFloat(tileOrigin), width: CGFloat(tileSize), height: CGFloat(tileSize))
let cornerRadius: CGFloat = 185.4
let squirclePath = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).path(in: tileRect).cgPath
let innerRimPath = RoundedRectangle(cornerRadius: cornerRadius - 0.75, style: .continuous).path(in: tileRect.insetBy(dx: 0.75, dy: 0.75)).cgPath

// Render the crisp masked squircle tile + subtle 1px top inner rim highlight into a 1024x1024 RGBA buffer.
var maskedTileBytes = [UInt8](repeating: 0, count: pixelCount * 4)
maskedTileBytes.withUnsafeMutableBytes { rawBuf in
    guard let ctx = CGContext(
        data: rawBuf.baseAddress,
        width: canvasSize,
        height: canvasSize,
        bitsPerComponent: 8,
        bytesPerRow: canvasSize * 4,
        space: srgbSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        fputs("ERROR: Failed to create masked tile context\n", stderr)
        exit(1)
    }
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    ctx.clear(CGRect(x: 0, y: 0, width: canvasSize, height: canvasSize))

    // Clip to Apple's exact continuous squircle and draw debanded artwork inside 824x824.
    ctx.saveGState()
    ctx.addPath(squirclePath)
    ctx.clip()
    ctx.interpolationQuality = .high
    ctx.draw(cleanArtworkImage, in: tileRect)

    // Ultra-subtle 1px top inner rim highlight (strongest at top edge, softly fading down the sides).
    // Note: in CoreGraphics origin is bottom-left, so top of tile is maxY = tileOrigin + tileSize.
    ctx.saveGState()
    ctx.addPath(innerRimPath)
    ctx.setLineWidth(1.5)
    ctx.replacePathWithStrokedPath()
    ctx.clip()
    let rimColors = [
        CGColor(colorSpace: srgbSpace, components: [1.0, 1.0, 1.0, 0.14])!,
        CGColor(colorSpace: srgbSpace, components: [1.0, 1.0, 1.0, 0.04])!,
        CGColor(colorSpace: srgbSpace, components: [1.0, 1.0, 1.0, 0.02])!,
    ] as CFArray
    let rimLocations: [CGFloat] = [0.0, 0.35, 1.0]
    if let rimGradient = CGGradient(colorsSpace: srgbSpace, colors: rimColors, locations: rimLocations) {
        ctx.drawLinearGradient(
            rimGradient,
            start: CGPoint(x: tileRect.midX, y: tileRect.maxY),
            end: CGPoint(x: tileRect.midX, y: tileRect.minY),
            options: []
        )
    }
    ctx.restoreGState()
    ctx.restoreGState()
}

guard let maskedTileImage = makeCGImage(from: maskedTileBytes, width: canvasSize, height: canvasSize, premultiplied: true) else {
    fputs("ERROR: Failed to construct masked squircle CGImage\n", stderr)
    exit(1)
}

// 4. Composite soft downward drop shadow (offset y=+12px downward, blur 22px, opacity 28%) + squircle tile.
var master1024Bytes = [UInt8](repeating: 0, count: pixelCount * 4)
master1024Bytes.withUnsafeMutableBytes { rawBuf in
    guard let ctx = CGContext(
        data: rawBuf.baseAddress,
        width: canvasSize,
        height: canvasSize,
        bitsPerComponent: 8,
        bytesPerRow: canvasSize * 4,
        space: srgbSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        fputs("ERROR: Failed to create master composite context\n", stderr)
        exit(1)
    }
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    ctx.clear(CGRect(x: 0, y: 0, width: canvasSize, height: canvasSize))

    // Draw soft downward drop shadow behind the exact continuous squircle.
    ctx.saveGState()
    let shadowColor = CGColor(colorSpace: srgbSpace, components: [0.0, 0.0, 0.0, 0.28])!
    ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 22, color: shadowColor)
    ctx.addPath(squirclePath)
    ctx.setFillColor(CGColor(colorSpace: srgbSpace, components: [0.0, 0.0, 0.0, 1.0])!)
    ctx.fillPath()
    ctx.restoreGState()

    // Draw crisp squircle tile cleanly on top.
    ctx.draw(maskedTileImage, in: CGRect(x: 0, y: 0, width: canvasSize, height: canvasSize))
}

// 5. High-quality Lanczos downsampling via Accelerate vImageScale_ARGB8888 to all 10 required sizes.
func lanczosResize(srcPremulRGBA: [UInt8], srcSize: Int, dstSize: Int) -> [UInt8] {
    if srcSize == dstSize {
        return srcPremulRGBA
    }
    var srcCopy = srcPremulRGBA
    var dstBytes = [UInt8](repeating: 0, count: dstSize * dstSize * 4)
    srcCopy.withUnsafeMutableBytes { srcPtr in
        dstBytes.withUnsafeMutableBytes { dstPtr in
            var srcBuf = vImage_Buffer(
                data: srcPtr.baseAddress!,
                height: vImagePixelCount(srcSize),
                width: vImagePixelCount(srcSize),
                rowBytes: srcSize * 4
            )
            var dstBuf = vImage_Buffer(
                data: dstPtr.baseAddress!,
                height: vImagePixelCount(dstSize),
                width: vImagePixelCount(dstSize),
                rowBytes: dstSize * 4
            )
            let err = vImageScale_ARGB8888(&srcBuf, &dstBuf, nil, vImage_Flags(kvImageHighQualityResampling))
            if err != kvImageNoError {
                fputs("ERROR: vImageScale_ARGB8888 failed (\(err)) for size \(dstSize)\n", stderr)
                exit(1)
            }
        }
    }
    return dstBytes
}

func writePNG(rgbaPremulBytes: [UInt8], size: Int, to url: URL) throws {
    guard let image = makeCGImage(from: rgbaPremulBytes, width: size, height: size, premultiplied: true),
          let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
    else {
        throw NSError(domain: "DeskIconGen", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to create PNG destination for \(url.lastPathComponent)"])
    }
    CGImageDestinationAddImage(dest, image, nil)
    guard CGImageDestinationFinalize(dest) else {
        throw NSError(domain: "DeskIconGen", code: 2, userInfo: [NSLocalizedDescriptionKey: "Failed to write PNG \(url.lastPathComponent)"])
    }
}

let outputs: [(String, Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024),
]

for (filename, px) in outputs {
    let resized = lanczosResize(srcPremulRGBA: master1024Bytes, srcSize: canvasSize, dstSize: px)
    let outURL = outputDir.appendingPathComponent(filename)
    try writePNG(rgbaPremulBytes: resized, size: px, to: outURL)
    print("[mac-icon] Generated \(filename) (\(px)x\(px) RGBA)")
}
