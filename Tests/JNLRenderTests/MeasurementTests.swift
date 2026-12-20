import Foundation
import Testing
import JNLCore
@testable import JNLRender

@Suite struct MeasurementTests {
    @Test func fieldAndRevision() throws {
        let width = 160, height = 96
        var pixels = [Pixel]()
        for y in 0..<height {
            let gain: Float = 0.5-0.1*Float(y)/Float(height)
            pixels += [Pixel](repeating: Pixel(gain,gain,gain,1),count: width)
        }
        let image = try LinearImage(width: width,height: height,pixels: pixels)
        var r = RenderRequest(source: image,adjustments: .neutral,analysis: testAnalysis())
        let field = try Renderer.makeFlatFieldProfile(r,filename: "blank.pfm")
        try Renderer.validateFlatFieldProfile(field,for: [r])
        r.flatField = field
        let scan = try Scan(r)
        #expect(scan.field?.revision == field.renderRevision)
        #expect(abs(scan.read(80,0).x-scan.read(80,95).x) < 0.01)
        r.sourceCrop = .init(x: 0.2,y: 0,width: 0.5,height: 0.25)
        let cropped = try Scan(r)
        #expect(cropped.height == 24)
        #expect(cropped.read(30,0) == scan.read(62,0))
        r.nativePixelWidth = 300
        #expect(throws: RenderError.incompatibleFlatField) { try Scan(r) }
    }

    @Test func patchMeasurementsAndReanalysis() throws {
        var r = RenderRequest(source: try testScan(192,128),adjustments: .neutral,analysis: testAnalysis())
        let samples = try Renderer.sampleLinearPatches(r,at: [.init(x: 0.3,y: 0.3),.init(x: 0.7,y: 0.7)])
        #expect(samples.samples[0].green > samples.samples[1].green)
        let wb = try Renderer.sampleNeutralWhiteBalance(r,at: .center,sampleRadius: 0.025)
        #expect(wb.gains.red > 1 && wb.gains.blue < 1)
        #expect(throws: RenderError.outsideAperture) {
            try Renderer.sampleNeutralWhiteBalance(r,at: .init(x: 0.01,y: 0.01))
        }
        let ref = try Renderer.sampleDensityReference(r,at: .center)
        #expect(abs(ref.linearRGB.red-0.44828) < 0.001)
        r.adjustments.healSpots = [HealSpot(points: [.center],radius: 0.12,source: .init(x: 0.2,y: 0.2),mode: .clone)]
        #expect(try Renderer.sampleDensityReference(r,at: .center).linearRGB == ref.linearRGB)
        let corrected = try Renderer.sampleNeutralWhiteBalance(r,at: .center)
        #expect(corrected.sampledColor != wb.sampledColor)
        r.analysis?.setManualAperture(.init(x: 0.2,y: 0.2,width: 0.6,height: 0.6))
        r.forceAnalysis = true
        let fresh = try Renderer.analyze(r)
        #expect(fresh.manualAperture == r.analysis?.manualAperture)
        #expect(fresh.analyzedAt != r.analysis?.analyzedAt)
        r.adjustments.healSpots = nil
        #expect(try Renderer.analyze(r).densityStatistics == fresh.densityStatistics)
    }

    @Test func repairsAtCorners() throws {
        let r = RenderRequest(source: try testScan(),adjustments: .neutral)
        let spot = HealSpot(points: [.init(x: 0,y: 1)],radius: 0.1,source: .init(x: 1,y: 0),mode: .clone)
        let scan = try Scan(r)
        let tiles = try Repairs(scan,r,spots: [spot])
        #expect(abs(tiles.read(0,63).x-scan.read(95,0).x) < 0.001)
        #expect(tiles.read(70,50) == truncateHalf(scan.read(70,50)))
        _ = try Renderer.suggestHealSource(r,spot: HealSpot(points: [.center],radius: 0.06))
    }

    @Test func dustPlanes() throws {
        let w = 128,h = 100
        let pixels = [Pixel](repeating: Pixel(0.3,0.3,0.3,1),count: w*h)
        var plane = (0..<(w*h)).map { Float(0.84) + Float($0%17)*0.0003 }
        for y in 28...31 { for x in 65...68 { plane[y*w+x] = 0.15 } }
        let scan = try LinearImage(width: w,height: h,pixels: pixels,infrared: plane)
        let r = RenderRequest(source: scan)
        let dust = try Renderer.detectDust(r)
        #expect(dust.channel == .infrared)
        #expect(dust.spots.first?.anchor.y ?? 0 > 0.6)
        let visible = try Renderer.detectDust(RenderRequest(source: LinearImage(width: w,height: h,pixels: pixels)))
        #expect(visible.channel == .visible)
    }
}
