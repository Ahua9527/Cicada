import Foundation

/// 每块屏幕独立的竖轴。只有横向位移能带动玻璃，按住、停住或刚进入屏幕都不会持续开缝。
struct GlassSlats {
    private(set) var angles: [Float] = []
    private var springs: [SIMD2<Float>] = [] // 扭转量、角速度
    private var previousX: Float?
    private(set) var moving = false
    private(set) var hasGap = false

    mutating func begin(at x: Float) {
        previousX = x
    }

    mutating func step(width: Float, pointerX: Float?, dt: Float, reduceMotion: Bool) {
        let count = min(256, max(8, Int((width / 32).rounded())))
        if count != angles.count {
            angles = .init(repeating: 0, count: count)
            springs = .init(repeating: .zero, count: count)
        }
        if let pointerX, let last = previousX, pointerX != last {
            // 对两次采样之间扫过的片逐片施力。快速划过时限制波的长度，避免整屏一起翻开。
            let x = pointerX * Float(count)
            let travel = max(-6, min(6, (pointerX - last) * Float(count)))
            let start = x - travel
            for i in angles.indices {
                let center = Float(i) + 0.5
                let distance = max(0, min(start, x) - center, center - max(start, x))
                guard distance < 3.5 else { continue }
                let impulse = 14 * max(-1.5, min(1.5, travel)) * exp(-0.57 * distance * distance)
                springs[i].y = max(-24, min(24, springs[i].y + impulse))
            }
        }
        previousX = pointerX
        // 解析积分阻尼扭簧，接近限位时逐渐减速。减少动态时加大阻尼，仍保留可查看的缝隙。
        let step = min(max(dt, 0), reduceMotion ? 0.035 : 0.075)
        let frequency: Float = reduceMotion ? 4 : 5.5
        let damping: Float = reduceMotion ? 14 : 6.3
        let decay = exp(-damping * step)
        let sine = sin(frequency * step) / frequency
        let cosine = cos(frequency * step)
        let limit: Float = reduceMotion ? 0.85 : 1.13
        moving = false
        hasGap = false
        for i in angles.indices {
            let a = springs[i].x
            let v = springs[i].y
            let next = decay * (a * cosine + (v + damping * a) * sine)
            let velocity = decay * (v * cosine - (damping * v + (frequency * frequency + damping * damping) * a) * sine)
            if abs(next) < 0.0008 && abs(velocity) < 0.016 {
                angles[i] = 0
                springs[i] = .zero
            } else {
                springs[i] = SIMD2(next, velocity)
                angles[i] = limit * tanh(next / limit)
                if abs(angles[i]) > 0.20 { hasGap = true }
                moving = true
            }
        }
    }
}
