import Foundation
import AVFoundation

/// 离线预合成敲击与碎玻璃音效引擎：启动时一次性生成 PCM 缓冲，挥拳命中瞬间零延迟播放
final class SoundEngine {
    static let shared = SoundEngine()

    private let engine = AVAudioEngine()
    private let playerNodes: [AVAudioPlayerNode]
    private var nextNodeIndex = 0
    private let format: AVAudioFormat

    private var lightGlassBuffer: AVAudioPCMBuffer?
    private var heavyGlassBuffer: AVAudioPCMBuffer?
    private var engineReady = false

    private init() {
        let sampleRate: Double = 44100
        self.format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1)!
        // 3 个轮转节点，支持连续快速敲击声音自然叠加不互相截断
        self.playerNodes = (0..<3).map { _ in AVAudioPlayerNode() }

        for node in playerNodes {
            engine.attach(node)
            engine.connect(node, to: engine.mainMixerNode, format: format)
        }

        // 在后台线程提前合成音效 PCM，避免阻塞应用启动
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            self.lightGlassBuffer = self.synthesizeKnock(withGlass: true, heavy: false)
            self.heavyGlassBuffer = self.synthesizeKnock(withGlass: true, heavy: true)
        }
    }

    /// 提前预热音频管线（在浮层弹出前调用，彻底避免命中瞬间首次初始化 CoreAudio 卡顿）
    func warmUp() {
        guard !engineReady else { return }
        do {
            engine.prepare()
            try engine.start()
            engineReady = true
        } catch {
            engineReady = false
        }
    }

    /// 播放敲击音效
    func playKnock(heavy: Bool, volume: Double) {
        guard volume > 0 else { return }
        if !engineReady { warmUp() }
        guard engineReady else { return }

        guard let buffer = heavy ? heavyGlassBuffer : lightGlassBuffer else { return }
        let node = playerNodes[nextNodeIndex]
        nextNodeIndex = (nextNodeIndex + 1) % playerNodes.count

        node.volume = Float(min(1.0, max(0.0, volume)))
        node.scheduleBuffer(buffer, at: nil, options: .interrupts, completionHandler: nil)
        if !node.isPlaying {
            node.play()
        }
    }

    /// 离线合成：低频咚 + 指节哒 + 碎玻璃咔嚓 + 高频碎渣叮铃
    private func synthesizeKnock(withGlass: Bool, heavy: Bool) -> AVAudioPCMBuffer? {
        let sr = format.sampleRate
        let totalDur: Double = heavy ? 0.55 : 0.38
        let frameCount = AVAudioFrameCount(sr * totalDur)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount) else { return nil }
        buffer.frameLength = frameCount
        guard let samples = buffer.floatChannelData?[0] else { return nil }

        let n = Int(frameCount)
        for i in 0..<n { samples[i] = 0 }

        // 1. 低频正弦扫频"咚"
        addThump(samples, count: n, sr: sr, start: 0, fromHz: 190, toHz: 55, dur: 0.24, gain: 0.85)
        if heavy {
            addThump(samples, count: n, sr: sr, start: 0, fromHz: 95, toHz: 32, dur: 0.42, gain: 0.78)
        }

        // 2. 指节敲玻璃的短促带通"哒"
        addFilteredNoise(samples, count: n, sr: sr, start: 0, dur: 0.05, kind: .bandpass, freq: 1700, q: 0.9, gain: 0.72)

        if withGlass {
            // 3. 裂开的宽带高通"咔嚓"
            addFilteredNoise(samples, count: n, sr: sr, start: 0.004, dur: heavy ? 0.16 : 0.10, kind: .highpass, freq: 3000, q: 0.9, gain: heavy ? 0.42 : 0.28)
            addFilteredNoise(samples, count: n, sr: sr, start: 0.010, dur: 0.03, kind: .bandpass, freq: 5200, q: 3.0, gain: 0.32)
            // 4. 碎渣高频"叮铃"泛音
            let tinkleCount = heavy ? 6 : 3
            for _ in 0..<tinkleCount {
                let at = Double.random(in: 0.01...0.16)
                let freq = Double.random(in: 3200...7800)
                let dur = Double.random(in: 0.05...0.16)
                let g = 0.05 * Double.random(in: 0.3...1.0)
                addSinePing(samples, count: n, sr: sr, start: at, freq: freq, dur: dur, gain: g)
            }
        }

        // 柔和限幅防止削波失真
        for i in 0..<n {
            samples[i] = Float(tanh(Double(samples[i])))
        }
        return buffer
    }

    private func addThump(_ out: UnsafeMutablePointer<Float>, count: Int, sr: Double, start: Double, fromHz: Double, toHz: Double, dur: Double, gain: Double) {
        let s0 = Int(start * sr)
        let len = Int(dur * sr)
        var phase = 0.0
        for i in 0..<len {
            let idx = s0 + i
            if idx >= count { break }
            let t = Double(i) / sr
            let frac = min(1.0, t / (dur * 0.7))
            let freq = fromHz * pow(toHz / fromHz, frac)
            phase += 2.0 * Double.pi * freq / sr
            let env: Double
            if t < 0.004 {
                env = t / 0.004
            } else {
                env = pow(0.0001, (t - 0.004) / max(0.001, dur - 0.004))
            }
            out[idx] += Float(sin(phase) * env * gain)
        }
    }

    private func addSinePing(_ out: UnsafeMutablePointer<Float>, count: Int, sr: Double, start: Double, freq: Double, dur: Double, gain: Double) {
        let s0 = Int(start * sr)
        let len = Int(dur * sr)
        let omega = 2.0 * Double.pi * freq / sr
        for i in 0..<len {
            let idx = s0 + i
            if idx >= count { break }
            let t = Double(i) / sr
            let env = t < 0.002 ? (t / 0.002) : pow(0.0001, (t - 0.002) / max(0.001, dur - 0.002))
            out[idx] += Float(sin(omega * Double(i)) * env * gain)
        }
    }

    private enum FilterKind { case bandpass, highpass }

    /// 简单双二阶（Biquad）滤波器合成噪声脉冲
    private func addFilteredNoise(_ out: UnsafeMutablePointer<Float>, count: Int, sr: Double, start: Double, dur: Double, kind: FilterKind, freq: Double, q: Double, gain: Double) {
        let s0 = Int(start * sr)
        let len = Int(dur * sr)
        let w0 = 2.0 * Double.pi * freq / sr
        let alpha = sin(w0) / (2.0 * q)
        let cosW0 = cos(w0)

        let b0: Double, b1: Double, b2: Double
        switch kind {
        case .bandpass:
            b0 = alpha; b1 = 0; b2 = -alpha
        case .highpass:
            b0 = (1 + cosW0) / 2; b1 = -(1 + cosW0); b2 = (1 + cosW0) / 2
        }
        let a0 = 1 + alpha
        let a1 = -2 * cosW0
        let a2 = 1 - alpha

        let nb0 = b0 / a0, nb1 = b1 / a0, nb2 = b2 / a0
        let na1 = a1 / a0, na2 = a2 / a0

        var x1 = 0.0, x2 = 0.0, y1 = 0.0, y2 = 0.0
        for i in 0..<len {
            let idx = s0 + i
            if idx >= count { break }
            let decay = pow(1.0 - Double(i) / Double(len), 3.0)
            let x0 = Double.random(in: -1.0...1.0) * decay
            let y0 = nb0 * x0 + nb1 * x1 + nb2 * x2 - na1 * y1 - na2 * y2
            x2 = x1; x1 = x0; y2 = y1; y1 = y0
            out[idx] += Float(y0 * gain)
        }
    }
}
