/// Reverses the filter named in `row`'s first byte, in place, against `previous` (zeros above the first
/// row). `filterBytes` is the distance to the byte on the left. False for an undefined filter.
func unfilter(_ row: inout [UInt8], previous: [UInt8], filterBytes: Int) -> Bool {
    precondition(row.count == previous.count && !row.isEmpty && filterBytes > 0)
    let type = row[0]
    row.withUnsafeMutableBufferPointer { row in
        previous.withUnsafeBufferPointer { previous in
            switch type {
            case 1: unfilterSub(row, filterBytes)
            case 2: unfilterUp(row, previous)
            case 3: unfilterAverage(row, previous, filterBytes)
            case 4: unfilterPaeth(row, previous, filterBytes)
            default: break
            }
        }
    }
    return type <= 4
}

// Every index below is under `row.count`, which `unfilter` holds equal to `previous.count`.

private func unfilterSub(_ row: UnsafeMutableBufferPointer<UInt8>, _ filterBytes: Int) {
    var i = 1 + filterBytes
    while i < row.count {
        row[i] &+= row[i - filterBytes]
        i &+= 1
    }
}

private func unfilterUp(_ row: UnsafeMutableBufferPointer<UInt8>, _ previous: UnsafeBufferPointer<UInt8>) {
    var i = 1
    while i < row.count {
        row[i] &+= previous[i]
        i &+= 1
    }
}

private func unfilterAverage(
    _ row: UnsafeMutableBufferPointer<UInt8>,
    _ previous: UnsafeBufferPointer<UInt8>,
    _ filterBytes: Int
) {
    let firstLeft = min(1 + filterBytes, row.count)
    var i = 1
    while i < firstLeft {
        row[i] &+= previous[i] >> 1
        i &+= 1
    }
    while i < row.count {
        row[i] &+= UInt8(truncatingIfNeeded: (UInt16(row[i - filterBytes]) &+ UInt16(previous[i])) >> 1)
        i &+= 1
    }
}

private func unfilterPaeth(
    _ row: UnsafeMutableBufferPointer<UInt8>,
    _ previous: UnsafeBufferPointer<UInt8>,
    _ filterBytes: Int
) {
    let firstLeft = min(1 + filterBytes, row.count)
    var i = 1
    // With nothing on the left, the predictor is the byte above.
    while i < firstLeft {
        row[i] &+= previous[i]
        i &+= 1
    }
    while i < row.count {
        row[i] &+= paeth(row[i - filterBytes], previous[i], previous[i - filterBytes])
        i &+= 1
    }
}

@inline(__always)
private func paeth(_ left: UInt8, _ above: UInt8, _ aboveLeft: UInt8) -> UInt8 {
    // The distances from left + above - aboveLeft to each, without forming it.
    let fromAbove = Int32(above) &- Int32(aboveLeft)
    let fromLeft = Int32(left) &- Int32(aboveLeft)
    let toLeft = abs(fromAbove)
    let toAbove = abs(fromLeft)
    let toAboveLeft = abs(fromAbove &+ fromLeft)
    if toLeft <= toAbove && toLeft <= toAboveLeft { return left }
    return toAbove <= toAboveLeft ? above : aboveLeft
}
