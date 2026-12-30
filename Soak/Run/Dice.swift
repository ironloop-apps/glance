/// SplitMix64: the same numbers from the same seed on every machine.
struct Dice: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// 0 ..< n
    mutating func roll(_ n: Int) -> Int { n <= 1 ? 0 : Int(next() % UInt64(n)) }
    mutating func chance(_ percent: Int) -> Bool { roll(100) < percent }

    static func mix(_ a: UInt64, _ b: UInt64) -> UInt64 {
        var d = Dice(seed: a ^ (b &* 0xD6E8_FEB8_6659_FD93))
        return d.next()
    }
}
