import JNLCore
import JNLStudio
import SwiftUI

private func text(_ key: String, _ fallback: String, _ arguments: CVarArg...) -> String {
    String(format: L10n.catalogueTitle(key, fallback: fallback), arguments: arguments)
}

private extension ToneZone {
    /// The grey a zone stands for.
    static func gray(_ zone: Int) -> Color {
        let y = luminance(lightness: Double(zone) * 10)
        return Color(.sRGBLinear, white: y)
    }

    static func title(_ zone: Int) -> String {
        let fallback = [
            "纯黑", "近黑，没有细节", "暗部刚现纹理", "有层次的暗部", "深灰", "中灰",
            "亮肤色", "有层次的亮部", "亮部最后的纹理", "近白", "相纸白",
        ]
        return text("windows.zone.\(zone)", fallback[zone])
    }
}

private extension DensityReading {
    var densityText: [String] { density.map { [$0.red, $0.green, $0.blue].map(Self.label(density:)) } ?? [] }
    var colorText: [String] { [red, green, blue].map(String.init) }

    var spoken: String {
        var parts = [text("densitometer.zone", "分区 %@", ToneZone.names[zone]), "L* \(Int(lightness.rounded()))",
                     "RGB " + colorText.joined(separator: " ")]
        if density != nil { parts.append(text("densitometer.density", "密度") + " " + densityText.joined(separator: " ")) }
        return parts.joined(separator: " · ")
    }
}

/// Readings under the histogram: the zones of the whole picture, the spot
/// under the pointer and the spots kept on the photo.
// jnl-feature: inspector.densitometer
struct DensitometerPanel: View {
    @Environment(LibraryStore.self) private var store

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            DensitometerZones()
            Divider()
            readings
            footer
        }
        .padding(10)
        .background(AppTheme.subtleFill, in: .rect(cornerRadius: 10, style: .continuous))
    }

    private var readings: some View {
        Grid(alignment: .trailing, horizontalSpacing: 6, verticalSpacing: 5) {
            GridRow {
                Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                Text(text("densitometer.zones", "分区"))
                Text("L*")
                Text("RGB").gridCellColumns(3)
                Text(text("densitometer.density", "密度")).gridCellColumns(3)
                    .help(text("densitometer.densityHelp", "高出片基的密度，依次为红、绿、蓝滤镜"))
            }
            .font(.system(size: 9.5))
            .foregroundStyle(AppTheme.tertiaryLabel)

            row(store.densitometerReading) {
                Image(systemName: "scope").font(.system(size: 10.5)).foregroundStyle(AppTheme.secondaryLabel)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(store.densitometerReading?.spoken ?? text("densitometer.hint", "指向画面读数，点按留下取样点"))

            ForEach(store.densitometerSpots) { spot in
                row(spot.reading) { SpotNumber(number: spot.number) }
                    .contextMenu { removeButton(spot.id) }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(spot.number) · " + (spot.reading?.spoken ?? "—"))
                    .accessibilityAction(named: text("densitometer.remove", "移除取样点")) { store.removeDensitometerSpot(spot.id) }
            }
        }
        .font(.system(size: 10.5))
        .monospacedDigit()
        .frame(maxWidth: .infinity)
    }

    private func removeButton(_ id: UUID) -> some View {
        Button(text("densitometer.remove", "移除取样点"), role: .destructive) { store.removeDensitometerSpot(id) }
    }

    private func row(_ reading: DensityReading?, @ViewBuilder marker: () -> some View) -> some View {
        GridRow {
            marker().frame(width: 16)
            Text(reading.map { ToneZone.names[$0.zone] } ?? "—").fontWeight(.semibold).frame(minWidth: 24, alignment: .trailing)
            Text(reading.map { String(Int($0.lightness.rounded())) } ?? "—")
                .foregroundStyle(AppTheme.secondaryLabel).frame(minWidth: 20, alignment: .trailing)
            ForEach(0..<3, id: \.self) { channel in
                Text(reading?.colorText[channel] ?? "—").frame(minWidth: 21, alignment: .trailing)
            }
            ForEach(0..<3, id: \.self) { channel in
                let values = reading?.densityText ?? []
                Text(values.isEmpty ? "—" : values[channel])
                    .foregroundStyle([Color.red, .green, .blue][channel].mix(with: .primary, by: 0.45))
                    .frame(minWidth: 25, alignment: .trailing)
            }
        }
    }

    @ViewBuilder
    private var footer: some View {
        let spots = store.densitometerSpots
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                if let range = store.densitometerRange {
                    Text(range.density.map {
                        text("densitometer.range", "取样点相差 %@ 区 · 密度 %@", String(range.zones), DensityReading.label(density: $0))
                    } ?? text("densitometer.rangeZones", "取样点相差 %@ 区", String(range.zones)))
                    .foregroundStyle(AppTheme.secondaryLabel)
                    .monospacedDigit()
                } else if spots.isEmpty {
                    Text(text("densitometer.hint", "指向画面读数，点按留下取样点"))
                }
                if let base = store.densitometerBase {
                    Text(base.origin == .frameHighlight
                        ? text("densitometer.noBase", "没有测到片基，密度以画面最透亮处为零")
                        : text("densitometer.base", "密度以片基为零"))
                }
            }
            Spacer(minLength: 0)
            // jnl-feature: inspector.densitometer.clear
            if !spots.isEmpty {
                Button(text("densitometer.clear", "清除")) { store.clearDensitometerSpots() }
                    .buttonStyle(.glass)
                    .textControlSize(.small)
                    .help(text("windows.inspector.densitometer.clear", "移除全部取样点"))
            }
        }
        .font(.system(size: 10))
        .foregroundStyle(AppTheme.tertiaryLabel)
    }
}

/// Eleven greys with the share of the picture that falls on each. A click
/// tints that zone in the picture.
// jnl-feature: inspector.densitometer.zones
private struct DensitometerZones: View {
    @Environment(LibraryStore.self) private var store

    var body: some View {
        let shares = store.densitometer.zones
        let largest = max(shares.max() ?? 0, 0.01)
        let pointed = store.densitometerReading?.zone
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(0..<ToneZone.count, id: \.self) { zone in
                let share = shares.indices.contains(zone) ? shares[zone] : 0
                let isShown = store.densitometer.zone == zone
                Button { store.highlightDensitometerZone(zone) } label: {
                    VStack(spacing: 3) {
                        UnevenRoundedRectangle(topLeadingRadius: 2, topTrailingRadius: 2)
                            .fill(isShown ? AnyShapeStyle(tint) : AnyShapeStyle(.secondary))
                            .frame(height: share > 0 ? max(1, 26 * share / largest) : 0)
                            .frame(height: 26, alignment: .bottom)
                        RoundedRectangle(cornerRadius: 3)
                            .fill(ToneZone.gray(zone))
                            .strokeBorder(isShown ? AnyShapeStyle(tint) : AnyShapeStyle(.separator), lineWidth: isShown ? 2 : 0.5)
                            .frame(height: 18)
                        Text(ToneZone.names[zone])
                            .font(.system(size: 8.5, weight: pointed == zone ? .bold : .regular))
                            .foregroundStyle(pointed == zone ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                            .fixedSize()
                            .frame(maxWidth: .infinity)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .help(help(zone, share))
                .accessibilityLabel(help(zone, share))
                .accessibilityAddTraits(isShown ? .isSelected : [])
            }
        }
    }

    private var tint: Color {
        Color(red: Double(ToneZone.tint[0]) / 255, green: Double(ToneZone.tint[1]) / 255, blue: Double(ToneZone.tint[2]) / 255)
    }

    private func help(_ zone: Int, _ share: Double) -> String {
        text("densitometer.zone", "分区 %@", ToneZone.names[zone]) + " · " + ToneZone.title(zone) + " · "
            + ClippingSummary.percentage(share)
    }
}

private struct SpotNumber: View {
    let number: Int

    var body: some View {
        Text(String(number))
            .font(.system(size: 9.5, weight: .bold, design: .rounded))
            .foregroundStyle(.white)
            .frame(width: 16, height: 16)
            .background(AppTheme.accent, in: .circle)
    }
}

/// The areas of the chosen zone, over the photo.
struct DensitometerTint: View {
    @Environment(LibraryStore.self) private var store
    @State private var tint: CGImage?

    var body: some View {
        ZStack {
            if let tint, store.densitometerOverlayID != nil {
                Image(decorative: tint, scale: 1).resizable().interpolation(.none)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: store.densitometerOverlayID) {
            guard let layer = await store.densitometerOverlay(), let pixels = layer.storage as? [UInt8] else { return }
            guard !Task.isCancelled else { return }
            tint = CGImage.overlay(pixels, width: layer.width, height: layer.height)
        }
    }
}

/// The kept spots and the reading beside the pointer. Laid out in the frame of
/// the unzoomed photo, so the marks keep their size on screen.
struct DensitometerOverlay: View {
    @Environment(LibraryStore.self) private var store
    let viewport: PreviewViewport
    /// What can be seen, in the coordinates of this view.
    let stage: CGRect
    @GestureState private var held: Held?

    /// The spot stays where it was picked up under the pointer.
    private struct Held { let id: UUID; let offset: CGSize }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
            ForEach(store.densitometerSpots) { spot in
                let place = position(spot.point)
                if (0...1).contains(spot.point.x), (0...1).contains(spot.point.y), stage.contains(place) {
                    mark(spot, at: place)
                }
            }
            if let pointer = store.densitometer.pointer, held == nil, let reading = store.densitometerReading {
                readout(reading, at: position(pointer))
            }
        }
        .coordinateSpace(.named("densitometer"))
    }

    private func position(_ point: NormalizedPoint) -> CGPoint {
        let size = viewport.fittedSize
        return CGPoint(
            x: (point.x - 0.5) * size.width * viewport.zoomScale + size.width / 2 + viewport.panOffset.width,
            y: (point.y - 0.5) * size.height * viewport.zoomScale + size.height / 2 + viewport.panOffset.height
        )
    }

    // jnl-feature: preview.densitometer.spot
    private func mark(_ spot: DensitometerSpot, at place: CGPoint) -> some View {
        let left = place.x + 70 > stage.maxX
        return ZStack {
            Circle().stroke(.black.opacity(0.7), lineWidth: 3.5).frame(width: 15, height: 15)
            Circle().stroke(.white, lineWidth: 1.5).frame(width: 15, height: 15)
            Circle().fill(.white).frame(width: 2.5, height: 2.5)
            HStack(spacing: 4) {
                Text(String(spot.number)).fontWeight(.bold)
                if let zone = spot.reading?.zone { Text(ToneZone.names[zone]) }
            }
            .font(.system(size: 10, weight: .medium, design: .rounded))
            .foregroundStyle(.white)
            .padding(.horizontal, 5)
            .frame(height: 16)
            .background(.black.opacity(0.62), in: .capsule)
            .fixedSize()
            .frame(width: 60, alignment: left ? .trailing : .leading)
            .offset(x: left ? -42 : 42)
        }
        .frame(width: 28, height: 28)
        .contentShape(.circle)
        .pointerStyle(.grabIdle)
        .onTapGesture(count: 2) { store.removeDensitometerSpot(spot.id) }
        .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .named("densitometer"))
            .updating($held) { value, held, _ in
                held = held ?? Held(id: spot.id, offset: CGSize(
                    width: place.x - value.startLocation.x, height: place.y - value.startLocation.y
                ))
            }
            .onChanged { value in
                let offset = held?.offset ?? CGSize(width: place.x - value.startLocation.x, height: place.y - value.startLocation.y)
                let point = viewport.photoPoint(CGPoint(x: value.location.x + offset.width, y: value.location.y + offset.height))
                store.moveDensitometerSpot(spot.id, to: NormalizedPoint(
                    x: Double(point.x / max(1, viewport.fittedSize.width)), y: Double(point.y / max(1, viewport.fittedSize.height))
                ))
            })
        .contextMenu {
            Button(text("densitometer.remove", "移除取样点"), role: .destructive) { store.removeDensitometerSpot(spot.id) }
        }
        .help(text("densitometer.spotHelp", "拖动移动，双击移除"))
        .position(place)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(spot.number) · " + (spot.reading?.spoken ?? "—"))
        .accessibilityAction(named: text("densitometer.remove", "移除取样点")) { store.removeDensitometerSpot(spot.id) }
    }

    /// Beside the pointer, and on its other side near the edge of the stage.
    private func readout(_ reading: DensityReading, at place: CGPoint) -> some View {
        let size = CGSize(width: 104, height: 22)
        let left = place.x + 16 + size.width > stage.maxX
        let above = place.y + 14 + size.height > stage.maxY
        return HStack(spacing: 7) {
            Text(ToneZone.names[reading.zone]).fontWeight(.bold)
            if let density = reading.meanDensity {
                Text("D " + DensityReading.label(density: density))
            } else {
                Text("L* \(Int(reading.lightness.rounded()))")
            }
        }
        .font(.system(size: 11, weight: .medium, design: .rounded))
        .monospacedDigit()
        .foregroundStyle(.white)
        .padding(.horizontal, 9)
        .frame(height: size.height)
        .background(.black.opacity(0.66), in: .capsule)
        .fixedSize()
        .frame(width: size.width, alignment: left ? .trailing : .leading)
        .position(
            x: place.x + (left ? -1 : 1) * (16 + size.width / 2),
            y: place.y + (above ? -1 : 1) * (14 + size.height / 2)
        )
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
