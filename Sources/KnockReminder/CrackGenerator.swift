import Foundation
import CoreGraphics

/// 单段裂纹线条
struct CrackSegment {
    let e: Float          // 裂纹前沿走到该距离时显现
    let ax: Float
    let ay: Float
    let bx: Float
    let by: Float
    let width: Float
    let alpha: Float
}

/// 撞击点微碎渣多边形
struct CrushPoly {
    let pts: [(Float, Float)]
    let tx: Float
    let ty: Float
    let sheen: Float
}

/// 撞击点细微裂纹
struct MicroLine {
    let ax: Float
    let ay: Float
    let bx: Float
    let by: Float
    let alpha: Float
}

/// 整张碎玻璃拓扑与贴图数据（全部在后台线程异步生成，零阻塞主线程）
struct CrackNetwork {
    let cx: Float
    let cy: Float
    let maxRadius: Float
    let maxE: Float
    let crushR: Float
    let lines: [CrackSegment]
    let crush: [CrushPoly]
    let micro: [MicroLine]
    let mapWidth: Int
    let mapHeight: Int
    let normRGBA: [UInt8] // rg: 碎片错位法线, b: 碎片光泽, a: 255
    let distRGBA: [UInt8] // r: 到最近裂纹的距离 (0~255 对应 0~32pt)
}

/// 裂纹网、泛洪碎片分割与 Felzenszwalb 欧氏距离场生成器
enum CrackGenerator {
    static let distMax: Float = 32.0
    private static let tau = Float.pi * 2.0

    private static func rand(_ a: Float, _ b: Float) -> Float {
        Float.random(in: a...b)
    }

    private static func clamp(_ v: Float, _ a: Float, _ b: Float) -> Float {
        min(b, max(a, v))
    }

    private struct WalkPt {
        let x: Float
        let y: Float
        let r: Float
    }

    /// 从起点大致沿角度 a 游走直至走出屏幕边缘
    private static func walk(cx: Float, cy: Float, x0: Float, y0: Float, a: Float, W: Float, H: Float) -> [WalkPt] {
        let step: Float = 12
        var x = x0
        var y = y0
        var dir = a
        var pts: [WalkPt] = [WalkPt(x: x, y: y, r: hypot(x - cx, y - cy))]
        pts.reserveCapacity(256)
        while x > -40 && y > -40 && x < W + 40 && y < H + 40 && pts.count < 3000 {
            dir += rand(-0.07, 0.07) + (a - dir) * 0.06
            if Float.random(in: 0..<1) < 0.035 {
                dir += rand(-0.3, 0.3)
            }
            x += cos(dir) * step
            y += sin(dir) * step
            pts.append(WalkPt(x: x, y: y, r: hypot(x - cx, y - cy)))
        }
        return pts
    }

    /// 获取主裂纹上首次到达半径 r 的插值点
    private static func pointAt(_ pts: [WalkPt], r: Float) -> WalkPt? {
        guard let first = pts.first, first.r <= r else { return nil }
        for i in 1..<pts.count {
            if pts[i].r >= r {
                let a = pts[i - 1]
                let b = pts[i]
                let denom = b.r - a.r
                let t = denom != 0 ? (r - a.r) / denom : 0
                return WalkPt(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t, r: r)
            }
        }
        return nil
    }

    /// 生成完整的碎玻璃网络、法线图与精确欧氏距离场
    static func generate(cx: Float, cy: Float, width W: Float, height H: Float) -> CrackNetwork {
        let corners: [(Float, Float)] = [(0, 0), (W, 0), (0, H), (W, H)]
        let R = corners.map { hypot($0.0 - cx, $0.1 - cy) }.max() ?? max(W, H)
        let crushR = rand(12, 18)

        var lines: [CrackSegment] = []
        lines.reserveCapacity(2500)

        // 1. 主裂纹：12~16 条一路裂到屏幕边缘
        let n = 12 + Int.random(in: 0..<5)
        let base = Float.random(in: 0..<tau)
        var angles: [Float] = []
        for i in 0..<n {
            angles.append(base + (Float(i) + rand(-0.3, 0.3)) * tau / Float(n))
        }

        struct Ray { let a: Float; let pts: [WalkPt]; let k: Float }
        var rays: [Ray] = []
        for i in 0..<n {
            let a = angles[i]
            let pts = walk(cx: cx, cy: cy, x0: cx + cos(a) * crushR * 0.6, y0: cy + sin(a) * crushR * 0.6, a: a, W: W, H: H)
            let k = rand(0.78, 1.0)
            rays.append(Ray(a: a, pts: pts, k: k))
            var glint = rand(0.6, 1.0)
            for j in 1..<pts.count {
                if j % 3 == 1 { glint = clamp(glint + rand(-0.35, 0.35), 0.45, 1.0) }
                let p = pts[j - 1]
                let q = pts[j]
                let w = 0.85 + 1.5 * exp(-p.r / 140.0)
                lines.append(CrackSegment(e: p.r / k, ax: p.x, ay: p.y, bx: q.x, by: q.y, width: w, alpha: glint))
            }
        }

        // 2. 分叉裂纹：填充外圈空隙
        for i in 0..<n {
            let ray = rays[i]
            let count = (Float.random(in: 0..<1) < 0.65 ? 1 : 0) + (Float.random(in: 0..<1) < 0.3 ? 1 : 0)
            for _ in 0..<count {
                guard !ray.pts.isEmpty else { continue }
                let idx = min(ray.pts.count - 1, max(0, Int(Float(ray.pts.count) * rand(0.12, 0.55))))
                let p = ray.pts[idx]
                let side = Bool.random() ? -1 : 1
                let nbIdx = (i + side + n) % n
                let nbOffset: Float = (i + side < 0) ? -tau : ((i + side >= n) ? tau : 0)
                let nb = angles[nbIdx] + nbOffset
                let ba = ray.a + (nb - ray.a) * rand(0.35, 0.6)
                let bp = walk(cx: cx, cy: cy, x0: p.x, y0: p.y, a: ba, W: W, H: H)
                var glint = rand(0.5, 0.85)
                for j in 1..<bp.count {
                    if j % 3 == 1 { glint = clamp(glint + rand(-0.3, 0.3), 0.45, 0.9) }
                    lines.append(CrackSegment(e: bp[j - 1].r / ray.k, ax: bp[j - 1].x, ay: bp[j - 1].y, bx: bp[j].x, by: bp[j].y, width: 0.8, alpha: glint))
                }
            }
        }

        // 3. 环裂：撞击点附近两圈 + 外围偶发大弧
        let rings: [(r: Float, p: Float)] = [
            (rand(34, 50), 0.92),
            (rand(90, 135), 0.6),
            (R * rand(0.3, 0.42), 0.2),
        ]
        for ring in rings {
            for i in 0..<n {
                if Float.random(in: 0..<1) > ring.p { continue }
                guard let A = pointAt(rays[i].pts, r: ring.r),
                      let B = pointAt(rays[(i + 1) % n].pts, r: ring.r) else { continue }
                let dx = B.x - A.x
                let dy = B.y - A.y
                let L = max(1, hypot(dx, dy))
                let segs = max(2, Int((L / 30).rounded()))
                let bow = rand(-0.04, 0.04) * L
                let alpha = rand(0.45, 0.85)
                let kMin = min(rays[i].k, rays[(i + 1) % n].k)
                var prevX = A.x
                var prevY = A.y
                for s in 1...segs {
                    let t = Float(s) / Float(segs)
                    let j: Float = (s == segs) ? 0 : (rand(-0.025, 0.025) * L + sin(t * Float.pi) * bow)
                    let curX = A.x + dx * t - (dy / L) * j
                    let curY = A.y + dy * t + (dx / L) * j
                    lines.append(CrackSegment(e: ring.r / kMin, ax: prevX, ay: prevY, bx: curX, by: curY, width: rand(0.85, 1.2), alpha: alpha))
                    prevX = curX
                    prevY = curY
                }
            }
        }

        // 4. 撞击点粉碎区小碎渣与微裂纹
        var crush: [CrushPoly] = []
        for _ in 0..<18 {
            let a = Float.random(in: 0..<tau)
            let r = sqrt(Float.random(in: 0..<1)) * crushR
            let x = cx + cos(a) * r
            let y = cy + sin(a) * r
            let s = crushR * rand(0.25, 0.55)
            let b = Float.random(in: 0..<tau)
            let pts = (0..<3).map { q -> (Float, Float) in
                let ang = b + Float(q) * 2.1 + rand(-0.4, 0.4)
                return (x + cos(ang) * s, y + sin(ang) * s)
            }
            crush.append(CrushPoly(pts: pts, tx: rand(-1, 1), ty: rand(-1, 1), sheen: Float.random(in: 0...1)))
        }

        var micro: [MicroLine] = []
        for _ in 0..<26 {
            let a = Float.random(in: 0..<tau)
            let r = sqrt(Float.random(in: 0..<1)) * crushR * 1.6
            let x = cx + cos(a) * r
            let y = cy + sin(a) * r
            let b = Float.random(in: 0..<tau)
            let l = crushR * rand(0.2, 0.6)
            micro.append(MicroLine(ax: x, ay: y, bx: x + cos(b) * l, by: y + sin(b) * l, alpha: rand(0.3, 0.8)))
        }

        lines.sort { $0.e < $1.e }
        let maxE = lines.last?.e ?? R

        // 5. 光栅化裂纹 → 泛洪填充切分碎片 → 计算法线图与欧氏距离场
        let scale = min(Float(1.0), sqrt(450_000.0 / max(1.0, W * H)))
        let mw = max(16, Int((W * scale).rounded()))
        let mh = max(16, Int((H * scale).rounded()))
        let (normRGBA, distRGBA) = buildShardAndDistanceMaps(
            lines: lines, crush: crush, cx: cx, cy: cy, R: R, mw: mw, mh: mh, scale: scale
        )

        return CrackNetwork(
            cx: cx, cy: cy, maxRadius: R, maxE: maxE, crushR: crushR,
            lines: lines, crush: crush, micro: micro,
            mapWidth: mw, mapHeight: mh, normRGBA: normRGBA, distRGBA: distRGBA
        )
    }

    /// 光栅化裂纹并执行泛洪分割与距离变换
    private static func buildShardAndDistanceMaps(
        lines: [CrackSegment], crush: [CrushPoly],
        cx: Float, cy: Float, R: Float,
        mw: Int, mh: Int, scale: Float
    ) -> ([UInt8], [UInt8]) {
        let N = mw * mh
        var mask = [UInt8](repeating: 0, count: N)

        // 用 CoreGraphics 灰度位图画出裂纹线（坐标系与屏幕一致，原点在左上角）
        mask.withUnsafeMutableBytes { rawBuf in
            if let ctx = CGContext(
                data: rawBuf.baseAddress,
                width: mw, height: mh,
                bitsPerComponent: 8, bytesPerRow: mw,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) {
                ctx.translateBy(x: 0, y: CGFloat(mh))
                ctx.scaleBy(x: 1, y: -1)
                ctx.setStrokeColor(gray: 1.0, alpha: 1.0)
                ctx.setLineWidth(1.8)
                ctx.setLineCap(.round)
                ctx.beginPath()
                for l in lines {
                    ctx.move(to: CGPoint(x: CGFloat(l.ax * scale), y: CGFloat(l.ay * scale)))
                    ctx.addLine(to: CGPoint(x: CGFloat(l.bx * scale), y: CGFloat(l.by * scale)))
                }
                ctx.strokePath()
            }
        }

        // 泛洪填充划分碎片区域
        var lab = [Int32](repeating: -1, count: N)
        for i in 0..<N {
            if mask[i] > 50 { lab[i] = -2 }
        }

        var stack = [Int32](repeating: 0, count: N)
        var regions: [(x: Float, y: Float)] = []
        regions.reserveCapacity(128)

        for i in 0..<N {
            if lab[i] != -1 { continue }
            let id = Int32(regions.count)
            var sp = 0
            var sx: Double = 0
            var sy: Double = 0
            var cnt = 0
            stack[sp] = Int32(i); sp += 1
            lab[i] = id

            while sp > 0 {
                sp -= 1
                let k = Int(stack[sp])
                let kx = k % mw
                let ky = k / mw
                sx += Double(kx)
                sy += Double(ky)
                cnt += 1
                if kx > 0 && lab[k - 1] == -1 { lab[k - 1] = id; stack[sp] = Int32(k - 1); sp += 1 }
                if kx < mw - 1 && lab[k + 1] == -1 { lab[k + 1] = id; stack[sp] = Int32(k + 1); sp += 1 }
                if ky > 0 && lab[k - mw] == -1 { lab[k - mw] = id; stack[sp] = Int32(k - mw); sp += 1 }
                if ky < mh - 1 && lab[k + mw] == -1 { lab[k + mw] = id; stack[sp] = Int32(k + mw); sp += 1 }
            }
            let inv = 1.0 / Double(max(1, cnt)) / Double(scale)
            regions.append((Float(sx * inv), Float(sy * inv)))
        }

        // 计算到最近裂纹的精确欧氏距离场
        let distRGBA = computeDistanceField(lab: lab, w: mw, h: mh, scale: scale)

        // 将裂纹线像素归并到相邻碎片，避免接缝处出现没错位的细缝
        for _ in 0..<4 {
            for i in 0..<N where lab[i] == -2 {
                let ix = i % mw
                if ix > 0 && lab[i - 1] >= 0 { lab[i] = lab[i - 1] }
                else if i >= mw && lab[i - mw] >= 0 { lab[i] = lab[i - mw] }
                else if ix < mw - 1 && lab[i + 1] >= 0 { lab[i] = lab[i + 1] }
                else if i + mw < N && lab[i + mw] >= 0 { lab[i] = lab[i + mw] }
            }
        }

        // 每块碎片分配倾斜方向与光泽度
        let colors: [(UInt8, UInt8, UInt8)] = regions.map { r in
            let d = hypot(r.x - cx, r.y - cy)
            let a = atan2(cy - r.y, cx - r.x) + rand(-0.45, 0.45)
            let mag = (0.2 + 0.8 * exp(-d / max(1.0, 0.22 * R))) * rand(0.7, 1.0)
            let cr = UInt8(clamp((128.0 + 127.0 * cos(a) * mag).rounded(), 0, 255))
            let cg = UInt8(clamp((128.0 + 127.0 * sin(a) * mag).rounded(), 0, 255))
            let cb = UInt8.random(in: 0...255)
            return (cr, cg, cb)
        }

        var normRGBA = [UInt8](repeating: 0, count: N * 4)
        for i in 0..<N {
            let id = Int(lab[i])
            if id >= 0 {
                let c = colors[id]
                let o = i * 4
                normRGBA[o] = c.0
                normRGBA[o + 1] = c.1
                normRGBA[o + 2] = c.2
                normRGBA[o + 3] = 255
            }
        }

        // 将撞击点的小碎渣绘制到法线图最顶层
        normRGBA.withUnsafeMutableBytes { rawBuf in
            if let ctx = CGContext(
                data: rawBuf.baseAddress,
                width: mw, height: mh,
                bitsPerComponent: 8, bytesPerRow: mw * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) {
                ctx.translateBy(x: 0, y: CGFloat(mh))
                ctx.scaleBy(x: 1, y: -1)
                for poly in crush {
                    let r = CGFloat(poly.tx * 0.5 + 0.5)
                    let g = CGFloat(poly.ty * 0.5 + 0.5)
                    let b = CGFloat(poly.sheen)
                    ctx.setFillColor(red: r, green: g, blue: b, alpha: 1.0)
                    ctx.beginPath()
                    for (idx, p) in poly.pts.enumerated() {
                        let pt = CGPoint(x: CGFloat(p.0 * scale), y: CGFloat(p.1 * scale))
                        if idx == 0 { ctx.move(to: pt) } else { ctx.addLine(to: pt) }
                    }
                    ctx.closePath()
                    ctx.fillPath()
                }
            }
        }

        return (normRGBA, distRGBA)
    }

    /// Felzenszwalb 一维平方距离变换
    private static func edt1d(_ f: [Double], n: Int, d: inout [Double], v: inout [Int], z: inout [Double]) {
        var k = 0
        v[0] = 0
        z[0] = -Double.infinity
        z[1] = Double.infinity
        for q in 1..<n {
            var s = ((f[q] + Double(q * q)) - (f[v[k]] + Double(v[k] * v[k]))) / Double(2 * q - 2 * v[k])
            while s <= z[k] {
                k -= 1
                s = ((f[q] + Double(q * q)) - (f[v[k]] + Double(v[k] * v[k]))) / Double(2 * q - 2 * v[k])
            }
            k += 1
            v[k] = q
            z[k] = s
            z[k + 1] = Double.infinity
        }
        k = 0
        for q in 0..<n {
            while z[k + 1] < Double(q) { k += 1 }
            let diff = Double(q - v[k])
            d[q] = diff * diff + f[v[k]]
        }
    }

    /// 二维欧氏距离场（按列 + 按行两遍一维变换）
    private static func computeDistanceField(lab: [Int32], w: Int, h: Int, scale: Float) -> [UInt8] {
        let N = w * h
        let inf = 1e12
        var g = [Double](repeating: inf, count: N)
        for i in 0..<N where lab[i] == -2 { g[i] = 0 }

        let maxDim = max(w, h)
        var f = [Double](repeating: 0, count: maxDim)
        var d = [Double](repeating: 0, count: maxDim)
        var v = [Int](repeating: 0, count: maxDim)
        var z = [Double](repeating: 0, count: maxDim + 1)

        for x in 0..<w {
            for y in 0..<h { f[y] = g[y * w + x] }
            edt1d(f, n: h, d: &d, v: &v, z: &z)
            for y in 0..<h { g[y * w + x] = d[y] }
        }
        for y in 0..<h {
            let row = y * w
            for x in 0..<w { f[x] = g[row + x] }
            edt1d(f, n: w, d: &d, v: &v, z: &z)
            for x in 0..<w { g[row + x] = d[x] }
        }

        var out = [UInt8](repeating: 255, count: N * 4)
        let invScale = 1.0 / Double(scale)
        let maxD = Double(distMax)
        for i in 0..<N {
            let px = min(maxD, sqrt(g[i]) * invScale)
            let val = UInt8(min(255, max(0, Int((px / maxD * 255.0).rounded()))))
            let o = i * 4
            out[o] = val
            out[o + 1] = val
            out[o + 2] = val
            out[o + 3] = 255
        }
        return out
    }
}
