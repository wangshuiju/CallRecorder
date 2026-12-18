import Foundation

/// 把本人（麦克风）和对方两路声音合成一路，两只耳朵都能听到双方。
///
/// 1. 各自自动调音量：只在这一方说话时跟踪音量。音量正常就保持原样，太小才放大（最多 15 dB），太大才压低。
///    对方说话时不跟踪麦克风：外放时麦克风里是对方的回声，不能拿回声当本人的音量。
///    对方说话时还要暂时收回给麦克风的放大：否则两人抢话时会盖住对方，外放回声也会变大。
/// 2. 相加后限幅：提前 5 毫秒看到峰值，平滑压低音量，不削波，所以双方同时大声说话也不破音。
///
/// 在写盘线程里逐块处理（每块 5 毫秒），不占实时线程；输出比输入晚一块。
final class VoiceMixer {
    static let block = 240                      // 48kHz 下 5 毫秒
    private static let ceiling: Float = 0.84    // -1.5 dB，给 AAC 编码过冲留余量

    /// 一方的音量跟踪
    private struct Leveler {
        // 这个范围内算音量正常，不调。下限不能再高：实测把正常的麦克风声音也放大到 -26 dB，
        // 对方那一路的转写命中率会从 92% 降到 88%
        static let low: Float = -36, high: Float = -16
        static let maxBoost: Float = 15, maxCut: Float = -9   // dB
        var power: Float = 0          // 约 50 毫秒平滑的功率
        var floor: Float = -60        // 底噪（dB）：向下快、向上慢
        var level: Float?             // 说话音量（dB）
        var gainDb: Float = 0
        var active = false

        /// 返回这一块结束时的增益（线性）
        mutating func update(meanSquare: Float, mayAdapt: Bool) -> Float {
            power += (meanSquare - power) * 0.1
            let db = 10 * log10(max(power, 1e-10))
            floor = db < floor ? max(-80, db) : min(floor + 0.01, -45)     // 上升 2 dB/秒
            active = db > max(-58, floor + 9)
            if active, mayAdapt {
                // 偏向较响的部分，免得被字间停顿拉低
                level = level.map { $0 + (db - $0) * (db > $0 ? 0.02 : 0.002) } ?? db
            }
            if let l = level {
                let want = l < Self.low ? min(Self.maxBoost, Self.low - l) : l > Self.high ? max(Self.maxCut, Self.high - l) : 0
                gainDb += min(0.06, max(-0.15, want - gainDb))             // 每秒最多升 12 dB、降 30 dB
            }
            return pow(10, gainDb / 20)
        }
    }

    private var mic = Leveler(), remote = Leveler()
    private var duckDb: Float = 0           // 对方说话时从麦克风放大里收回多少（≥0）
    private var remoteHold = 0              // 对方停下后再等这么多块才放开，跨过字间停顿
    private static let maxDuck: Float = 12, holdBlocks = 60   // 12 dB，0.3 秒
    private var micGain: Float = 1, remoteGain: Float = 1
    private var input = [Float](repeating: 0, count: VoiceMixer.block * 2)
    private var filled = 0
    private var mixed = [Float](repeating: 0, count: VoiceMixer.block)   // 已混好、等下一块峰值的一块
    private var next = [Float](repeating: 0, count: VoiceMixer.block)
    private var mixedLimit: Float = 1       // mixed 这一块允许的最大增益
    private var limit: Float = 1            // 限幅器当前增益

    /// 交错立体声（左本人、右对方）→ 交错立体声（两个声道都是双方）。
    /// out 至少要能放 n + block 帧；返回写入的帧数。
    func process(_ src: UnsafePointer<Float>, frames n: Int, into out: UnsafeMutablePointer<Float>) -> Int {
        var written = 0
        for i in 0..<n {
            input[filled * 2] = src[i * 2]
            input[filled * 2 + 1] = src[i * 2 + 1]
            filled += 1
            if filled == Self.block {
                filled = 0
                emit(out + written * 2)
                written += Self.block
            }
        }
        return written
    }

    /// 收尾：把还没输出的声音推出来。out 至少要能放 2 * block 帧。
    func finish(into out: UnsafeMutablePointer<Float>) -> Int {
        let zeros = [Float](repeating: 0, count: Self.block * 4)
        return process(zeros, frames: Self.block * 2 - filled, into: out)
    }

    private func emit(_ out: UnsafeMutablePointer<Float>) {
        let n = Self.block
        var sm: Float = 0, sr: Float = 0
        for i in 0..<n { sm += input[i * 2] * input[i * 2]; sr += input[i * 2 + 1] * input[i * 2 + 1] }
        let gr = remote.update(meanSquare: sr / Float(n), mayAdapt: true)
        let level = mic.update(meanSquare: sm / Float(n), mayAdapt: !remote.active)
        remoteHold = remote.active ? Self.holdBlocks : max(0, remoteHold - 1)
        let duckWant = remoteHold > 0 ? min(Self.maxDuck, max(0, mic.gainDb)) : 0
        duckDb += min(0.5, max(-0.25, duckWant - duckDb))                  // 每秒最多收 100 dB、放 50 dB
        let gm = level * pow(10, -duckDb / 20)
        let dm = (gm - micGain) / Float(n), dr = (gr - remoteGain) / Float(n)
        var peak: Float = 0
        for i in 0..<n {
            let k = Float(i + 1)
            let v = input[i * 2] * (micGain + dm * k) + input[i * 2 + 1] * (remoteGain + dr * k)
            next[i] = v
            peak = max(peak, abs(v))
        }
        micGain = gm; remoteGain = gr
        // 这一块结束时的增益同时满足本块和下一块，开头的增益上一轮已满足本块，所以整块都不会超限
        let nextLimit = peak > Self.ceiling ? Self.ceiling / peak : 1
        let end = min(mixedLimit, nextLimit, limit + 0.02)                 // 约 0.25 秒恢复
        let step = (end - limit) / Float(n)
        for i in 0..<n {
            let v = mixed[i] * (limit + step * Float(i + 1))
            out[i * 2] = v
            out[i * 2 + 1] = v
        }
        limit = end
        mixedLimit = nextLimit
        swap(&mixed, &next)
    }
}
