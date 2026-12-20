import Foundation
import Dispatch

// Bounded by the synchronous concurrentPerform call. Each row is owned by
// one worker, and the backing array cannot escape until all workers join.
private struct Rows<Element>: @unchecked Sendable {
    let base: UnsafeMutablePointer<Element>
}

func parallelRows<T: Sendable>(_ w: Int, _ h: Int, _ pixel: @Sendable (Int,Int) -> T) throws -> [T] {
    try Task.checkCancellation()

    return try Array(unsafeUninitializedCapacity: w*h) { buffer, count in
        let rows = Rows(base: buffer.baseAddress!)
        DispatchQueue.concurrentPerform(iterations: h) { y in
            for x in 0..<w { (rows.base + (y*w+x)).initialize(to: pixel(x,y)) }
        }
        count = w*h
        try Task.checkCancellation()
    }
}

@inline(__always)
func bilinear(_ x: Double, _ y: Double, _ read: (Int,Int) -> RGB) -> RGB {
    let i = Int(floor(x)), j = Int(floor(y))
    let a = Float(((x-Double(i))*256).rounded())/256
    let b = Float(((y-Double(j))*256).rounded())/256
    var top = read(i,j)
    if a > 0 { top += (read(i+1,j)-top)*a }
    if b == 0 { return top }
    var bottom = read(i,j+1)
    if a > 0 { bottom += (read(i+1,j+1)-bottom)*a }
    return top + (bottom-top)*b
}
