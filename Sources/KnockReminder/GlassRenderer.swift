import Foundation
import AppKit
import Metal
import MetalKit
import simd

/// 传递给 Metal 片元着色器的统一参数缓冲
struct GlassUniforms {
    var res: SIMD2<Float>          // 逻辑像素尺寸 (W, H)
    var center: SIMD2<Float>       // 撞击点坐标
    var charRect: SIMD4<Float>     // 形象矩形 (x, y, w, h)
    var frameUV: SIMD4<Float>      // 当前精灵帧 UV (u0, v0, uw, vh)
    var prevFrameUV: SIMD4<Float>  // 上一帧 UV（用于快速出拳残影）
    var zoom: SIMD4<Float>         // 拳头冲脸 (cx, cy, radialBlur, chromaticKick)
    var front: Float               // 裂纹前沿距离
    var refr: Float                // 碎片错位强度
    var flash: Float               // 砸中闪光
    var alpha: Float               // 整体不透明度
    var glassK: Float              // 玻璃效果强度（收起时淡出）
    var fresh: Float               // 新裂纹高光衰减
    var bevel: Float               // 断面拉扯幅度
    var bevelW: Float              // 断面宽度
    var trail: Float               // 残影混合比例
    var feather: Float             // 是否开启边缘羽化 (1.0 / 0.0)
    var pad0: Float = 0
    var pad1: Float = 0
}

/// 飞溅玻璃碎屑粒子
struct DebrisBit {
    var x: Float
    var y: Float
    var vx: Float
    var vy: Float
    var rot: Float
    var vr: Float
    var pts: [(Float, Float)]
    var life: Float
    var t: Float
}

/// Metal 原生碎玻璃 + 形象渲染器（支持 120Hz ProMotion，零 2D Canvas 拷贝开销）
final class GlassMetalView: MTKView, MTKViewDelegate {
    private static let stages: [Float] = [0.40, 0.72, 1.08]
    private static let tipSpeed: Float = 2600
    private static let tipDecel: Float = 7
    private static let refrBase: Float = 12
    private static let bevel: Float = 7
    private static let bevelW: Float = 11
    private static let depths: [Float] = [0.8, 1.05, 1.25, 1.4, 1.5]

    // 共享全局 Metal 设备与管线状态，避免每次弹窗重新编译着色器
    private static let sharedDevice: MTLDevice? = MTLCreateSystemDefaultDevice()
    private static var cachedPipeline: MTLRenderPipelineState?

    private var commandQueue: MTLCommandQueue?
    private var pipelineState: MTLRenderPipelineState?
    private var sampler: MTLSamplerState?

    private var texNorm: MTLTexture?
    private var texDist: MTLTexture?
    private var texCrack: MTLTexture?
    private var texHalo: MTLTexture?
    private var texChar: MTLTexture?
    private var texBlank: MTLTexture?

    // 裂纹绘制离屏位图（RGBA8 预乘）
    private var crackW = 1
    private var crackH = 1
    private var crackScale: Float = 1.5
    private var crackBytes: [UInt8] = []
    private var crackCtx: CGContext?

    // 1/8 分辨率低清光晕位图
    private var haloW = 32
    private var haloH = 32
    private var haloBytes: [UInt8] = []
    private var haloCtx: CGContext?

    // 裂纹网络运行态
    private var net: CrackNetwork?
    private var preparedNet: CrackNetwork?
    private var drawnLineIndex = 0
    private var stageIndex = 0
    private var hitCount = 0
    private var front: Float = 0
    private var targetFront: Float = 0
    private var crushDrawn = false

    // 动画与特效状态
    var charRect: CGRect = .zero
    var frameUV: SIMD4<Float> = SIMD4(0, 0, 1, 1)
    var prevFrameUV: SIMD4<Float> = SIMD4(0, 0, 1, 1)
    var trailAmount: Float = 0
    var featherEnabled: Bool = true
    var glassK: Float = 1.0
    var overallAlpha: Float = 1.0

    // 震屏偏移与冲击白光（由外层动画驱动）
    var shakeOffset: CGPoint = .zero
    private var zoomX: Float = 0
    private var zoomY: Float = 0
    private var zoomBlur: Float = 0
    private var zoomKick: Float = 0
    private var zoomUntil: CFTimeInterval = 0

    private var flashT: CFTimeInterval = -1e9
    private var hitT: CFTimeInterval = -1e9
    private var lastFrameTime: CFTimeInterval = CACurrentMediaTime()

    /// 每帧渲染前回调（供外部更新动画、GIF 帧或碎屑位置）
    var onBeforeFrame: ((CFTimeInterval) -> Void)?

    var isCracked: Bool { net != nil }

    init(frame: CGRect) {
        let dev = Self.sharedDevice
        super.init(frame: frame, device: dev)
        self.colorPixelFormat = .bgra8Unorm
        self.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        self.layer?.isOpaque = false
        self.framebufferOnly = true
        self.preferredFramesPerSecond = 120
        self.enableSetNeedsDisplay = false
        self.isPaused = false
        self.delegate = self

        setupMetal()
        setupCrackBuffers(width: Float(frame.width), height: Float(frame.height))
    }

    required init(coder: NSCoder) {
        fatalError("init(coder:) 未实现")
    }

    /// 编译并缓存 Metal 着色器管线（启动时可提前调用预热）
    static func warmUpPipeline() {
        guard cachedPipeline == nil, let dev = sharedDevice else { return }
        _ = buildPipeline(device: dev)
    }

    private static func buildPipeline(device: MTLDevice) -> MTLRenderPipelineState? {
        if let cached = cachedPipeline { return cached }
        do {
            let library = try device.makeLibrary(source: metalShaderSource, options: nil)
            guard let vert = library.makeFunction(name: "glassVert"),
                  let frag = library.makeFunction(name: "glassFrag") else { return nil }
            let desc = MTLRenderPipelineDescriptor()
            desc.vertexFunction = vert
            desc.fragmentFunction = frag
            desc.colorAttachments[0].pixelFormat = .bgra8Unorm
            desc.colorAttachments[0].isBlendingEnabled = false
            let state = try device.makeRenderPipelineState(descriptor: desc)
            cachedPipeline = state
            return state
        } catch {
            NSLog("Metal 着色器编译失败: \(error)")
            return nil
        }
    }

    private func setupMetal() {
        guard let dev = device else { return }
        commandQueue = dev.makeCommandQueue()
        pipelineState = Self.buildPipeline(device: dev)

        let sDesc = MTLSamplerDescriptor()
        sDesc.minFilter = .linear
        sDesc.magFilter = .linear
        sDesc.sAddressMode = .clampToEdge
        sDesc.tAddressMode = .clampToEdge
        sampler = dev.makeSamplerState(descriptor: sDesc)

        // 1x1 占位纹理
        texBlank = makeTexture(width: 1, height: 1, bytes: [0, 0, 0, 0])
        texNorm = texBlank
        texDist = makeTexture(width: 1, height: 1, bytes: [255, 255, 255, 255])
        texHalo = texBlank
        texChar = texBlank
    }

    private func makeTexture(width: Int, height: Int, bytes: [UInt8]) -> MTLTexture? {
        guard let dev = device else { return nil }
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm, width: width, height: height, mipmapped: false
        )
        desc.usage = [.shaderRead]
        guard let tex = dev.makeTexture(descriptor: desc) else { return nil }
        bytes.withUnsafeBytes { ptr in
            if let base = ptr.baseAddress {
                tex.replace(
                    region: MTLRegionMake2D(0, 0, width, height),
                    mipmapLevel: 0, withBytes: base, bytesPerRow: width * 4
                )
            }
        }
        return tex
    }

    private func setupCrackBuffers(width: Float, height: Float) {
        let backing = Float(NSScreen.main?.backingScaleFactor ?? 2.0)
        crackScale = min(backing, 1.5)
        crackW = max(16, Int((width * crackScale).rounded()))
        crackH = max(16, Int((height * crackScale).rounded()))
        crackBytes = [UInt8](repeating: 0, count: crackW * crackH * 4)

        crackCtx = crackBytes.withUnsafeMutableBytes { ptr in
            CGContext(
                data: ptr.baseAddress,
                width: crackW, height: crackH,
                bitsPerComponent: 8, bytesPerRow: crackW * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        }
        crackCtx?.translateBy(x: 0, y: CGFloat(crackH))
        crackCtx?.scaleBy(x: 1, y: -1)
        crackCtx?.setLineCap(.round)
        crackCtx?.setLineJoin(.round)
        crackCtx?.setBlendMode(.plusLighter)

        haloW = max(32, Int((width / 8.0).rounded()))
        haloH = max(32, Int((height / 8.0).rounded()))
        haloBytes = [UInt8](repeating: 0, count: haloW * haloH * 4)
        haloCtx = haloBytes.withUnsafeMutableBytes { ptr in
            CGContext(
                data: ptr.baseAddress,
                width: haloW, height: haloH,
                bitsPerComponent: 8, bytesPerRow: haloW * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        }

        texCrack = makeTexture(width: crackW, height: crackH, bytes: crackBytes)
        texHalo = makeTexture(width: haloW, height: haloH, bytes: haloBytes)
    }

    /// 上传角色纹理（支持 CGImage，精灵图仅需上传一次）
    func setCharacterImage(_ cgImage: CGImage) {
        guard let dev = device else { return }
        let loader = MTKTextureLoader(device: dev)
        let opts: [MTKTextureLoader.Option: Any] = [
            .SRGB: false,
            .textureUsage: NSNumber(value: MTLTextureUsage.shaderRead.rawValue),
            .textureStorageMode: NSNumber(value: MTLStorageMode.shared.rawValue),
            .origin: MTKTextureLoader.Origin.topLeft
        ]
        if let tex = try? loader.newTexture(cgImage: cgImage, options: opts) {
            self.texChar = tex
        }
    }

    /// 应用后台线程预计算好的碎玻璃网络并提前上传法线与距离场纹理
    func applyPreparedNetwork(_ network: CrackNetwork) {
        guard net == nil else { return }
        self.preparedNet = network
        self.texNorm = makeTexture(width: network.mapWidth, height: network.mapHeight, bytes: network.normRGBA) ?? texBlank
        self.texDist = makeTexture(width: network.mapWidth, height: network.mapHeight, bytes: network.distRGBA) ?? texBlank
    }

    /// 第一拳命中：立即启动裂纹生长（优先复用预计算结果，零卡顿）
    func crack(at x: Float, y: Float) {
        if net != nil {
            advance()
            return
        }
        let chosen: CrackNetwork
        if let prep = preparedNet, hypot(prep.cx - x, prep.cy - y) < 160 {
            chosen = prep
            preparedNet = nil
        } else {
            let gen = CrackGenerator.generate(cx: x, cy: y, width: Float(bounds.width), height: Float(bounds.height))
            applyPreparedNetwork(gen)
            chosen = gen
            preparedNet = nil
        }
        net = chosen
        drawnLineIndex = 0
        stageIndex = 0
        hitCount = 1
        front = 0
        targetFront = chosen.maxRadius * Self.stages[0]
        crushDrawn = false
        let now = CACurrentMediaTime()
        flashT = now
        hitT = now
    }

    /// 后续每一拳：裂纹前沿继续向外扩散
    func advance() {
        guard let n = net else { return }
        stageIndex = min(stageIndex + 1, Self.stages.count - 1)
        hitCount += 1
        let isLast = stageIndex == Self.stages.count - 1
        targetFront = max(targetFront, isLast ? n.maxE + 20 : n.maxRadius * Self.stages[stageIndex])
        let now = CACurrentMediaTime()
        flashT = now
        hitT = now
    }

    /// 触发出拳径向模糊与命中瞬间色散炸裂
    func punch(x: Float, y: Float, blur: Float, kick: Float, holdMs: Double) {
        zoomX = x
        zoomY = y
        zoomBlur = blur
        zoomKick = kick
        zoomUntil = CACurrentMediaTime() + holdMs / 1000.0
    }

    /// 将当前前沿以内尚未绘制的裂纹画入离屏位图并局部上传到 GPU
    private func growAndUploadCracks(_ n: CrackNetwork) {
        guard let ctx = crackCtx, let tex = texCrack else { return }
        let k = CGFloat(crackScale)
        var minX = Float.greatestFiniteMagnitude
        var minY = Float.greatestFiniteMagnitude
        var maxX: Float = -Float.greatestFiniteMagnitude
        var maxY: Float = -Float.greatestFiniteMagnitude
        var dirty = false

        func expand(_ x: Float, _ y: Float, _ pad: Float) {
            minX = min(minX, x - pad)
            minY = min(minY, y - pad)
            maxX = max(maxX, x + pad)
            maxY = max(maxY, y + pad)
            dirty = true
        }

        if !crushDrawn {
            crushDrawn = true
            let R = CGFloat(n.crushR * 1.6) * k
            let center = CGPoint(x: CGFloat(n.cx) * k, y: CGFloat(n.cy) * k)
            let colors = [
                CGColor(red: 0, green: 1, blue: 0, alpha: 0.85),
                CGColor(red: 0, green: 1, blue: 0, alpha: 0.40),
                CGColor(red: 0, green: 1, blue: 0, alpha: 0.0),
            ] as CFArray
            if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 0.45, 1]) {
                ctx.drawRadialGradient(grad, startCenter: center, startRadius: 0, endCenter: center, endRadius: R, options: [])
            }
            ctx.setLineWidth(0.7 * k)
            for l in n.micro {
                ctx.setStrokeColor(red: 0, green: 0, blue: 1, alpha: CGFloat(l.alpha))
                ctx.beginPath()
                ctx.move(to: CGPoint(x: CGFloat(l.ax) * k, y: CGFloat(l.ay) * k))
                ctx.addLine(to: CGPoint(x: CGFloat(l.bx) * k, y: CGFloat(l.by) * k))
                ctx.strokePath()
            }
            expand(n.cx, n.cy, n.crushR * 3.2)
        }

        while drawnLineIndex < n.lines.count && n.lines[drawnLineIndex].e <= front {
            let l = n.lines[drawnLineIndex]
            drawnLineIndex += 1
            ctx.setStrokeColor(red: 1, green: 0, blue: 0, alpha: CGFloat(l.alpha))
            ctx.setLineWidth(CGFloat(l.width) * k)
            ctx.beginPath()
            ctx.move(to: CGPoint(x: CGFloat(l.ax) * k, y: CGFloat(l.ay) * k))
            ctx.addLine(to: CGPoint(x: CGFloat(l.bx) * k, y: CGFloat(l.by) * k))
            ctx.strokePath()
            expand(l.ax, l.ay, 6)
            expand(l.bx, l.by, 6)
        }

        guard dirty else { return }
        let x0 = max(0, min(crackW - 1, Int(floor(minX * crackScale))))
        let y0 = max(0, min(crackH - 1, Int(floor(minY * crackScale))))
        let x1 = max(x0 + 1, min(crackW, Int(ceil(maxX * crackScale))))
        let y1 = max(y0 + 1, min(crackH, Int(ceil(maxY * crackScale))))
        let rw = x1 - x0
        let rh = y1 - y0

        crackBytes.withUnsafeBytes { ptr in
            if let base = ptr.baseAddress {
                let offset = (y0 * crackW + x0) * 4
                tex.replace(
                    region: MTLRegionMake2D(x0, y0, rw, rh),
                    mipmapLevel: 0,
                    withBytes: base.advanced(by: offset),
                    bytesPerRow: crackW * 4
                )
            }
        }

        // 同步更新 1/8 光晕小纹理
        if let hCtx = haloCtx, let hTex = texHalo, let img = ctx.makeImage() {
            hCtx.clear(CGRect(x: 0, y: 0, width: haloW, height: haloH))
            hCtx.draw(img, in: CGRect(x: 0, y: 0, width: haloW, height: haloH))
            haloBytes.withUnsafeBytes { ptr in
                if let base = ptr.baseAddress {
                    hTex.replace(
                        region: MTLRegionMake2D(0, 0, haloW, haloH),
                        mipmapLevel: 0, withBytes: base, bytesPerRow: haloW * 4
                    )
                }
            }
        }
    }

    // MARK: - MTKViewDelegate

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        let now = CACurrentMediaTime()
        let fdt = Float(min(0.1, max(0.001, now - lastFrameTime)))
        lastFrameTime = now

        onBeforeFrame?(now)

        // 衰减径向模糊与色散冲击
        if zoomBlur > 0 || zoomKick > 0 {
            if now > zoomUntil {
                zoomBlur *= exp(-fdt / 0.08)
                zoomKick *= exp(-fdt / 0.07)
                if zoomBlur < 0.002 { zoomBlur = 0 }
                if zoomKick < 0.002 { zoomKick = 0 }
            }
        }

        // 推进裂纹生长
        if let n = net, targetFront - front > 0.5 {
            let left = targetFront - front
            front += min(left, (Self.tipSpeed + left * Self.tipDecel) * fdt)
            growAndUploadCracks(n)
        }

        guard let pipeline = pipelineState,
              let queue = commandQueue,
              let drawable = currentDrawable,
              let passDesc = currentRenderPassDescriptor,
              let cmdBuf = queue.makeCommandBuffer(),
              let encoder = cmdBuf.makeRenderCommandEncoder(descriptor: passDesc) else { return }

        let flash = max(0, min(1, Float(1.0 - (now - flashT) / 0.26)))
        let th = Float(now - hitT)
        let depth = net != nil ? Self.depths[min(max(0, hitCount - 1), Self.depths.count - 1)] : 1.0
        let fresh: Float = (net != nil && th < 0.9) ? exp(-th / 0.22) : 0.0

        var uniforms = GlassUniforms(
            res: SIMD2<Float>(Float(bounds.width), Float(bounds.height)),
            center: SIMD2<Float>(net?.cx ?? 0, net?.cy ?? 0),
            charRect: SIMD4<Float>(
                Float(charRect.origin.x + shakeOffset.x),
                Float(charRect.origin.y + shakeOffset.y),
                Float(charRect.width),
                Float(charRect.height)
            ),
            frameUV: frameUV,
            prevFrameUV: prevFrameUV,
            zoom: SIMD4<Float>(zoomX, zoomY, zoomBlur, zoomKick),
            front: front * 0.78,
            refr: Self.refrBase * depth,
            flash: flash * flash,
            alpha: overallAlpha,
            glassK: glassK,
            fresh: fresh,
            bevel: Self.bevel,
            bevelW: Self.bevelW,
            trail: trailAmount,
            feather: featherEnabled ? 1.0 : 0.0
        )

        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<GlassUniforms>.stride, index: 0)
        encoder.setFragmentTexture(texNorm ?? texBlank, index: 0)
        encoder.setFragmentTexture(texCrack ?? texBlank, index: 1)
        encoder.setFragmentTexture(texChar ?? texBlank, index: 2)
        encoder.setFragmentTexture(texHalo ?? texBlank, index: 3)
        encoder.setFragmentTexture(texDist ?? texBlank, index: 4)
        encoder.setFragmentSamplerState(sampler, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()

        cmdBuf.present(drawable)
        cmdBuf.commit()
    }
}

/// 独立飞溅玻璃碎屑透明图层（CoreGraphics 轻量绘制）
final class DebrisOverlayView: NSView {
    private var bits: [DebrisBit] = []
    private var lastTime: CFTimeInterval = 0

    override var isFlipped: Bool { true }

    func burst(x: Float, y: Float, count: Int, scale: Float) {
        let tau = Float.pi * 2
        for _ in 0..<count {
            let a = Float.random(in: (-Float.pi * 0.95)...(-Float.pi * 0.05)) + (Float.random(in: 0..<1) < 0.3 ? Float.pi : 0)
            let v = Float.random(in: 120...520) * scale
            let s = Float.random(in: 3...11) * scale
            let sides = Float.random(in: 0..<1) < 0.6 ? 3 : 4
            let pts = (0..<sides).map { q -> (Float, Float) in
                let ang = (Float(q) / Float(sides)) * tau + Float.random(in: -0.5...0.5)
                let rr = s * Float.random(in: 0.5...1.2)
                return (cos(ang) * rr, sin(ang) * rr)
            }
            bits.append(DebrisBit(
                x: x + Float.random(in: -10...10),
                y: y + Float.random(in: -10...10),
                vx: cos(a) * v,
                vy: sin(a) * v - Float.random(in: 40...160),
                rot: Float.random(in: 0...tau),
                vr: Float.random(in: -14...14),
                pts: pts,
                life: Float.random(in: 0.55...0.95),
                t: 0
            ))
        }
        lastTime = CACurrentMediaTime()
        needsDisplay = true
    }

    func step(now: CFTimeInterval) {
        guard !bits.isEmpty else { return }
        let dt = Float(min(0.05, max(0.001, now - lastTime)))
        lastTime = now
        for i in bits.indices {
            bits[i].t += dt
            bits[i].x += bits[i].vx * dt
            bits[i].y += bits[i].vy * dt
            bits[i].vy += 1280 * dt
            bits[i].rot += bits[i].vr * dt
        }
        bits.removeAll { $0.t >= $0.life }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !bits.isEmpty, let ctx = NSGraphicsContext.current?.cgContext else { return }
        for b in bits {
            let alpha = CGFloat(max(0, 1 - b.t / b.life))
            ctx.saveGState()
            ctx.translateBy(x: CGFloat(b.x), y: CGFloat(b.y))
            ctx.rotate(by: CGFloat(b.rot))
            ctx.beginPath()
            for (idx, p) in b.pts.enumerated() {
                let pt = CGPoint(x: CGFloat(p.0), y: CGFloat(p.1))
                if idx == 0 { ctx.move(to: pt) } else { ctx.addLine(to: pt) }
            }
            ctx.closePath()
            ctx.setFillColor(red: 0.92, green: 0.96, blue: 1.0, alpha: alpha * 0.65)
            ctx.setStrokeColor(red: 1, green: 1, blue: 1, alpha: alpha * 0.92)
            ctx.setLineWidth(1.0)
            ctx.drawPath(using: .fillStroke)
            ctx.restoreGState()
        }
    }
}

// MARK: - 内嵌 Metal 着色器源码（完整还原碎玻璃折射、色散、断面光影、羽化与径向模糊）

private let metalShaderSource = """
#include <metal_stdlib>
using namespace metal;

struct GlassUniforms {
    float2 res;
    float2 center;
    float4 charRect;
    float4 frameUV;
    float4 prevFrameUV;
    float4 zoom;
    float front;
    float refr;
    float flash;
    float alpha;
    float glassK;
    float fresh;
    float bevel;
    float bevelW;
    float trail;
    float feather;
    float pad0;
    float pad1;
};

struct VertOut {
    float4 position [[position]];
    float2 uv;
};

vertex VertOut glassVert(uint vid [[vertex_id]]) {
    // 全屏大三角形覆盖 NDC [-1, 1]
    float2 pos[3] = {
        float2(-1.0, -1.0),
        float2( 3.0, -1.0),
        float2(-1.0,  3.0)
    };
    VertOut out;
    out.position = float4(pos[vid], 0.0, 1.0);
    out.uv = float2(pos[vid].x * 0.5 + 0.5, 0.5 - pos[vid].y * 0.5);
    return out;
}

static inline float4 sampleFrame(texture2d<float> tChar, sampler smp, float2 localUV, float4 fUV, float feather) {
    if (localUV.x < 0.0 || localUV.y < 0.0 || localUV.x > 1.0 || localUV.y > 1.0) {
        return float4(0.0);
    }
    float2 uv = fUV.xy + localUV * fUV.zw;
    float4 col = tChar.sample(smp, uv);
    // 转为预乘 alpha
    col.rgb *= col.a;
    if (feather > 0.5) {
        float fx = smoothstep(0.0, 0.10, localUV.x) * (1.0 - smoothstep(0.93, 1.0, localUV.x));
        float fy = smoothstep(0.0, 0.04, localUV.y);
        col *= (fx * fy);
    }
    return col;
}

static inline float4 charAt(float2 px, constant GlassUniforms& u, texture2d<float> tChar, sampler smp) {
    float2 t = (px - u.charRect.xy) / max(u.charRect.zw, float2(1.0));
    float4 cur = sampleFrame(tChar, smp, t, u.frameUV, u.feather);
    if (u.trail > 0.01) {
        float4 prev = sampleFrame(tChar, smp, t, u.prevFrameUV, u.feather) * u.trail;
        // cur 覆盖在残影 prev 之上
        cur = cur + prev * (1.0 - cur.a);
    }
    // 轻量柔和投影（在下方 12pt 处采样一次阴影，零 CPU 模糊开销）
    float2 st = (px - float2(0.0, 12.0) - u.charRect.xy) / max(u.charRect.zw, float2(1.0));
    if (st.x >= 0.0 && st.y >= 0.0 && st.x <= 1.0 && st.y <= 1.0) {
        float sa = sampleFrame(tChar, smp, st, u.frameUV, u.feather).a * 0.30;
        float4 sh = float4(0.0, 0.0, 0.0, sa);
        cur = cur + sh * (1.0 - cur.a);
    }
    return cur;
}

static inline float4 charFx(float2 px, constant GlassUniforms& u, texture2d<float> tChar, sampler smp) {
    if (u.zoom.z < 0.002 && u.zoom.w < 0.002) {
        return charAt(px, u, tChar, smp);
    }
    // 空白区域快速裁剪
    float2 margin = u.charRect.zw * 0.25 + float2(40.0);
    if (px.x < u.charRect.x - margin.x || px.y < u.charRect.y - margin.y ||
        px.x > u.charRect.x + u.charRect.z + margin.x || px.y > u.charRect.y + u.charRect.w + margin.y) {
        return float4(0.0);
    }
    float2 c = u.zoom.xy;
    float k = u.zoom.w * 0.03;
    float4 acc = float4(0.0);
    for (int i = 0; i < 12; i++) {
        float t = float(i) / 11.0;
        float2 q = c + (px - c) * (1.0 - u.zoom.z * t);
        if (k > 0.0005) {
            float4 r = charAt(c + (q - c) * (1.0 - k), u, tChar, smp);
            float4 g = charAt(q, u, tChar, smp);
            float4 b = charAt(c + (q - c) * (1.0 + k), u, tChar, smp);
            acc += float4(r.r, g.g, b.b, max(g.a, max(r.a, b.a)));
        } else {
            acc += charAt(q, u, tChar, smp);
        }
    }
    return acc / 12.0;
}

static inline float4 overCol(float4 dst, float3 col, float a) {
    return float4(dst.rgb * (1.0 - a) + col * a, dst.a + a * (1.0 - dst.a));
}

fragment float4 glassFrag(
    VertOut in [[stage_in]],
    constant GlassUniforms& u [[buffer(0)]],
    texture2d<float> uNorm  [[texture(0)]],
    texture2d<float> uCrack [[texture(1)]],
    texture2d<float> uChar  [[texture(2)]],
    texture2d<float> uHalo  [[texture(3)]],
    texture2d<float> uDist  [[texture(4)]],
    sampler smp [[sampler(0)]]
) {
    float2 uv = in.uv;
    float2 px = uv * u.res;
    float dist = length(px - u.center);
    float front = 1.0 - smoothstep(u.front - 70.0, u.front, dist);
    float4 nm = uNorm.sample(smp, uv);
    float m = nm.a * front * u.glassK;
    float4 ck = uCrack.sample(smp, uv) * u.glassK;
    float halo = uHalo.sample(smp, uv).r * u.glassK;

    if (m < 0.002 && halo < 0.002 && ck.r + ck.g + ck.b < 0.002) {
        return charFx(px, u, uChar, smp) * u.alpha;
    }

    float2 tilt = nm.a > 0.004 ? (nm.rg / nm.a * 2.0 - 1.0) : float2(0.0);
    float sheen = nm.a > 0.004 ? (nm.b / nm.a) : 0.0;
    float near = exp(-dist / 260.0);

    float D = uDist.sample(smp, uv).r * 32.0;
    float2 h = float2(1.5) / u.res;
    float2 g = float2(
        uDist.sample(smp, uv + float2(h.x, 0.0)).r - uDist.sample(smp, uv - float2(h.x, 0.0)).r,
        uDist.sample(smp, uv + float2(0.0, h.y)).r - uDist.sample(smp, uv - float2(0.0, h.y)).r
    );
    float2 gdir = length(g) > 1e-5 ? normalize(g) : float2(0.0);
    float bev = 1.0 - clamp(D / u.bevelW, 0.0, 1.0);
    bev = bev * bev * front * u.glassK;

    float2 off = tilt * u.refr * m - gdir * u.bevel * bev;
    float2 disp = tilt * m * 1.2 - gdir * bev * 2.6;
    float4 sR = charFx(px + off + disp, u, uChar, smp);
    float4 sG = charFx(px + off, u, uChar, smp);
    float4 sB = charFx(px + off - disp, u, uChar, smp);
    float4 refr = float4(sR.r, sG.g, sB.b, max(sG.a, max(sR.a, sB.a)));
    float reach = max(m, max(bev, smoothstep(0.0, 0.06, halo)));
    float4 col = mix(charFx(px, u, uChar, smp), refr, reach);

    float2 L2 = normalize(float2(-0.45, -0.75));
    float side = dot(gdir, L2) * bev;
    col = overCol(col, float3(1.0), clamp(side * 0.3, 0.0, 0.3));
    col = overCol(col, float3(0.0), clamp(-side * 0.3, 0.0, 0.3));

    float face = dot(tilt, -L2) * m;
    col = overCol(col, face > 0.0 ? float3(1.0) : float3(0.0), clamp(abs(face) * 0.1, 0.0, 0.1));

    col = overCol(col, float3(0.07, 0.09, 0.12), 0.06 * m);
    col = overCol(col, sheen > 0.5 ? float3(1.0) : float3(0.0), abs(sheen - 0.5) * 0.08 * m);

    float cA = uCrack.sample(smp, uv + float2(-1.8, -1.2) / u.res).r * u.glassK;
    float cB = uCrack.sample(smp, uv + float2( 1.8,  1.2) / u.res).r * u.glassK;
    col = overCol(col, float3(1.0, 0.55, 0.25), clamp(cA * (1.0 - ck.r) * 0.4, 0.0, 0.5));
    col = overCol(col, float3(0.3, 0.8, 1.0),  clamp(cB * (1.0 - ck.r) * 0.4, 0.0, 0.5));

    float3 N = normalize(float3(-tilt * 0.85, 1.0));
    float3 H = normalize(normalize(float3(-0.45, -0.75, 0.6)) + float3(0.0, 0.0, 1.0));
    float spec = pow(max(dot(N, H), 0.0), 70.0) * 0.5 + pow(max(dot(N, H), 0.0), 8.0) * 0.05;
    spec *= m * (0.5 + 0.5 * sheen) * (0.25 + 0.75 * near) * (1.0 + u.flash * 1.6);
    spec += u.flash * 0.14 * m * sheen * near;
    col = overCol(col, float3(0.96, 0.98, 1.0), clamp(spec, 0.0, 0.7));

    col = overCol(col, float3(0.93, 0.95, 0.97), clamp(ck.g * 0.8, 0.0, 0.9));

    float shadow = uCrack.sample(smp, uv + float2(1.3, 1.6) / u.res).r * u.glassK;
    col = overCol(col, float3(0.02, 0.03, 0.05), clamp(shadow * (1.0 - ck.r) * 0.45, 0.0, 0.6));
    col = overCol(col, float3(0.97, 0.985, 1.0), clamp((ck.r * 0.92 + ck.b * 0.5) * (1.0 + u.fresh * 0.6), 0.0, 1.0));
    col = overCol(col, float3(0.85, 0.9, 1.0), clamp(halo * (0.1 + u.fresh * 0.5), 0.0, 0.45));

    return col * u.alpha;
}
"""
