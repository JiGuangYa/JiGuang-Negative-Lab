import Foundation
import JNLCore

/// The crop and the chart both use displayed coordinates, from the top left.
/// A location belongs to the current tool, never to a saved adjustment.
package enum CanvasHandle: Hashable, Sendable {
    case move
    case resize(CropHandle)
    case perspective(Int)
    case chart(Int)
    case mask
    case radius
    case gradient(Int)

    package static let steps = 400
    package static let corners: [CropHandle] = [.topLeft, .topRight, .bottomRight, .bottomLeft]
    package static let patches = [1, 6, 24, 19]
    package static let grips: [CropHandle] = [.left, .right, .top, .bottom] + corners

    package var title: String {
        switch self {
        case .move: L10n.catalogueTitle("windows.canvas.crop", fallback: "裁剪框与网格")
        case .resize(let handle): Self.name(handle)
        case .perspective(let i):
            L10n.catalogueTitle("windows.canvas.perspective", fallback: "四角裁剪") + " · " + Self.name(Self.corners[i])
        case .chart(let i):
            L10n.catalogueTitle("windows.canvas.chart", fallback: "色卡角点") + " · " + String(Self.patches[i])
        case .mask: L10n.catalogueTitle("windows.canvas.mask", fallback: "移动蒙版")
        case .radius: L10n.catalogueTitle("windows.canvas.radius", fallback: "调整半径")
        case .gradient(0): L10n.catalogueTitle("canvas.gradientStart", fallback: "渐变起点")
        case .gradient(1): L10n.catalogueTitle("canvas.gradientMiddle", fallback: "渐变中点")
        case .gradient: L10n.catalogueTitle("canvas.gradientEnd", fallback: "渐变终点")
        }
    }

    private static func name(_ handle: CropHandle) -> String {
        switch handle {
        case .left: L10n.catalogueTitle("windows.inspector.frame.left", fallback: "左边")
        case .right: L10n.catalogueTitle("windows.inspector.frame.right", fallback: "右边")
        case .top: L10n.catalogueTitle("windows.inspector.frame.top", fallback: "上边")
        case .bottom: L10n.catalogueTitle("windows.inspector.frame.bottom", fallback: "下边")
        case .topLeft: L10n.catalogueTitle("canvas.topLeft", fallback: "左上角")
        case .topRight: L10n.catalogueTitle("canvas.topRight", fallback: "右上角")
        case .bottomLeft: L10n.catalogueTitle("canvas.bottomLeft", fallback: "左下角")
        case .bottomRight: L10n.catalogueTitle("canvas.bottomRight", fallback: "右下角")
        }
    }

    package func value(at point: NormalizedPoint) -> String {
        func percent(_ n: Double) -> String {
            let number = (n * 10_000).rounded() / 100
            return (number == number.rounded() ? String(Int(number)) : String(number)) + "%"
        }
        switch self {
        case .resize(.left), .resize(.right): return percent(point.x)
        case .resize(.top), .resize(.bottom): return percent(point.y)
        default: return "X " + percent(point.x) + ", Y " + percent(point.y)
        }
    }
}

package extension LibraryStore {
    /// Reuse the same geometry as dragging. Only a finished perspective crop
    /// or calibration commits its draft corners to the photo.
    func nudgeCanvas(_ handle: CanvasHandle, dx: Int, dy: Int) {
        let scale = Double(CanvasHandle.steps)
        func moved(_ p: NormalizedPoint) -> NormalizedPoint {
            NormalizedPoint(x: p.x + Double(dx) / scale, y: p.y + Double(dy) / scale).clamped()
        }
        if case .chart(let i) = handle {
            guard spatialEditingMode == .colorChecker, !isCalibratingColorChecker, !inspectorEditingDisabled,
                  colorCheckerCorners.indices.contains(i) else { return }
            colorCheckerCorners[i] = moved(colorCheckerCorners[i])
            return
        }
        if spatialEditingMode == .radialMask {
            guard let part = selectedPart, !inspectorEditingDisabled, previewShowsSelectedPhoto else { return }
            let mapper = previewCoordinateMapper
            func shifted(_ p: NormalizedPoint) -> NormalizedPoint {
                mapper.sourcePoint(forDisplayPoint: moved(mapper.displayPoint(forSourcePoint: p)))
            }
            switch handle {
            case .mask where part.kind == .radial:
                setLocalMaskCenter(shifted(part.shape.center))
            case .radius where part.kind == .radial:
                let radii = mapper.displayRadii(forSourceRadii: .init(x: part.shape.radiusX, y: part.shape.radiusY), at: part.shape.center)
                setLocalMaskRadii(mapper.sourceRadii(forDisplayRadii: moved(radii), at: part.shape.center))
            case .gradient(let i) where part.kind == .linear:
                editMaskPart {
                    if i != 2 { $0.shape.center = shifted(part.shape.center) }
                    if i != 0 { $0.end = shifted(part.end) }
                }
            default: break
            }
            return
        }
        guard spatialEditingMode == .crop, !framingEditingDisabled, canEditCrop else { return }
        if let corners = perspectiveCorners {
            guard case .perspective(let i) = handle, corners.indices.contains(i) else { return }
            perspectiveCorners?[i] = moved(corners[i])
        } else if case .resize(let grip) = handle {
            let drag = cropDrag(.handle(grip), from: CGPoint(x: 0, y: 0))
            dragCrop(drag, to: CGPoint(x: Double(dx), y: Double(dy)), canvas: CGSize(width: scale, height: scale))
        } else if handle == .move {
            setCrop(currentCrop.moved(dx: Double(dx) / scale, dy: Double(dy) / scale))
        }
    }
}
