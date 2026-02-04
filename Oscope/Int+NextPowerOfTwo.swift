import Foundation

extension Int {
    /// Next power-of-two >= self. Returns 1 for self <= 1.
    var nextPowerOfTwo: Int {
        if self <= 1 { return 1 }
        var v = self - 1
        v |= v >> 1
        v |= v >> 2
        v |= v >> 4
        v |= v >> 8
        v |= v >> 16
        if Int.bitWidth == 64 { v |= v >> 32 }
        return v + 1
    }
}
