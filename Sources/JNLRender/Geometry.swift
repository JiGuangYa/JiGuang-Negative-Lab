import Foundation
import JNLCore

public struct RenderSize: Equatable, Sendable {
    public let width, height: Int
    public init(width: Int, height: Int) { self.width = width; self.height = height }
}

public struct RenderRect: Equatable, Sendable {
    public let x, y, width, height: Double
    public var minX: Double { x }
    public var minY: Double { y }
    public var maxX: Double { x+width }
    public var maxY: Double { y+height }
    public var isEmpty: Bool { !(width > 0 && height > 0 && maxX.isFinite && maxY.isFinite) }
    public static let unit = RenderRect(x: 0,y: 0,width: 1,height: 1)

    public init(x: Double,y: Double,width: Double,height: Double) {
        self.x = x; self.y = y; self.width = width; self.height = height
    }
    init(x: Int,y: Int,width: Int,height: Int) {
        self.init(x: Double(x),y: Double(y),width: Double(width),height: Double(height))
    }

    var integral: Self {
        Self(x: floor(x), y: floor(y), width: ceil(maxX)-floor(x), height: ceil(maxY)-floor(y))
    }
    func intersection(_ other: Self) -> Self {
        let l = max(x,other.x), b = max(y,other.y)
        return Self(x: l,y: b,width: min(maxX,other.maxX)-l,height: min(maxY,other.maxY)-b)
    }

    func scaled(_ sx: Double, _ sy: Double) -> Self {
        Self(x: x*sx,y: y*sy,width: width*sx,height: height*sy)
    }

    /// The viewport includes a quarter-screen pan margin on each side.
    public var detailWindow: Self {
        Self(x: x-width/4,y: y-height/4,width: 1.5*width,height: 1.5*height).intersection(.unit)
    }

    public func limitedLongEdge(_ target: Double, size: RenderSize) -> Double {
        let longest = Double(max(size.width,size.height))
        if longest <= 0 { return 0 }
        let cap = min(longest,target)
        let w = Double(size.width)*width*cap/longest, h = Double(size.height)*height*cap/longest
        let budget = 4096.0*4096
        if (w+4)*(h+4) <= budget { return cap }
        let sum = 2*(w+h)
        return floor(cap*(budget-16)/(sqrt(sum*sum+w*h*(budget-16))+sum))
    }
}
