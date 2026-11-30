import Foundation
import AppKit
import SwiftUI
import ImageIO
import simd

/// 精灵图与自定义图片解码缓存（避免每次弹窗重复解码 3840x3200 大图）
final class ImageAssetCache {
    static let shared = ImageAssetCache()
    private var cache: [URL: [CGImage]] = [:]
    private var delays: [URL: [Double]] = [:]
    private let lock = NSLock()

    /// 预热解码（可在应用启动时后台调用）
    func preload(url: URL) {
        DispatchQueue.global(qos: .userInitiated).async {
            _ = self.loadFrames(url: url)
        }
    }

    /// 读取图像帧数组（支持 WebP / PNG / JPG / GIF 动图）
    func loadFrames(url: URL) -> (frames: [CGImage], delays: [Double]) {
        lock.lock()
        if let f = cache[url], let d = delays[url] {
            lock.unlock()
            return (f, d)
        }
        lock.unlock()

        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return ([], [])
        }
        let count = CGImageSourceGetCount(src)
        var imgs: [CGImage] = []
        var durs: [Double] = []
        imgs.reserveCapacity(count)
        durs.reserveCapacity(count)

        let opts: [CFString: Any] = [kCGImageSourceShouldCacheImmediately: true]
        for i in 0..<count {
            if let cg = CGImageSourceCreateImageAtIndex(src, i, opts as CFDictionary) {
                imgs.append(cg)
                var dt = 0.08
                if let props = CGImageSourceCopyPropertiesAtIndex(src, i, nil) as? [CFString: Any],
                   let gif = props[kCGImagePropertyGIFDictionary] as? [CFString: Any] {
                    let raw = (gif[kCGImagePropertyGIFUnclampedDelayTime] as? Double)
                        ?? (gif[kCGImagePropertyGIFDelayTime] as? Double) ?? 0.08
                    dt = max(0.02, raw)
                }
                durs.append(dt)
            }
        }

        lock.lock()
        cache[url] = imgs
        delays[url] = durs
        lock.unlock()
        return (imgs, durs)
    }
}

/// 提醒卡片视图状态
@MainActor
final class BubbleViewModel: ObservableObject {
    @Published var isVisible = false
    @Published var clockText = ""
    @Published var title = ""
    @Published var message = ""
    @Published var snoozeMin = 5
    @Published var autoCloseSec = 60
    @Published var secondsLeft = 60
    @Published var progress: Double = 1.0
    @Published var shakeX: CGFloat = 0
    @Published var shakeY: CGFloat = 0
    @Published var shakeAngle: Double = 0

    var onDone: (() -> Void)?
    var onSnooze: (() -> Void)?
}

/// SwiftUI 原生提醒卡片（贴在碎玻璃上方）
struct ReminderBubbleView: View {
    @ObservedObject var vm: BubbleViewModel
    @State private var pulse = false

    private let accent = Color(red: 1.0, green: 0.48, blue: 0.18)
    private let paper = Color(red: 0.992, green: 0.988, blue: 0.98)
    private let ink = Color(red: 0.106, green: 0.125, blue: 0.20)
    private let muted = Color(red: 0.478, green: 0.498, blue: 0.576)

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                Circle()
                    .fill(accent)
                    .frame(width: 7, height: 7)
                    .overlay(
                        Circle()
                            .stroke(accent.opacity(pulse ? 0 : 0.6), lineWidth: pulse ? 6 : 1)
                            .scaleEffect(pulse ? 2.2 : 1.0)
                    )
                    .onAppear {
                        withAnimation(.easeOut(duration: 1.4).repeatForever(autoreverses: false)) {
                            pulse = true
                        }
                    }
                Text(vm.clockText)
                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                    .foregroundColor(ink)
                Text("到点提醒")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(muted)
            }

            Text(vm.title)
                .font(.system(size: 34, weight: .heavy))
                .foregroundColor(ink)
                .padding(.top, 8)
                .lineLimit(2)

            if !vm.message.isEmpty {
                Text(vm.message)
                    .font(.system(size: 15.5, weight: .regular))
                    .foregroundColor(Color(red: 0.29, green: 0.31, blue: 0.39))
                    .lineSpacing(4)
                    .padding(.top, 8)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                Button(action: { vm.onDone?() }) {
                    Text("搞定")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(accent)
                        .cornerRadius(12)
                        .shadow(color: accent.opacity(0.45), radius: 8, x: 0, y: 4)
                }
                .buttonStyle(.plain)

                Button(action: { vm.onSnooze?() }) {
                    Text("\(vm.snoozeMin) 分钟后再敲")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(Color(red: 0.255, green: 0.275, blue: 0.357))
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(Color(red: 0.945, green: 0.937, blue: 0.922))
                        .cornerRadius(12)
                }
                .buttonStyle(.plain)
            }
            .padding(.top, 18)

            if vm.autoCloseSec > 0 {
                HStack {
                    Text("\(vm.secondsLeft) 秒后自动收起")
                        .font(.system(size: 12))
                        .foregroundColor(Color(red: 0.63, green: 0.64, blue: 0.70))
                    Spacer()
                    HStack(spacing: 4) {
                        Text("Esc")
                            .font(.system(size: 11, weight: .medium))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color(red: 0.945, green: 0.937, blue: 0.922))
                            .cornerRadius(4)
                        Text("关闭")
                            .font(.system(size: 12))
                    }
                    .foregroundColor(Color(red: 0.63, green: 0.64, blue: 0.70))
                }
                .padding(.top, 12)
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 20)
        .padding(.bottom, 18)
        .frame(minWidth: 320, maxWidth: 440, alignment: .leading)
        .background(
            ZStack(alignment: .bottom) {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(paper)
                if vm.autoCloseSec > 0 {
                    GeometryReader { geo in
                        LinearGradient(
                            colors: [Color(red: 1.0, green: 0.75, blue: 0.56), accent],
                            startPoint: .leading, endPoint: .trailing
                        )
                        .frame(width: geo.size.width * max(0, min(1, vm.progress)), height: 3)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                    }
                    .padding(.horizontal, 22)
                }
            }
        )
        .shadow(color: Color.black.opacity(0.32), radius: 22, x: 0, y: 14)
        .offset(x: vm.shakeX, y: vm.shakeY)
        .rotationEffect(.degrees(vm.shakeAngle))
        .scaleEffect(vm.isVisible ? 1.0 : 0.55, anchor: .bottomLeading)
        .offset(x: vm.isVisible ? 0 : -28, y: vm.isVisible ? 0 : 16)
        .opacity(vm.isVisible ? 1.0 : 0.0)
        .animation(.spring(response: 0.45, dampingFraction: 0.72), value: vm.isVisible)
    }
}

/// 透明背景压暗层
private final class DimBackdropView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let center = CGPoint(x: bounds.midX, y: bounds.height * 0.2)
        let radius = max(bounds.width, bounds.height) * 0.85
        let colors = [
            CGColor(red: 0, green: 0, blue: 0, alpha: 0.15),
            CGColor(red: 0, green: 0, blue: 0, alpha: 0.55),
        ] as CFArray
        if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) {
            ctx.drawRadialGradient(grad, startCenter: center, startRadius: 0, endCenter: center, endRadius: radius, options: [.drawsAfterEndLocation])
        }
    }
}

/// 冲击白光层
private final class FlashOverlayView: NSView {
    override var isFlipped: Bool { true }
    var spotPoint: CGPoint = .zero
    var heavy: Bool = true
    var intensity: CGFloat = 0 {
        didSet { needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard intensity > 0.005, let ctx = NSGraphicsContext.current?.cgContext else { return }
        if heavy {
            ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 0.14 * intensity)
            ctx.fill(bounds)
        }
        let r: CGFloat = heavy ? 340 : 240
        let colors = [
            CGColor(red: 1, green: 1, blue: 1, alpha: 0.70 * intensity),
            CGColor(red: 1, green: 1, blue: 1, alpha: 0.0),
        ] as CFArray
        if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) {
            ctx.drawRadialGradient(grad, startCenter: spotPoint, startRadius: 0, endCenter: spotPoint, endRadius: r, options: [])
        }
    }
}

/// 漫画“咚!”字效层
private final class BangOverlayView: NSView {
    struct BangItem {
        let text: String
        let x: CGFloat
        let y: CGFloat
        let angle: CGFloat
        let startTime: CFTimeInterval
    }

    override var isFlipped: Bool { true }
    private var items: [BangItem] = []

    func spawn(x: CGFloat, y: CGFloat) {
        let words = ["咚!", "咚咚!", "哐!", "砰!"]
        let item = BangItem(
            text: words.randomElement() ?? "咚!",
            x: x + CGFloat.random(in: 60...150),
            y: y - CGFloat.random(in: 50...90),
            angle: CGFloat.random(in: -16...10) * .pi / 180,
            startTime: CACurrentMediaTime()
        )
        items.append(item)
        needsDisplay = true
    }

    func step(now: CFTimeInterval) {
        guard !items.isEmpty else { return }
        items.removeAll { now - $0.startTime > 0.8 }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !items.isEmpty, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let now = CACurrentMediaTime()
        let font = NSFont.systemFont(ofSize: 58, weight: .black)

        for item in items {
            let p = min(1.0, max(0.0, (now - item.startTime) / 0.8))
            let scale: CGFloat = p < 0.25 ? (0.4 + (1.15 - 0.4) * (p / 0.25)) : (1.15 - 0.15 * ((p - 0.25) / 0.75))
            let dy: CGFloat = p < 0.25 ? (-20 * (p / 0.25)) : (-20 - 50 * ((p - 0.25) / 0.75))
            let alpha: CGFloat = p < 0.25 ? 1.0 : max(0, 1.0 - (p - 0.25) / 0.75)

            let attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: NSColor.white.withAlphaComponent(alpha),
                .strokeColor: NSColor(red: 1.0, green: 0.35, blue: 0.10, alpha: alpha),
                .strokeWidth: -4.5,
            ]
            let attrStr = NSAttributedString(string: item.text, attributes: attrs)
            let sz = attrStr.size()

            ctx.saveGState()
            ctx.translateBy(x: item.x, y: item.y + dy)
            ctx.rotate(by: item.angle)
            ctx.scaleBy(x: scale, y: scale)
            attrStr.draw(at: CGPoint(x: -sz.width / 2, y: -sz.height / 2))
            ctx.restoreGState()
        }
    }
}

/// 支持 Esc / Enter 快捷键的自定义透明全屏面板
private final class KeyHandlingPanel: NSPanel {
    var onEscapeOrEnter: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 || event.keyCode == 36 || event.keyCode == 76 {
            onEscapeOrEnter?()
            return
        }
        super.keyDown(with: event)
    }
}

/// 全屏敲屏浮层总控制器
@MainActor
final class OverlayController {
    private let reminder: ReminderItem
    private let settings: AppSettings
    private let character: ResolvedCharacter
    private let onClosed: (_ snooze: Bool) -> Void

    private var panel: KeyHandlingPanel?
    private var glassView: GlassMetalView?
    private var dimView: DimBackdropView?
    private var flashView: FlashOverlayView?
    private var debrisView: DebrisOverlayView?
    private var bangView: BangOverlayView?
    private var bubbleHost: NSHostingView<ReminderBubbleView>?
    private let bubbleVM = BubbleViewModel()

    private var screenSize: CGSize = .zero
    private var baseFigRect: CGRect = .zero

    // 精灵图 / 动图数据
    private var spriteMeta: SpriteCharacterMeta?
    private var customFrames: [CGImage] = []
    private var customDelays: [Double] = []
    private var customFrameIndex = 0
    private var customFrameNextT: CFTimeInterval = 0

    // 动画状态
    private var running = true
    private var leaving = false
    private var hitAt: CGPoint?
    private var animTask: Task<Void, Never>?
    private var countdownTimer: Timer?

    // 镜头缩放与偏移插值（纯时间函数，每帧 120Hz 平滑求值）
    private var buddyOffsetY: CGFloat = 0
    private var camScale: CGFloat = 1.0
    private var camTranslateX: CGFloat = 0
    private var camTranslateY: CGFloat = 0
    private var camPivotX: CGFloat = 0.4
    private var camPivotY: CGFloat = 0.6

    private var buddyAnim: (start: CFTimeInterval, dur: Double, fromY: CGFloat, overY: CGFloat, toY: CGFloat, leaving: Bool)?
    private var camAnim: (start: CFTimeInterval, dur: Double, kind: CamAnimKind)?
    private var shakeAnim: (start: CFTimeInterval, dur: Double, heavy: Bool)?
    private var flashAnim: (start: CFTimeInterval, dur: Double)?
    private var leaveGlassStart: CFTimeInterval?

    private enum CamAnimKind {
        case pullBack
        case hitPunch
        case bodyWindup
        case bodySlam
    }

    init(reminder: ReminderItem, settings: AppSettings, character: ResolvedCharacter, onClosed: @escaping (Bool) -> Void) {
        self.reminder = reminder
        self.settings = settings
        self.character = character
        self.onClosed = onClosed
    }

    /// 异步准备所有资源（解码图片 + 后台生成碎玻璃网），就绪后毫秒级弹出
    func start() {
        // 找到鼠标所在的显示器
        let mouseLoc = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { NSMouseInRect(mouseLoc, $0.frame, false) }) ?? NSScreen.main ?? NSScreen.screens[0]
        let frame = screen.frame
        self.screenSize = frame.size

        // 计算形象尺寸与最终停稳位置（左上角坐标系）
        let scale = CGFloat(settings.scale)
        let vw = frame.width / 100.0
        let vh = frame.height / 100.0

        var figW: CGFloat = min(72 * vh, 52 * vw) * scale
        var figH: CGFloat = figW

        let charURL: URL
        switch character {
        case .sprite(let meta):
            self.spriteMeta = meta
            charURL = meta.sheetURL
        case .image(let url):
            charURL = url
        }

        // 提前预热音频管线
        if settings.sound && settings.volume > 0 {
            SoundEngine.shared.warmUp()
        }

        // 在后台线程解码图片并预计算第一拳碎玻璃网格，不阻塞主线程
        let isSprite = (spriteMeta != nil)
        let firstHitUV: (Double, Double)
        if let meta = spriteMeta, let hit = meta.combo.first(where: { $0.cue == "hit" }) {
            firstHitUV = (hit.fistX ?? 0.36, hit.fistY ?? 0.62)
        } else {
            firstHitUV = (0.5, 0.3)
        }

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let (frames, delays) = ImageAssetCache.shared.loadFrames(url: charURL)
            guard let firstImg = frames.first else {
                DispatchQueue.main.async { self?.onClosed(false) }
                return
            }

            if !isSprite {
                let ar = CGFloat(firstImg.width) / max(1, CGFloat(firstImg.height))
                var h = 40 * vh * scale
                var w = h * ar
                if w > 50 * vw * scale {
                    w = 50 * vw * scale
                    h = w / ar
                }
                figW = w
                figH = h
            }

            // 居中偏左布局（给右侧提醒卡片留出空间）
            let bubbleEstW: CGFloat = min(420, frame.width * 0.36)
            let gap: CGFloat = frame.width * 0.03
            let totalW = figW + gap + bubbleEstW
            let figX = (frame.width - totalW) * 0.5
            let bottomOverlap = 5 * vh * scale
            let figY = frame.height - figH + bottomOverlap
            let rect = CGRect(x: figX, y: figY, width: figW, height: figH)

            let hitX = Float(rect.minX + rect.width * CGFloat(firstHitUV.0))
            let hitY = Float(rect.minY + rect.height * CGFloat(firstHitUV.1))
            let network = CrackGenerator.generate(cx: hitX, cy: hitY, width: Float(frame.width), height: Float(frame.height))

            DispatchQueue.main.async {
                self?.presentWindow(screenFrame: frame, figRect: rect, frames: frames, delays: delays, precomputedNet: network)
            }
        }
    }

    private func presentWindow(screenFrame: CGRect, figRect: CGRect, frames: [CGImage], delays: [Double], precomputedNet: CrackNetwork) {
        self.baseFigRect = figRect
        self.customFrames = frames
        self.customDelays = delays

        let p = KeyHandlingPanel(
            contentRect: screenFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.level = .screenSaver
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.ignoresMouseEvents = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        p.onEscapeOrEnter = { [weak self] in self?.leave(snooze: false) }

        let root = NSView(frame: CGRect(origin: .zero, size: screenFrame.size))
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor.clear.cgColor
        p.contentView = root

        // 1. 背景压暗层
        let dim = DimBackdropView(frame: root.bounds)
        dim.wantsLayer = true
        dim.alphaValue = 0
        root.addSubview(dim)
        self.dimView = dim

        // 2. Metal 碎玻璃与形象渲染层
        let metal = GlassMetalView(frame: root.bounds)
        metal.setCharacterImage(frames[0])
        metal.featherEnabled = (spriteMeta != nil)
        metal.applyPreparedNetwork(precomputedNet)
        if let meta = spriteMeta, let first = meta.idle.first {
            metal.frameUV = uvForSpriteFrame(first.frameIndex, meta: meta)
            metal.prevFrameUV = metal.frameUV
        }
        metal.onBeforeFrame = { [weak self] now in
            self?.tickFrame(now: now)
        }
        root.addSubview(metal)
        self.glassView = metal

        // 3. 冲击白光层
        let flash = FlashOverlayView(frame: root.bounds)
        root.addSubview(flash)
        self.flashView = flash

        // 4. 飞溅碎屑层
        let debris = DebrisOverlayView(frame: root.bounds)
        root.addSubview(debris)
        self.debrisView = debris

        // 5. SwiftUI 提醒卡片（位于碎玻璃上方）
        configureBubbleViewModel()
        let host = NSHostingView(rootView: ReminderBubbleView(vm: bubbleVM))
        host.wantsLayer = true
        host.layer?.backgroundColor = NSColor.clear.cgColor
        let gap = screenFrame.width * 0.03
        let bubbleW: CGFloat = min(440, max(320, screenFrame.width * 0.36))
        let bubbleH: CGFloat = 290
        let bottomMargin = max(screenFrame.height * 0.09, screenFrame.height * 0.19 * CGFloat(settings.scale))
        host.frame = CGRect(
            x: figRect.maxX + gap,
            y: bottomMargin,
            width: bubbleW,
            height: bubbleH
        )
        root.addSubview(host)
        self.bubbleHost = host

        // 6. 漫画“咚!”字效层
        let bang = BangOverlayView(frame: root.bounds)
        root.addSubview(bang)
        self.bangView = bang

        self.panel = p

        // 初始位置在屏幕下方之外
        buddyOffsetY = figRect.height * 1.1
        updateCharRect()

        // 显示窗口并淡入压暗层
        p.orderFrontRegardless()
        p.makeKey()
        if settings.dim {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.4
                dim.animator().alphaValue = 1.0
            }
        }

        // 启动从屏幕下方冒出 + 挥拳循环
        animTask = Task { @MainActor [weak self] in
            await self?.runTimeline()
        }
    }

    private func configureBubbleViewModel() {
        let cal = Calendar.current
        let now = Date()
        bubbleVM.clockText = String(format: "%02d:%02d", cal.component(.hour, from: now), cal.component(.minute, from: now))
        bubbleVM.title = reminder.title
        bubbleVM.message = reminder.message
        bubbleVM.snoozeMin = settings.snoozeMin
        bubbleVM.autoCloseSec = settings.autoCloseSec
        bubbleVM.secondsLeft = settings.autoCloseSec
        bubbleVM.progress = 1.0
        bubbleVM.onDone = { [weak self] in self?.leave(snooze: false) }
        bubbleVM.onSnooze = { [weak self] in self?.leave(snooze: true) }
    }

    private func uvForSpriteFrame(_ index: Int, meta: SpriteCharacterMeta) -> SIMD4<Float> {
        let col = index % meta.cols
        let row = index / meta.cols
        let uw = 1.0 / Float(meta.cols)
        let vh = 1.0 / Float(meta.rows)
        return SIMD4<Float>(Float(col) * uw, Float(row) * vh, uw, vh)
    }

    private func updateCharRect() {
        let px = baseFigRect.minX + baseFigRect.width * camPivotX
        let py = baseFigRect.minY + buddyOffsetY + baseFigRect.height * camPivotY
        let w = baseFigRect.width * camScale
        let h = baseFigRect.height * camScale
        let x = px - w * camPivotX + baseFigRect.width * camTranslateX
        let y = py - h * camPivotY + baseFigRect.height * camTranslateY
        glassView?.charRect = CGRect(x: x, y: y, width: w, height: h)
    }

    /// 每帧 120Hz 动画更新（与 MTKView 垂直同步，零抖动）
    private func tickFrame(now: CFTimeInterval) {
        // 自定义 GIF 动图帧切换
        if spriteMeta == nil && customFrames.count > 1 && now >= customFrameNextT {
            customFrameIndex = (customFrameIndex + 1) % customFrames.count
            glassView?.setCharacterImage(customFrames[customFrameIndex])
            let delay = customFrameIndex < customDelays.count ? customDelays[customFrameIndex] : 0.08
            customFrameNextT = now + delay
        }

        // 1. 冒出 / 收起位移动画
        if let ba = buddyAnim {
            let t = min(1.0, max(0.0, (now - ba.start) / ba.dur))
            if ba.leaving {
                let ease = CGFloat(t * t)
                buddyOffsetY = ba.fromY + (ba.toY - ba.fromY) * ease
            } else {
                if t < 0.75 {
                    let p = CGFloat(t / 0.75)
                    let ease = 1 - pow(1 - p, 3)
                    buddyOffsetY = ba.fromY + (ba.overY - ba.fromY) * ease
                } else {
                    let p = CGFloat((t - 0.75) / 0.25)
                    let ease = p * p * (3 - 2 * p)
                    buddyOffsetY = ba.overY + (ba.toY - ba.overY) * ease
                }
            }
            if t >= 1.0 { buddyAnim = nil }
        }

        // 2. 镜头蓄力/砸中回弹动画
        if let ca = camAnim {
            let t = min(1.0, max(0.0, (now - ca.start) / ca.dur))
            switch ca.kind {
            case .pullBack:
                let ease = CGFloat(1 - pow(1 - t, 2.2))
                camScale = 1.0 - 0.07 * ease
                camTranslateX = 0.015 * ease
                camTranslateY = 0.015 * ease
            case .hitPunch:
                let hitStopFrac = 0.08 / ca.dur
                let reboundFrac = 0.25 / ca.dur
                if t < hitStopFrac {
                    camScale = 1.30
                    camTranslateX = 0
                    camTranslateY = 0
                } else if t < reboundFrac {
                    let p = CGFloat((t - hitStopFrac) / max(0.001, reboundFrac - hitStopFrac))
                    let ease = 1 - pow(1 - p, 2.5)
                    camScale = 1.30 + (0.97 - 1.30) * ease
                } else {
                    let p = CGFloat((t - reboundFrac) / max(0.001, 1.0 - reboundFrac))
                    let ease = p * p * (3 - 2 * p)
                    camScale = 0.97 + (1.0 - 0.97) * ease
                }
            case .bodyWindup:
                let ease = CGFloat(1 - pow(1 - t, 2))
                camScale = 1.0 - 0.06 * ease
                camTranslateY = 0.04 * ease
            case .bodySlam:
                let ease = CGFloat(1 - pow(1 - t, 3))
                camScale = 1.16 + (1.0 - 1.16) * ease
                camTranslateY = -0.08 * (1 - ease)
            }
            if t >= 1.0 {
                if case .hitPunch = ca.kind { camScale = 1.0; camTranslateX = 0; camTranslateY = 0 }
                if case .bodySlam = ca.kind { camScale = 1.0; camTranslateY = 0 }
                camAnim = nil
            }
        }

        // 3. 震屏偏移
        if let sa = shakeAnim {
            let t = min(1.0, max(0.0, (now - sa.start) / sa.dur))
            let decay = CGFloat(1.0 - t)
            let amp: CGFloat = sa.heavy ? 22.0 : 11.0
            let phase = t * (sa.heavy ? 28.0 : 20.0)
            let sx = CGFloat(sin(phase)) * amp * decay
            let sy = CGFloat(cos(phase * 1.3)) * amp * 0.65 * decay
            glassView?.shakeOffset = CGPoint(x: sx, y: sy)
            if t >= 1.0 {
                glassView?.shakeOffset = .zero
                shakeAnim = nil
            }
        }

        // 4. 冲击白光衰减
        if let fa = flashAnim {
            let t = min(1.0, max(0.0, (now - fa.start) / fa.dur))
            flashView?.intensity = CGFloat(1.0 - t)
            if t >= 1.0 {
                flashView?.intensity = 0
                flashAnim = nil
            }
        }

        // 5. 收起时玻璃淡出
        if let lg = leaveGlassStart {
            let k = Float(min(1.0, max(0.0, (now - lg) / 0.30)))
            glassView?.glassK = 1.0 - k
        }

        updateCharRect()
        debrisView?.step(now: now)
        bangView?.step(now: now)
    }

    private func sleepMs(_ ms: Int) async {
        guard ms > 0 else { return }
        try? await Task.sleep(nanoseconds: UInt64(ms) * 1_000_000)
    }

    /// 完整播放时间轴：冒出 → 待机 → 循环挥拳砸屏
    private func runTimeline() async {
        // 1. 从底部弹出
        buddyAnim = (CACurrentMediaTime(), 0.65, baseFigRect.height * 1.1, -baseFigRect.height * 0.06, 0, false)
        await sleepMs(650)
        guard running else { return }

        startCountdown()

        if let meta = spriteMeta {
            await playIdle(ms: 400, meta: meta)
        }

        while running {
            if let meta = spriteMeta {
                await playCombo(meta: meta)
            } else {
                for _ in 0..<3 where running {
                    await playBodySlam()
                }
            }
            guard running else { break }
            if !bubbleVM.isVisible {
                bubbleVM.isVisible = true
            }
            if let meta = spriteMeta {
                await playIdle(ms: 1500, meta: meta)
            } else {
                await sleepMs(1500)
            }
        }
    }

    private func playIdle(ms: Int, meta: SpriteCharacterMeta) async {
        guard !meta.idle.isEmpty else {
            await sleepMs(ms)
            return
        }
        let end = CACurrentMediaTime() + Double(ms) / 1000.0
        var k = 0
        while running && CACurrentMediaTime() < end {
            let step = meta.idle[k % meta.idle.count]
            setSpriteFrame(step.frameIndex, trail: 0, meta: meta)
            await sleepMs(step.durationMs)
            k += 1
        }
    }

    private func playCombo(meta: SpriteCharacterMeta) async {
        let combo = meta.combo
        for k in 0..<combo.count where running {
            let step = combo[k]
            var h = k
            while h < combo.count && combo[h].cue != "hit" { h += 1 }
            let hitStep = h < combo.count ? combo[h] : nil
            let fast = step.cue != "hit" && hitStep != nil && step.durationMs <= 60 && (h - k) <= 5

            setSpriteFrame(step.frameIndex, trail: fast ? 0.5 : 0.0, meta: meta)

            if step.cue == "windup" {
                var pullMs = 0
                var j = k
                while j < combo.count && combo[j].cue != "hit" {
                    pullMs += combo[j].durationMs
                    j += 1
                }
                if let hs = hitStep {
                    camPivotX = CGFloat(hs.fistX ?? 0.36)
                    camPivotY = CGFloat(hs.fistY ?? 0.62)
                }
                camAnim = (CACurrentMediaTime(), Double(max(50, pullMs)) / 1000.0, .pullBack)
            }

            if fast, let hs = hitStep {
                let pt = fistPoint(fx: hs.fistX ?? 0.36, fy: hs.fistY ?? 0.62)
                let blur = Float(0.04 + 0.02 * Double(5 - (h - k)))
                glassView?.punch(x: Float(pt.x), y: Float(pt.y), blur: blur, kick: 0, holdMs: Double(step.durationMs))
            }

            if step.cue == "hit" {
                let fx = step.fistX ?? 0.36
                let fy = step.fistY ?? 0.62
                camPivotX = CGFloat(fx)
                camPivotY = CGFloat(fy)
                camAnim = (CACurrentMediaTime(), 0.44, .hitPunch)
                camScale = 1.30
                updateCharRect()

                let pt = fistPoint(fx: fx, fy: fy)
                glassView?.punch(x: Float(pt.x), y: Float(pt.y), blur: 0, kick: 1.0, holdMs: 80)
                triggerImpact(at: pt, heavy: true)
            }

            await sleepMs(step.durationMs)
        }
    }

    private func playBodySlam() async {
        camAnim = (CACurrentMediaTime(), 0.16, .bodyWindup)
        await sleepMs(160)
        guard running else { return }
        camAnim = (CACurrentMediaTime(), 0.30, .bodySlam)
        let r = glassView?.charRect ?? baseFigRect
        let pt = CGPoint(
            x: r.midX + CGFloat.random(in: -40...40),
            y: r.minY + r.height * 0.3 + CGFloat.random(in: -20...20)
        )
        triggerImpact(at: pt, heavy: false)
        await sleepMs(300)
    }

    private func setSpriteFrame(_ index: Int, trail: Float, meta: SpriteCharacterMeta) {
        guard let gv = glassView else { return }
        gv.prevFrameUV = gv.frameUV
        gv.frameUV = uvForSpriteFrame(index, meta: meta)
        gv.trailAmount = trail
    }

    private func fistPoint(fx: Double, fy: Double) -> CGPoint {
        let r = glassView?.charRect ?? baseFigRect
        return CGPoint(x: r.minX + r.width * CGFloat(fx), y: r.minY + r.height * CGFloat(fy))
    }

    private func triggerImpact(at pt: CGPoint, heavy: Bool) {
        let impactPt: CGPoint
        if let existing = hitAt {
            impactPt = existing
            glassView?.advance()
        } else {
            hitAt = pt
            impactPt = pt
            glassView?.crack(at: Float(pt.x), y: Float(pt.y))
        }

        let debrisScale = Float(max(0.6, baseFigRect.width / 560.0))
        debrisView?.burst(x: Float(impactPt.x), y: Float(impactPt.y), count: heavy ? 12 : 6, scale: debrisScale)

        if settings.sound && settings.volume > 0 {
            SoundEngine.shared.playKnock(heavy: heavy, volume: settings.volume)
        }

        let now = CACurrentMediaTime()
        shakeAnim = (now, heavy ? 0.46 : 0.32, heavy)
        flashView?.spotPoint = pt
        flashView?.heavy = heavy
        flashView?.intensity = 1.0
        flashAnim = (now, heavy ? 0.26 : 0.20)
        bangView?.spawn(x: pt.x, y: pt.y)

        // 提醒卡片被震得一歪
        if bubbleVM.isVisible {
            let dx = CGFloat.random(in: 6...12) * (Bool.random() ? 1 : -1)
            let dy = CGFloat.random(in: -8 ... -3)
            withAnimation(.easeOut(duration: 0.08)) {
                bubbleVM.shakeX = dx
                bubbleVM.shakeY = dy
                bubbleVM.shakeAngle = Double(dx * 0.18)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.09) { [weak self] in
                withAnimation(.spring(response: 0.28, dampingFraction: 0.55)) {
                    self?.bubbleVM.shakeX = 0
                    self?.bubbleVM.shakeY = 0
                    self?.bubbleVM.shakeAngle = 0
                }
            }
        }
    }

    private func startCountdown() {
        let total = settings.autoCloseSec
        guard total > 0 else { return }
        let start = CACurrentMediaTime()
        countdownTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] t in
            Task { @MainActor in
                guard let self, !self.leaving else {
                    t.invalidate()
                    return
                }
                let elapsed = CACurrentMediaTime() - start
                let left = max(0, Double(total) - elapsed)
                self.bubbleVM.progress = left / Double(total)
                self.bubbleVM.secondsLeft = Int(ceil(left))
                if left <= 0 {
                    t.invalidate()
                    self.leave(snooze: false)
                }
            }
        }
    }

    /// 优雅收起浮层并关闭
    func leave(snooze: Bool) {
        guard !leaving else { return }
        leaving = true
        running = false
        animTask?.cancel()
        countdownTimer?.invalidate()

        bubbleVM.isVisible = false
        leaveGlassStart = CACurrentMediaTime()
        buddyAnim = (CACurrentMediaTime(), 0.32, buddyOffsetY, buddyOffsetY, baseFigRect.height * 1.25, true)

        if let dim = dimView {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.3
                dim.animator().alphaValue = 0
            }
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            guard let self else { return }
            self.glassView?.isPaused = true
            self.panel?.orderOut(nil)
            self.panel = nil
            self.onClosed(snooze)
        }
    }
}
