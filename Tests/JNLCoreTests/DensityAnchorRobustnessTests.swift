import Foundation
import Testing
import JNLCore

/// Automatic Dmin/Dmax anchors measured on a simulated C-41 negative that is
/// deliberately not the inverse of JNL's converter: the three layers have
/// different contrast and speed, a soft toe and shoulder, and both the dyes and
/// the camera filters overlap. Each scene photographs a ColorChecker.
@Suite("JNLCore density anchor robustness")
struct DensityAnchorRobustnessTests {
    @Test("A normal scan keeps its verified film border and neutral white")
    func normalScanKeepsBorder() throws {
        let film = SimulatedFilm()
        let analysis = film.analysis(of: SimulatedScene())
        let statistics = try #require(analysis.densityStatistics)
        #expect(statistics.filmBaseSource == .filmBorder)
        #expect(statistics.maximumDensitySource == .densestRegion)
        expectBase(statistics.filmBaseLinear, near: film.unexposed, tolerance: 0.01)

        let profile = DensityDevelopmentProfile(analysis: analysis)
        #expect(profile.filmBaseOrigin == .filmBorder)
        let cast = film.grayCast(profile)
        #expect(cast.mean < 1.5)
        #expect(cast.maximum < 2.5)
    }

    @Test("A tight crop's gray surround is not taken for clear film base")
    func tightCropRejectsSceneBorder() throws {
        let film = SimulatedFilm()
        let analysis = film.analysis(of: SimulatedScene(border: false))
        let statistics = try #require(analysis.densityStatistics)
        // The frame detector locks onto the chart; the 18% gray around it is
        // several times denser than clear base and must be rejected.
        #expect(statistics.filmBaseSource == .frameHighlight)
        #expect(statistics.filmBaseSampleCount == 0)
        #expect(DensityDevelopmentProfile(analysis: analysis).filmBaseOrigin == .frameHighlight)
        // Nothing in the picture is brighter than the fallback estimate.
        let highlight = try #require(statistics.apertureHighlightLinear)
        #expect(statistics.filmBaseLinear.green >= highlight.green * 0.8)
    }

    @Test("Sky and grass at the edge of a tight crop fall back, then reuse the roll base")
    func tightCropReusesRollBase() throws {
        let film = SimulatedFilm()
        let crop = film.analysis(of: SimulatedScene(border: false, landscape: true))
        let statistics = try #require(crop.densityStatistics)
        #expect(statistics.filmBaseSource == .frameHighlight)

        let siblings = [
            film.analysis(of: SimulatedScene()),
            film.analysis(of: SimulatedScene(landscape: true))
        ]
        let roll = try #require(RollDensityReference.make(from: siblings + [crop], flatFieldRevision: nil))
        #expect(roll.contributingFrameCount == 2)
        expectBase(roll.filmBaseLinear, near: film.unexposed, tolerance: 0.01)

        let profile = DensityDevelopmentProfile(analysis: crop, rollReference: roll)
        #expect(profile.filmBaseOrigin == .roll)
        #expect(profile.isValid)
        expectBase(profile.baseLinear, near: film.unexposed, tolerance: 0.01)
        let cast = film.grayCast(profile)
        #expect(cast.mean < 1.5)
        #expect(cast.maximum < 2.5)
    }

    @Test("A warm sky denser than the white patch no longer tints the neutrals")
    func warmSkyUsesNeutralHighlight() throws {
        let film = SimulatedFilm()
        let scene = SimulatedScene(warmSky: true)
        let analysis = film.analysis(of: scene)
        let statistics = try #require(analysis.densityStatistics)
        #expect(statistics.filmBaseSource == .filmBorder)
        #expect(statistics.maximumDensitySource == .neutralHighlight)

        let corrected = film.grayCast(DensityDevelopmentProfile(analysis: analysis))
        let densest = film.grayCast(film.densestRegionProfile(for: scene, analysis: analysis))
        #expect(densest.mean > 3.5)
        #expect(corrected.mean < 1.5)
        #expect(corrected.maximum < 2.5)
    }

    @Test("Without an equally dense white, a coloured densest region is kept")
    func brightWarmSkyKeepsDensestRegion() throws {
        let film = SimulatedFilm()
        // Two stops brighter: no white is measured at the sky's density, and
        // greys alone cannot be told from one shaded coloured surface.
        let scene = SimulatedScene(warmSky: true, skyBoost: 4)
        let analysis = film.analysis(of: scene)
        let statistics = try #require(analysis.densityStatistics)
        #expect(statistics.maximumDensitySource == .densestRegion)
        expectSameMaximum(statistics, film.densestRegionProfile(for: scene, analysis: analysis))
    }

    @Test("Smooth colour gradients never replace a small or neutral white")
    func colourRampsKeepWhite() throws {
        let film = SimulatedFilm()
        // No chart and no greys: a sky gradient (also reaching the shadows),
        // a face shaded into deep shadow, and an overcast sky above a face.
        for ramp in [SimulatedScene.Ramp.sky, .darkSky, .skin, .overcastFace] {
            let scene = SimulatedScene(ramp: ramp)
            let analysis = film.analysis(of: scene)
            let statistics = try #require(analysis.densityStatistics)
            #expect(statistics.filmBaseSource == .filmBorder)
            #expect(statistics.maximumDensitySource == .densestRegion)
            expectSameMaximum(statistics, film.densestRegionProfile(for: scene, analysis: analysis))
        }
    }

    @Test("A borderless frame checks its Dmax against the roll base it uses")
    func borderlessFrameChecksMaximumAgainstRollBase() throws {
        let film = SimulatedFilm()
        // Tight crop of the warm-sky scene: the detector falls back, so no
        // border is searched and the sky lies inside the picture.
        let scene = SimulatedScene(border: false, warmSky: true, landscape: true)
        let alone = try #require(film.analysis(of: scene).densityStatistics)
        #expect(alone.filmBaseSource == .frameHighlight)
        #expect(alone.maximumDensitySource == .densestRegion)
        #expect(alone.maximumDensityBaseLinear == nil)

        let rollBase = film.unexposed
        let analysis = film.analysis(of: scene, rollBase: rollBase)
        let statistics = try #require(analysis.densityStatistics)
        #expect(statistics.filmBaseSource == .frameHighlight)
        #expect(statistics.maximumDensitySource == .neutralHighlight)
        #expect(statistics.maximumDensityBaseLinear == rollBase)

        let roll = RollDensityReference(filmBaseLinear: rollBase, contributingFrameCount: 2, sourceFlatFieldRevision: nil)
        let profile = DensityDevelopmentProfile(analysis: analysis, rollReference: roll)
        #expect(profile.filmBaseOrigin == .roll)
        let cast = film.grayCast(profile)
        #expect(cast.mean < 1.5)
        #expect(cast.maximum < 2.5)
    }

    @Test("Large coloured areas alone do not move a neutral white point")
    func colouredScenesKeepDensestWhite() throws {
        let film = SimulatedFilm()
        for scene in [SimulatedScene(foliage: true), SimulatedScene(blueSky: true)] {
            let analysis = film.analysis(of: scene)
            let statistics = try #require(analysis.densityStatistics)
            #expect(statistics.filmBaseSource == .filmBorder)
            #expect(statistics.maximumDensitySource == .densestRegion)
            #expect(film.grayCast(DensityDevelopmentProfile(analysis: analysis)).mean < 1.5)
        }
    }

    @Test("Roll base needs agreeing borders measured under the same flat field")
    func rollReferenceAgreement() throws {
        let revision = UUID()
        func frame(_ base: RGBValue, source: DensityFilmBaseSource?, revision: UUID?) -> FilmAnalysis {
            Self.analysis(
                statistics: DensityStatistics(
                    filmBaseLinear: base,
                    maximumDensityLinear: RGBValue(red: 0.02, green: 0.01, blue: 0.006),
                    apertureSampleCount: 1_000,
                    filmBaseSampleCount: source == .filmBorder ? 500 : 0,
                    filmBaseSource: source
                ),
                revision: revision
            )
        }
        let base = RGBValue(red: 0.80, green: 0.52, blue: 0.33)
        let brighter = RGBValue(red: 1.04, green: 0.68, blue: 0.43)

        // Two sessions that disagree by 30% (auto exposure) share nothing.
        #expect(RollDensityReference.make(
            from: [frame(base, source: .filmBorder, revision: nil), frame(brighter, source: .filmBorder, revision: nil)],
            flatFieldRevision: nil
        ) == nil)

        // A single outlier is outvoted; frame estimates, legacy statistics and
        // other flat-field states never contribute.
        let reference = try #require(RollDensityReference.make(
            from: [
                frame(base, source: .filmBorder, revision: revision),
                frame(RGBValue(red: 0.81, green: 0.53, blue: 0.33), source: .filmBorder, revision: revision),
                frame(brighter, source: .filmBorder, revision: revision),
                frame(brighter, source: .frameHighlight, revision: revision),
                frame(brighter, source: nil, revision: revision),
                frame(brighter, source: .filmBorder, revision: nil)
            ],
            flatFieldRevision: revision
        ))
        #expect(reference.contributingFrameCount == 2)
        #expect(reference.sourceFlatFieldRevision == revision)
        #expect(abs(reference.filmBaseLinear.red - 0.805) < 0.000_1)
        #expect(RollDensityReference.make(from: [frame(base, source: .frameHighlight, revision: nil)], flatFieldRevision: nil) == nil)
        // One bordered frame is never enough: its border is not cross-checked.
        #expect(RollDensityReference.make(from: [frame(base, source: .filmBorder, revision: nil)], flatFieldRevision: nil) == nil)
    }

    @Test("A grossly disagreeing own border uses the roll base")
    func grossOwnBorderUsesRollBase() throws {
        let rollBase = RGBValue(red: 0.36, green: 0.15, blue: 0.045)
        let badBase = RGBValue(red: 0.92, green: 0.91, blue: 0.90)
        func frame(_ base: RGBValue) -> FilmAnalysis {
            Self.analysis(
                statistics: DensityStatistics(
                    filmBaseLinear: base,
                    maximumDensityLinear: RGBValue(red: 0.02, green: 0.01, blue: 0.006),
                    apertureSampleCount: 1_000,
                    filmBaseSampleCount: 500,
                    filmBaseSource: .filmBorder
                ),
                revision: nil
            )
        }
        let reference = try #require(RollDensityReference(
            filmBaseLinear: rollBase, contributingFrameCount: 3, sourceFlatFieldRevision: nil
        ))
        let good = DensityDevelopmentProfile(analysis: frame(rollBase), rollReference: reference)
        #expect(good.filmBaseOrigin == .filmBorder)
        let bad = DensityDevelopmentProfile(analysis: frame(badBase), rollReference: reference)
        #expect(bad.filmBaseOrigin == .roll)
        #expect(bad.baseLinear == rollBase)
    }

    @Test("Roll base never combines legacy and extended RAW analyses")
    func rollReferenceDecodeRevisionAgreement() throws {
        func frame(_ revision: RawDecodeRevision) -> FilmAnalysis {
            var analysis = FilmAnalysis.fallback
            analysis.rawDecodeRevision = revision
            analysis.densityStatistics = DensityStatistics(
                filmBaseLinear: RGBValue(red: 0.8, green: 0.52, blue: 0.33),
                maximumDensityLinear: RGBValue(red: 0.02, green: 0.01, blue: 0.006),
                apertureSampleCount: 1_000, filmBaseSampleCount: 500,
                filmBaseSource: .filmBorder, rawDecodeRevision: revision
            )
            return analysis
        }
        #expect(RollDensityReference.make(
            from: [frame(.legacy), frame(.extendedHighlights)], flatFieldRevision: nil, decoder: .coreImage
        ) == nil)
        let reference = try #require(RollDensityReference.make(
            from: [frame(.extendedHighlights), frame(.extendedHighlights)], flatFieldRevision: nil
        ))
        #expect(reference.rawDecodeRevision == .extendedHighlights)
        var oldStats = frame(.legacy).densityStatistics!
        oldStats.filmBaseSource = .frameHighlight
        oldStats.apertureHighlightLinear = RGBValue(red: 0.4, green: 0.26, blue: 0.16)
        #expect(!reference.applies(to: oldStats, flatFieldRevision: nil, decoder: .coreImage))
        // The Windows decoder never changed: there both are one.
        #expect(reference.applies(to: oldStats, flatFieldRevision: nil, decoder: .portable))
        #if os(Windows)
        #expect(RawDecodeEngine.platform == .portable)
        #else
        #expect(RawDecodeEngine.platform == .coreImage)
        #endif
        var borderless = frame(.legacy)
        borderless.densityStatistics?.filmBaseSource = .frameHighlight
        borderless.densityStatistics?.apertureHighlightLinear = RGBValue(red: 0.4, green: 0.26, blue: 0.16)
        func origin(_ decoder: RawDecodeEngine) -> DensityFilmBaseOrigin {
            DensityDevelopmentProfile(analysis: borderless, rollReference: reference, decoder: decoder).filmBaseOrigin
        }
        #expect(origin(.portable) != origin(.coreImage))
        #expect(DensityDevelopmentProfile(analysis: borderless, rollReference: reference).filmBaseOrigin == origin(.platform))
    }

    @Test("Roll base is shared only within one scan session")
    func rollReferenceScanSession() throws {
        let session = DensityScanSession(camera: "Nikon Z 7", exposureTimeSeconds: 1.0 / 60, apertureFNumber: 8, isoSpeed: 64)
        let slower = DensityScanSession(camera: "Nikon Z 7", exposureTimeSeconds: 1.0 / 30, apertureFNumber: 8, isoSpeed: 64)
        func frame(_ source: DensityFilmBaseSource, _ session: DensityScanSession?) -> FilmAnalysis {
            Self.analysis(
                statistics: DensityStatistics(
                    filmBaseLinear: RGBValue(red: 0.80, green: 0.52, blue: 0.33),
                    maximumDensityLinear: RGBValue(red: 0.02, green: 0.01, blue: 0.006),
                    apertureSampleCount: 1_000,
                    filmBaseSampleCount: source == .filmBorder ? 500 : 0,
                    filmBaseSource: source,
                    apertureHighlightLinear: RGBValue(red: 0.3, green: 0.18, blue: 0.11),
                    scanSession: session
                ),
                revision: nil
            )
        }
        let frames = [frame(.filmBorder, session), frame(.filmBorder, session), frame(.filmBorder, slower)]
        let reference = try #require(RollDensityReference.make(from: frames, flatFieldRevision: nil, scanSession: session))
        #expect(reference.contributingFrameCount == 2)
        #expect(reference.scanSession == session)
        // The slower exposure has a single bordered frame: nothing to share.
        #expect(RollDensityReference.make(from: frames, flatFieldRevision: nil, scanSession: slower) == nil)
        #expect(RollDensityReference.make(from: frames, flatFieldRevision: nil) == nil)

        #expect(reference.applies(to: frame(.frameHighlight, session).densityStatistics!, flatFieldRevision: nil))
        #expect(!reference.applies(to: frame(.frameHighlight, slower).densityStatistics!, flatFieldRevision: nil))
        #expect(!reference.applies(to: frame(.frameHighlight, nil).densityStatistics!, flatFieldRevision: nil))
        // Sessions without any identifying metadata are no session.
        #expect(DensityScanSession(camera: "  ").identifying == nil)
    }

    @Test("Base priority: manual sample, own border, roll base, frame estimate")
    func baseOriginPriority() {
        let roll = RollDensityReference(
            filmBaseLinear: RGBValue(red: 0.80, green: 0.52, blue: 0.33),
            contributingFrameCount: 3,
            sourceFlatFieldRevision: nil
        )
        func frame(source: DensityFilmBaseSource, highlight: RGBValue) -> FilmAnalysis {
            Self.analysis(
                statistics: DensityStatistics(
                    filmBaseLinear: RGBValue(red: 0.30, green: 0.18, blue: 0.11),
                    maximumDensityLinear: RGBValue(red: 0.02, green: 0.01, blue: 0.006),
                    apertureSampleCount: 1_000,
                    filmBaseSampleCount: source == .filmBorder ? 500 : 0,
                    filmBaseSource: source,
                    apertureHighlightLinear: highlight
                ),
                revision: nil
            )
        }
        let dim = RGBValue(red: 0.30, green: 0.18, blue: 0.11)
        let borderless = frame(source: .frameHighlight, highlight: dim)

        let shared = DensityDevelopmentProfile(analysis: borderless, rollReference: roll)
        #expect(shared.filmBaseOrigin == .roll)
        #expect(shared.baseLinear == roll.filmBaseLinear)

        let own = DensityDevelopmentProfile(analysis: frame(source: .filmBorder, highlight: dim), rollReference: roll)
        #expect(own.filmBaseOrigin == .filmBorder)
        #expect(abs(own.baseLinear.red - 0.30) < 0.000_1)

        let manual = DensityDevelopmentProfile(
            analysis: borderless,
            calibration: DensityCalibration(
                filmBase: DensityReference(linearRGB: RGBValue(red: 0.7, green: 0.5, blue: 0.3))
            ),
            rollReference: roll
        )
        #expect(manual.filmBaseOrigin == .manual)
        #expect(abs(manual.baseLinear.red - 0.7) < 0.000_1)

        // A frame scanned brighter than the roll (its picture outshines the
        // roll base) cannot use it.
        let brighter = frame(source: .frameHighlight, highlight: RGBValue(red: 1.0, green: 0.6, blue: 0.4))
        #expect(!roll.applies(to: brighter.densityStatistics!, flatFieldRevision: nil))
        #expect(DensityDevelopmentProfile(analysis: brighter, rollReference: roll).filmBaseOrigin == .frameHighlight)
        // A roll base from another flat-field state is ignored.
        #expect(DensityDevelopmentProfile(
            analysis: borderless,
            sourceFlatFieldRevision: UUID(),
            rollReference: roll
        ).filmBaseOrigin == .frameHighlight)
    }

    @Test("Statistics written before border verification decode and render unchanged")
    func legacyStatisticsDecode() throws {
        let json = """
        {
          "filmBaseLinear": { "red": 0.8, "green": 0.5, "blue": 0.3 },
          "maximumDensityLinear": { "red": 0.02, "green": 0.01, "blue": 0.006 },
          "apertureSampleCount": 1000,
          "filmBaseSampleCount": 240
        }
        """
        let legacy = try JSONDecoder().decode(DensityStatistics.self, from: Data(json.utf8))
        #expect(legacy.filmBaseSource == nil)
        #expect(legacy.apertureHighlightLinear == nil)
        #expect(legacy.maximumDensitySource == nil)
        #expect(legacy.hasOwnFilmBorder)

        let analysis = Self.analysis(statistics: legacy, revision: nil)
        let roll = RollDensityReference(
            filmBaseLinear: RGBValue(red: 0.9, green: 0.6, blue: 0.4),
            contributingFrameCount: 2,
            sourceFlatFieldRevision: nil
        )
        let profile = DensityDevelopmentProfile(analysis: analysis, rollReference: roll)
        #expect(profile.filmBaseOrigin == .filmBorder)
        #expect(abs(profile.baseLinear.red - 0.8) < 0.000_1)
        #expect(RollDensityReference.make(from: [analysis], flatFieldRevision: nil) == nil)

        let encoded = try JSONEncoder().encode(
            DensityStatistics(
                filmBaseLinear: RGBValue(red: 0.8, green: 0.5, blue: 0.3),
                maximumDensityLinear: RGBValue(red: 0.02, green: 0.01, blue: 0.006),
                apertureSampleCount: 1_000,
                filmBaseSampleCount: 0,
                filmBaseSource: .frameHighlight,
                apertureHighlightLinear: RGBValue(red: 0.7, green: 0.4, blue: 0.2),
                maximumDensitySource: .neutralHighlight
            )
        )
        let roundTrip = try JSONDecoder().decode(DensityStatistics.self, from: encoded)
        #expect(roundTrip.filmBaseSource == .frameHighlight)
        #expect(roundTrip.maximumDensitySource == .neutralHighlight)
        #expect(!roundTrip.hasOwnFilmBorder)
    }

    @Test("Illuminated holes inside a loose aperture do not veto the border")
    func holesInsideApertureKeepBorder() throws {
        let width = 64
        let height = 48
        let aperture = NormalizedRect(x: 0.15, y: 0.15, width: 0.70, height: 0.70)
        var pixels = [Float](repeating: 1, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let u = (Double(x) + 0.5) / Double(width)
                let v = (Double(y) + 0.5) / Double(height)
                let inside = u >= aperture.x && u <= aperture.maxX && v >= aperture.y && v <= aperture.maxY
                // A smooth picture well below the clear base.
                let picture: [Float] = [Float(0.05 + 0.2 * u), Float(0.02 + 0.1 * v), 0.012]
                let rgb: [Float] = inside ? picture : [0.82, 0.53, 0.34]
                let offset = (y * width + x) * 4
                pixels[offset] = rgb[0]
                pixels[offset + 1] = rgb[1]
                pixels[offset + 2] = rgb[2]
            }
        }
        // A row of neutral, clipped sprocket holes that the loose aperture
        // includes along its top edge (the analyzer's inset rows end at 38).
        let holeRow = 37
        for x in stride(from: 12, to: 52, by: 2) {
            let offset = (holeRow * width + x) * 4
            pixels[offset] = 1
            pixels[offset + 1] = 1
            pixels[offset + 2] = 1
        }
        let statistics = try #require(
            LinearDensityAnalyzer.analyze(rgba: pixels, width: width, height: height, aperture: aperture)
        )
        #expect(statistics.filmBaseSource == .filmBorder)
        #expect(abs(statistics.filmBaseLinear.red - 0.82) < 0.001)
        let highlight = try #require(statistics.apertureHighlightLinear)
        #expect(highlight.red < 0.5)
    }

    @Test("A near-full-frame fallback aperture never yields a film border")
    func fallbackApertureSkipsBorderSearch() throws {
        let pixels = Self.frameRaster(width: 64, height: 48, aperture: Self.looseAperture) { u, v, inside in
            // A flat, dark backdrop around a slightly brighter picture: it
            // passes every border test except being clear film.
            inside ? [Float(0.05 + 0.02 * u), Float(0.03 + 0.01 * v), 0.02] : [0.06, 0.04, 0.025]
        }
        let searched = try #require(
            LinearDensityAnalyzer.analyze(rgba: pixels, width: 64, height: 48, aperture: Self.looseAperture)
        )
        #expect(searched.filmBaseSource == .filmBorder)
        let fallback = try #require(
            LinearDensityAnalyzer.analyze(
                rgba: pixels,
                width: 64,
                height: 48,
                aperture: Self.looseAperture,
                searchesFilmBorder: false
            )
        )
        #expect(fallback.filmBaseSource == .frameHighlight)
        #expect(fallback.filmBaseSampleCount == 0)
    }

    @Test("Only border sides that agree with the brightest one are pooled")
    func dimFlatSidesAreNotPooled() throws {
        let aperture = NormalizedRect(x: 0.40, y: 0.15, width: 0.20, height: 0.70)
        let base: [Float] = [0.82, 0.53, 0.34]
        let pixels = Self.frameRaster(width: 64, height: 48, aperture: aperture) { u, v, inside in
            if inside { return [Float(0.05 + 0.04 * v), 0.04, 0.02] }
            // Top and bottom: clear rebate. Left and right: a flat, dim holder
            // shadow that the picture does not outshine.
            return v < 0.15 || v > 0.85 ? base : [0.085, 0.05, 0.03]
        }
        let statistics = try #require(
            LinearDensityAnalyzer.analyze(rgba: pixels, width: 64, height: 48, aperture: aperture)
        )
        #expect(statistics.filmBaseSource == .filmBorder)
        #expect(abs(statistics.filmBaseLinear.red - 0.82) < 0.001)
        #expect(abs(statistics.filmBaseLinear.blue - 0.34) < 0.001)
        // Only the two rebate bands (about 2 × 6 rows) were pooled.
        #expect(statistics.filmBaseSampleCount < 64 * 14)
    }

    @Test("Holder pixels and coloured holes do not hide a real border")
    func holderAndColouredHolesKeepBorder() throws {
        // White balance set on the orange mask: the base looks neutral and
        // the light shining through sprocket holes looks blue.
        let base: [Float] = [0.62, 0.60, 0.61]
        let pixels = Self.frameRaster(width: 64, height: 48, aperture: Self.looseAperture) { u, v, inside in
            if inside {
                // About 1.5% of the picture is blue holes; the rest is film.
                let hole = v > 0.80 && Int(u * 64) % 4 == 0 && u > 0.2 && u < 0.8
                return hole ? [0.73, 1.10, 1.75] : [Float(0.08 + 0.2 * u), Float(0.06 + 0.15 * v), 0.05]
            }
            // Four fifths of every side is the black holder.
            return Int(u * 64) % 5 == 0 || Int(v * 48) % 5 == 0 ? base : [0.012, 0.009, 0.007]
        }
        let statistics = try #require(
            LinearDensityAnalyzer.analyze(rgba: pixels, width: 64, height: 48, aperture: Self.looseAperture)
        )
        #expect(statistics.filmBaseSource == .filmBorder)
        #expect(abs(statistics.filmBaseLinear.red - 0.62) < 0.001)
        #expect(abs(statistics.filmBaseLinear.green - 0.60) < 0.001)
    }

    @Test("The CPU reference renders with the roll base like the GPU path")
    func negativeDeveloperUsesRollBase() throws {
        let rollBase = RGBValue(red: 0.80, green: 0.52, blue: 0.33)
        let roll = RollDensityReference(filmBaseLinear: rollBase, contributingFrameCount: 3, sourceFlatFieldRevision: nil)
        let borderless = Self.analysis(
            statistics: DensityStatistics(
                filmBaseLinear: RGBValue(red: 0.30, green: 0.18, blue: 0.11),
                maximumDensityLinear: RGBValue(red: 0.02, green: 0.012, blue: 0.008),
                apertureSampleCount: 1_000,
                filmBaseSampleCount: 0,
                filmBaseSource: .frameHighlight,
                apertureHighlightLinear: RGBValue(red: 0.30, green: 0.18, blue: 0.11)
            ),
            revision: nil
        )
        let image = try RGBA8Image(width: 2, height: 1, pixels: [180, 120, 90, 255, 60, 40, 30, 255])
        func develop(_ settings: NegativeDevelopmentSettings) throws -> RGBA8Image {
            try NegativeDeveloper.develop(image, analysis: borderless, settings: settings)
        }
        let viaRoll = try develop(NegativeDevelopmentSettings(
            preserveSprockets: false,
            conversionMethod: .densityV1,
            rollDensityReference: roll
        ))
        let viaManual = try develop(NegativeDevelopmentSettings(
            preserveSprockets: false,
            conversionMethod: .densityV1,
            densityCalibration: DensityCalibration(filmBase: DensityReference(linearRGB: rollBase))
        ))
        let alone = try develop(NegativeDevelopmentSettings(preserveSprockets: false, conversionMethod: .densityV1))
        #expect(viaRoll == viaManual)
        #expect(viaRoll != alone)

        let settings = NegativeDevelopmentSettings(conversionMethod: .densityV1, rollDensityReference: roll)
        let decoded = try JSONDecoder().decode(
            NegativeDevelopmentSettings.self,
            from: JSONEncoder().encode(settings)
        )
        #expect(decoded.rollDensityReference == roll)
        let legacy = try JSONDecoder().decode(NegativeDevelopmentSettings.self, from: Data("{}".utf8))
        #expect(legacy.rollDensityReference == nil)
    }

    // MARK: Helpers

    private static let looseAperture = NormalizedRect(x: 0.15, y: 0.15, width: 0.70, height: 0.70)

    /// Bottom-first linear RGBA raster; `color(u, v, inside)` gets pixel-centre
    /// coordinates and whether they fall inside `aperture`.
    private static func frameRaster(
        width: Int,
        height: Int,
        aperture: NormalizedRect,
        color: (Double, Double, Bool) -> [Float]
    ) -> [Float] {
        var pixels = [Float](repeating: 1, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let u = (Double(x) + 0.5) / Double(width)
                let v = (Double(y) + 0.5) / Double(height)
                let inside = u >= aperture.x && u <= aperture.maxX && v >= aperture.y && v <= aperture.maxY
                let rgb = color(u, v, inside)
                let offset = (y * width + x) * 4
                pixels[offset] = rgb[0]
                pixels[offset + 1] = rgb[1]
                pixels[offset + 2] = rgb[2]
            }
        }
        return pixels
    }

    private func expectSameMaximum(_ statistics: DensityStatistics, _ densest: DensityDevelopmentProfile) {
        #expect(abs(statistics.maximumDensityLinear.red / densest.denseLinear.red - 1) < 0.02)
        #expect(abs(statistics.maximumDensityLinear.green / densest.denseLinear.green - 1) < 0.02)
        #expect(abs(statistics.maximumDensityLinear.blue / densest.denseLinear.blue - 1) < 0.02)
    }

    private static func analysis(statistics: DensityStatistics, revision: UUID?) -> FilmAnalysis {
        FilmAnalysis(
            aperture: NormalizedRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8),
            low: RGBValue(red: 0.2, green: 0.2, blue: 0.2),
            high: RGBValue(red: 0.8, green: 0.8, blue: 0.8),
            channelGamma: RGBValue(red: 1, green: 1, blue: 1),
            filmBase: .fallback,
            confidence: 1,
            apertureSampleCount: 1_000,
            filmBaseSampleCount: statistics.filmBaseSampleCount,
            densityStatistics: statistics,
            sourceFlatFieldRevision: revision
        )
    }

    private func expectBase(_ value: RGBValue, near truth: RGBValue, tolerance: Double) {
        #expect(abs(value.red / truth.red - 1) < tolerance)
        #expect(abs(value.green / truth.green - 1) < tolerance)
        #expect(abs(value.blue / truth.blue - 1) < tolerance)
    }
}

// MARK: - Simulation

private extension RGBValue {
    init(_ red: Double, _ green: Double, _ blue: Double) {
        self.init(red: red, green: green, blue: blue)
    }

    static func * (lhs: RGBValue, rhs: Double) -> RGBValue {
        RGBValue(lhs.red * rhs, lhs.green * rhs, lhs.blue * rhs)
    }
}

private struct SimulatedScene {
    enum Ramp {
        case sky, darkSky, skin, overcastFace
    }

    var border = true
    var warmSky = false
    var skyBoost = 1.0
    var landscape = false
    var foliage = false
    var blueSky = false
    /// Chart-free scenes: one smoothly shaded coloured surface and, except for
    /// the overcast face, a small white cloud as the densest region.
    var ramp: Ramp?

    /// Scene-linear RGB at (u, v) inside the picture, v pointing up.
    func color(u: Double, v: Double) -> RGBValue {
        if let ramp {
            let cloud = hypot(u - 0.7, (v - 0.75) * 0.75) < 0.07
            func mix(_ low: RGBValue, _ high: RGBValue, _ t: Double) -> RGBValue {
                RGBValue(
                    low.red + (high.red - low.red) * t,
                    low.green + (high.green - low.green) * t,
                    low.blue + (high.blue - low.blue) * t
                )
            }
            switch ramp {
            case .sky: return cloud ? RGBValue(0.92, 0.92, 0.92) : mix(RGBValue(0.10, 0.15, 0.30), RGBValue(0.45, 0.62, 0.95), v)
            case .darkSky: return cloud ? RGBValue(0.92, 0.92, 0.92) : mix(RGBValue(0.02, 0.03, 0.07), RGBValue(0.45, 0.62, 0.95), v)
            case .skin: return cloud ? RGBValue(0.92, 0.92, 0.92) : RGBValue(0.80, 0.55, 0.42) * pow(u, 2.2)
            case .overcastFace: return v > 0.6 ? RGBValue(0.90, 0.90, 0.90) : RGBValue(0.72, 0.50, 0.38) * pow(max(0.02, u), 1.8)
            }
        }
        if warmSky, v > 0.76 { return RGBValue(1.45, 0.95, 0.48) * skyBoost }
        if u > 0.15, u < 0.85, v > 0.10, v < 0.70 {
            let cu = (u - 0.15) / 0.70 * 6
            let cv = (0.70 - v) / 0.60 * 4
            let column = min(5, Int(cu))
            let row = min(3, Int(cv))
            let fu = cu - Double(column)
            let fv = cv - Double(row)
            if fu > 0.12, fu < 0.88, fv > 0.12, fv < 0.88 { return ColorChecker.referenceLinear[row * 6 + column] }
            return RGBValue(0.03, 0.03, 0.03)
        }
        if landscape { return v > 0.5 ? RGBValue(0.30, 0.42, 0.62) : RGBValue(0.05, 0.09, 0.03) }
        if foliage {
            return (Int(u * 23) + Int(v * 17)) % 3 == 0 ? RGBValue(0.16, 0.30, 0.07) : RGBValue(0.06, 0.13, 0.03)
        }
        if blueSky { return RGBValue(0.32, 0.48, 0.78) }
        return RGBValue(0.18, 0.18, 0.18)
    }
}

private extension SimulatedFilm {
    /// Bottom-first for the legacy frame analyzer overload.
    func raster(_ scene: SimulatedScene, width: Int, height: Int) -> [RGBValue] {
        let frame = NormalizedRect(x: 0.08, y: 0.10, width: 0.84, height: 0.80)
        let rebate = unexposed
        var pixels: [RGBValue] = []
        pixels.reserveCapacity(width * height)
        for row in 0..<height {
            let y = (Double(row) + 0.5) / Double(height)
            for column in 0..<width {
                let x = (Double(column) + 0.5) / Double(width)
                guard scene.border else {
                    pixels.append(scan(scene.color(u: x, v: y)))
                    continue
                }
                let u = (x - frame.x) / frame.width
                let v = (y - frame.y) / frame.height
                pixels.append(u < 0 || u > 1 || v < 0 || v > 1 ? rebate : scan(scene.color(u: u, v: v)))
            }
        }
        return pixels
    }

    /// The same two passes ImagePipeline.analyzeNegative runs: 8-bit frame
    /// detection on 128×96 and Float32 density statistics on 256×192.
    func analysis(of scene: SimulatedScene, rollBase: RGBValue? = nil) -> FilmAnalysis {
        let bytes = raster(scene, width: 128, height: 96).flatMap { pixel -> [UInt8] in
            [pixel.red, pixel.green, pixel.blue].map { UInt8(min(255, max(0, ($0 * 255).rounded()))) } + [255]
        }
        var analysis = FilmFrameAnalyzer.analyze(rgba8: bytes, width: 128, height: 96)
        analysis.densityStatistics = LinearDensityAnalyzer.analyze(
            rgba: floats(scene),
            width: 256,
            height: 192,
            aperture: analysis.aperture,
            rowOrder: .bottomToTop,
            searchesFilmBorder: analysis.hasDetectedAperture,
            externalFilmBase: rollBase
        )
        return analysis
    }

    private func floats(_ scene: SimulatedScene) -> [Float] {
        raster(scene, width: 256, height: 192).flatMap { [Float($0.red), Float($0.green), Float($0.blue), 1] }
    }

    /// The pre-0.17 Dmax: the plain densest 1% of the picture, for comparison.
    func densestRegionProfile(for scene: SimulatedScene, analysis: FilmAnalysis) -> DensityDevelopmentProfile {
        let statistics = analysis.densityStatistics!
        let base = statistics.filmBaseLinear
        let aperture = analysis.aperture
        let pixels = raster(scene, width: 256, height: 192)
        var samples: [RGBValue] = []
        for row in 0..<192 {
            for column in 0..<256 {
                let x = Double(column) / 256
                let y = Double(row) / 192
                guard x > aperture.x + 0.02, x < aperture.maxX - 0.02,
                      y > aperture.y + 0.02, y < aperture.maxY - 0.02 else { continue }
                samples.append(pixels[row * 256 + column])
            }
        }
        let ranked = samples.sorted {
            $0.red / base.red + $0.green / base.green + $0.blue / base.blue
                < $1.red / base.red + $1.green / base.green + $1.blue / base.blue
        }.prefix(max(8, samples.count / 100))
        func median(_ values: [Double]) -> Double { values.sorted()[values.count / 2] }
        var naive = analysis
        naive.densityStatistics = DensityStatistics(
            filmBaseLinear: base,
            maximumDensityLinear: RGBValue(
                red: median(ranked.map(\.red)),
                green: median(ranked.map(\.green)),
                blue: median(ranked.map(\.blue))
            ),
            apertureSampleCount: statistics.apertureSampleCount,
            filmBaseSampleCount: statistics.filmBaseSampleCount,
            filmBaseSource: statistics.filmBaseSource
        )
        return DensityDevelopmentProfile(analysis: naive)
    }

    /// CIE C*ab of the six gray patches after development with JNL's default
    /// paper grade, each scaled to its true luminance (what exposure and
    /// contrast can fix), so only the colour cast remains.
    func grayCast(_ profile: DensityDevelopmentProfile) -> (mean: Double, maximum: Double) {
        let casts = (18..<24).map { index -> Double in
            let truth = ColorChecker.referenceLinear[index]
            let signal = scan(truth)
            let density = profile.normalizedDensity(forLinearRGB: signal)
            return ChartDevelopment.grayChroma(ChartDevelopment.paper(density), index: index)
        }
        return (casts.reduce(0, +) / Double(casts.count), casts.max() ?? 0)
    }
}
