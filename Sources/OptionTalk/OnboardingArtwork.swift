import CoreGraphics
import Foundation
import SwiftUI
import simd

/// Time and the seven meter levels are supplied by the onboarding host.
struct OnboardingArtwork: View {
    let stage: Int
    let time: Double
    let levels: [Double]
    let pressed: Bool

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        ArtworkSurface(
            stage: stage,
            time: reduceMotion || !time.isFinite ? 0 : Float(time.truncatingRemainder(dividingBy: 240 * .pi)),
            levels: levels,
            travel: pressed ? 1 : 0,
            dark: colorScheme == .dark,
            scale: displayScale
        )
        .animation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.83), value: pressed)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

private struct ArtworkSurface: View, Animatable {
    let stage: Int
    let time: Float
    let levels: [Double]
    var travel: Double
    let dark: Bool
    let scale: CGFloat

    var animatableData: Double {
        get { travel }
        set { travel = newValue }
    }

    var body: some View {
        Canvas { context, size in
            let height = min(size.height, size.width / 2)
            guard height >= 1, height.isFinite else { return }
            let bounds = CGRect(
                x: (size.width - height * 2) / 2, y: (size.height - height) / 2,
                width: height * 2, height: height
            )
            // Each output pixel resolves four geometry samples. The cap keeps
            // transient memory and per-frame CPU work predictable at any size.
            let rows = Int(min(224, (height * max(1.5, scale)).rounded(.up)))
            let frame = ArtworkScene.frame(
                stage: stage, time: time, levels: levels,
                travel: Float(travel.clamped(to: 0...1.06)), dark: dark, rows: rows
            )
            if let frame {
                context.draw(Image(decorative: frame, scale: 1).interpolation(.high), in: bounds)
            }
        }
    }
}

private typealias Vector = SIMD3<Float>
private typealias Point = SIMD2<Float>
private typealias Rotation = simd_quatf

private extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self {
        min(max(self, range.lowerBound), range.upperBound)
    }
}

private func rotate(_ x: Float = 0, _ y: Float = 0, _ z: Float = 0) -> Rotation {
    Rotation(angle: z, axis: Vector(0, 0, 1)) *
        Rotation(angle: y, axis: Vector(0, 1, 0)) *
        Rotation(angle: x, axis: Vector(1, 0, 0))
}

private struct Pose {
    var center: Vector
    var rotation: Rotation = rotate()

    func point(_ local: Vector) -> Vector {
        center + rotation.act(local)
    }

    func offset(_ local: Vector, rotation child: Rotation = rotate()) -> Pose {
        Pose(center: point(local), rotation: rotation * child)
    }
}

private struct ArtworkMesh {
    struct Vertex {
        let position: Vector
        let normal: Vector
    }

    let vertices: [Vertex]
    let triangles: [SIMD3<Int32>]

    static func grid(rows: Int, columns: Int, vertex: (Int, Int) -> Vertex) -> ArtworkMesh {
        var vertices = [Vertex]()
        var triangles = [SIMD3<Int32>]()
        for row in 0...rows {
            for column in 0...columns {
                vertices.append(vertex(row, column))
                if row < rows, column < columns {
                    let a = Int32(row * (columns + 1) + column)
                    let b = a + Int32(columns + 1)
                    triangles.append(SIMD3(a, a + 1, b))
                    triangles.append(SIMD3(a + 1, b + 1, b))
                }
            }
        }
        return ArtworkMesh(vertices: vertices, triangles: triangles)
    }

    /// The two equator rings separate to form a cylinder while the ends stay round.
    static let capsule = makeCapsule(hemisphereRows: 18, columns: 56)
    static let smallCapsule = makeCapsule(hemisphereRows: 7, columns: 20)

    private static func makeCapsule(hemisphereRows: Int, columns: Int) -> ArtworkMesh {
        grid(rows: hemisphereRows * 2 + 1, columns: columns) { row, column in
            let upper = row > hemisphereRows
            let latitude = Float(row - (upper ? 1 : 0) - hemisphereRows) * .pi / Float(2 * hemisphereRows)
            let longitude = Float(column) * 2 * .pi / Float(columns)
            let normal = Vector(cos(latitude) * cos(longitude), sin(latitude), cos(latitude) * sin(longitude))
            var position = normal
            if row == hemisphereRows || row == hemisphereRows + 1 { position.y = upper ? 0.00001 : -0.00001 }
            return Vertex(position: position, normal: normal)
        }
    }

    static func torus(radius: Float, tube: Float, from start: Float = 0, to end: Float = 2 * .pi) -> ArtworkMesh {
        grid(rows: 72, columns: 16) { row, column in
            let angle = start + (end - start) * Float(row) / 72
            let crossSection = Float(column) * 2 * .pi / 16
            let radial = Vector(cos(angle), sin(angle), 0)
            let normal = radial * cos(crossSection) + Vector(0, 0, sin(crossSection))
            return Vertex(position: radial * radius + normal * tube, normal: normal)
        }
    }

    struct Edge {
        let point: Point
        let normal: Point
    }

    static func roundedRectangle(
        _ x: Float, _ y: Float, corner: Float, halfDepth: Float, bevel: Float, crown: Float = 0
    ) -> ArtworkMesh {
        let centers = [Point(x, y), Point(-x, y), Point(-x, -y), Point(x, -y)]
        var outline = [Edge]()
        for (quadrant, cornerCenter) in centers.enumerated() {
            let center = cornerCenter - SIMD2(copysign(corner, cornerCenter.x), copysign(corner, cornerCenter.y))
            for step in 0...12 {
                let angle = Float(quadrant) * .pi / 2 + Float(step) * .pi / 24
                let normal = Point(cos(angle), sin(angle))
                outline.append(Edge(point: center + normal * corner, normal: normal))
            }
            let nextCorner = centers[(quadrant + 1) % centers.count]
            let nextCenter = nextCorner - Point(copysign(corner, nextCorner.x), copysign(corner, nextCorner.y))
            let angle = Float(quadrant + 1) * .pi / 2
            let normal = Point(cos(angle), sin(angle))
            for step in 1..<8 {
                let side = center + (nextCenter - center) * (Float(step) / 8)
                outline.append(Edge(point: side + normal * corner, normal: normal))
            }
        }
        return bevelOutline(outline, halfDepth: halfDepth, bevel: bevel, crown: crown)
    }

    static func shield(scale: Float, halfDepth: Float, bevel: Float, crown: Float = 0) -> ArtworkMesh {
        // A shallow crown, planar shoulders, and a rounded tapered base.
        let curves: [(Point, Point, Point, Point)] = [
            (Point(0, 0.81), Point(-0.22, 0.81), Point(-0.44, 0.65), Point(-0.60, 0.62)),
            (Point(-0.60, 0.62), Point(-0.76, 0.59), Point(-0.71, 0.07), Point(-0.63, -0.20)),
            (Point(-0.63, -0.20), Point(-0.56, -0.46), Point(-0.17, -0.80), Point(0, -0.80)),
            (Point(0, -0.80), Point(0.17, -0.80), Point(0.56, -0.46), Point(0.63, -0.20)),
            (Point(0.63, -0.20), Point(0.71, 0.07), Point(0.76, 0.59), Point(0.60, 0.62)),
            (Point(0.60, 0.62), Point(0.44, 0.65), Point(0.22, 0.81), Point(0, 0.81))
        ]
        let outline = curves.flatMap { a, b, c, d in
            (0..<12).map { step -> Edge in
                let t = Float(step) / 12
                let s = 1 - t
                let p = a * (s * s * s) + b * (3 * s * s * t) + c * (3 * s * t * t) + d * (t * t * t)
                let tangent = (b - a) * (s * s) + (c - b) * (2 * s * t) + (d - c) * (t * t)
                return Edge(point: p * scale, normal: simd_normalize(Point(tangent.y, -tangent.x)))
            }
        }
        return bevelOutline(outline, halfDepth: halfDepth, bevel: bevel, crown: crown)
    }

    static func bevelOutline(_ outline: [Edge], halfDepth: Float, bevel: Float, crown: Float) -> ArtworkMesh {
        let rings = grid(rows: 17, columns: outline.count) { row, column in
            let edge = outline[column % outline.count]
            let front: Float = row >= 9 ? 1 : -1
            let step = row >= 9 ? row - 9 : 8 - row
            let angle = Float(step) * .pi / 16
            let side = cos(angle)
            let inset = bevel * (1 - side)
            let point = edge.point - edge.normal * inset
            let z = front * (halfDepth - bevel + bevel * sin(angle))
            let normal = Vector(edge.normal.x * side, edge.normal.y * side, front * sin(angle))
            return Vertex(position: Vector(point.x, point.y, z), normal: normal)
        }
        var vertices = rings.vertices
        var triangles = rings.triangles
        let count = Int32(outline.count)
        let firstFront = 17 * (count + 1)
        let backCenter = Int32(vertices.count)
        vertices.append(Vertex(position: Vector(0, 0, -halfDepth), normal: Vector(0, 0, -1)))
        for index in 0..<count {
            triangles.append(SIMD3(backCenter, index, index + 1))
        }
        if crown > 0 {
            let extent = outline.reduce(Point.zero) { extent, edge in
                simd_max(extent, simd_abs(edge.point - edge.normal * bevel))
            }
            let inverseRadius = Point(repeating: 1) / (extent * 0.86)
            let front = grid(rows: 12, columns: outline.count) { row, column in
                let edge = outline[column % outline.count]
                let boundary = edge.point - edge.normal * bevel
                let r = Float(row) / 12
                let point = r * boundary
                let normalized = point * inverseRadius
                let dome = row == 12 ? 0 : max(0, 1 - simd_dot(normalized, normalized))
                let slope = 4 * crown * dome * normalized * inverseRadius
                let normal = simd_normalize(Vector(slope.x, slope.y, 1))
                return Vertex(position: Vector(point.x, point.y, halfDepth + crown * dome * dome), normal: normal)
            }
            let frontStart = Int32(vertices.count)
            vertices.append(contentsOf: front.vertices)
            triangles.append(contentsOf: front.triangles.map { $0 &+ SIMD3(repeating: frontStart) })
        } else {
            let frontCenter = Int32(vertices.count)
            vertices.append(Vertex(position: Vector(0, 0, halfDepth), normal: Vector(0, 0, 1)))
            for index in 0..<count {
                triangles.append(SIMD3(frontCenter, firstFront + index, firstFront + index + 1))
            }
        }
        return ArtworkMesh(vertices: vertices, triangles: triangles)
    }
}

private struct Finish {
    let pigment: Vector
    let polish: Float
    let film: Float

    static let violet = Finish(pigment: Vector(0.25, 0.14, 0.43), polish: 0.86, film: 0.29)
    static let ink = Finish(pigment: Vector(0.11, 0.072, 0.23), polish: 0.49, film: 0.13)
    static let frost = Finish(pigment: Vector(0.64, 0.60, 0.79), polish: 0.49, film: 0.12)
    static let pearl = Finish(pigment: Vector(0.86, 0.79, 0.94), polish: 0.37, film: 0.13)
    static let blue = Finish(pigment: Vector(0.14, 0.34, 0.58), polish: 0.86, film: 0.23)
    static let blush = Finish(pigment: Vector(0.49, 0.23, 0.40), polish: 0.82, film: 0.22)
    static let lilac = Finish(pigment: Vector(0.39, 0.30, 0.60), polish: 0.79, film: 0.27)
    static let silver = Finish(pigment: Vector(0.44, 0.43, 0.64), polish: 0.90, film: 0.20)
    static let porcelain = Finish(pigment: Vector(0.96, 0.87, 0.98), polish: 0.28, film: 0.06)
    static let enamel = Finish(pigment: Vector(0.24, 0.14, 0.45), polish: 0.58, film: 0.19)

    private static let key = simd_normalize(Vector(-0.54, 0.76, 0.66))
    private static let bounce = simd_normalize(Vector(0.58, -0.34, 0.62))
    private static let panelDirection = simd_normalize(Vector(-0.49, 0.68, 0.27))
    private static let panelAcross = simd_normalize(Vector(0.68, 0.49, 0))
    private static let panelAlong = simd_cross(panelDirection, panelAcross)
    private static let rim = simd_normalize(Vector(0.68, 0.36, -0.51))

    func light(_ normal: Vector, view: Vector, facing: Float, dark: Bool) -> Vector {
        let reflection = 2 * facing * normal - view
        let key = max(0, simd_dot(normal, Self.key))
        let bounce = max(0, simd_dot(normal, Self.bounce))
        let ambient: Float = dark ? 0.20 : 0.15
        let diffuse = pigment * (ambient + (0.78 - polish * 0.52) * key + 0.19 * bounce)
        let againstPanel = simd_dot(reflection, Self.panelDirection)
        let panelVisibility = smooth(0.06, 0.42, againstPanel)
        let width = 1 - smooth(0.22, 0.35, abs(simd_dot(reflection, Self.panelAcross)))
        let length = 1 - smooth(0.54, 0.75, abs(simd_dot(reflection, Self.panelAlong)))
        let gloss = polish * polish
        let panel = panelVisibility * width * length
        let softReflection = smooth(0.18, 0.99, againstPanel)
        let rim = smooth(0.66, 0.99, simd_dot(reflection, Self.rim))
        let skylight = smooth(-0.4, 0.9, reflection.y)
        let bounceStrip = smooth(0.32, 0.87, reflection.z) * (1 - smooth(-0.3, 0.02, reflection.y))
        let highlight = (softReflection * (1 - gloss) + panel * gloss) * (0.22 + 1.04 * gloss)
        let glint = Vector(1, 0.95, 1) * highlight
        let softbox = Vector(0.49, 0.65, 1) * (skylight * (0.06 + 0.20 * polish))
        let side = Vector(0.97, 0.42, 0.69) * (rim * 0.60 * polish)
        let reflectedFloor = Vector(0.10, 0.22, 0.73) * (bounceStrip * 0.49 * polish)
        let grazing = 1 - smooth(0.02, 0.66, facing)
        let interference = Vector(
            0.52 + 0.46 * reflection.x,
            0.52 + 0.44 * reflection.y,
            0.74 - 0.24 * reflection.x
        )
        let edge = interference * (film * grazing * (0.54 + 0.46 * max(0, normal.y)))
        let lit = diffuse + glint + softbox + side + reflectedFloor + edge
        // Soft shoulder for bright reflections, with an inexpensive display transfer.
        let compressed = lit / (Vector(repeating: 1) + lit * 0.20)
        return Vector(sqrt(compressed.x), sqrt(compressed.y), sqrt(compressed.z)) * 255
    }
}

private func smooth(_ low: Float, _ high: Float, _ value: Float) -> Float {
    let x = ((value - low) / (high - low)).clamped(to: 0...1)
    return x * x * (3 - 2 * x)
}

/// Perspective, depth-tested rasterization. All five scenes share the same studio.
private struct ArtworkRaster {
    private static let camera = Vector(0, 0, 7)

    private struct Projected {
        let screen: Vector
        let color: Vector
        let facing: Float
    }

    let rows: Int
    let width: Int
    let pixelsPerUnit: Float
    let dark: Bool
    private var pixels: [UInt32]
    private var depth: [Float]

    init(rows: Int, dark: Bool) {
        self.rows = rows * 2
        self.width = rows * 4
        self.pixelsPerUnit = Float(self.rows) / 2.36
        self.dark = dark
        self.pixels = [UInt32](repeating: 0, count: self.rows * width)
        self.depth = [Float](repeating: -.infinity, count: self.rows * width)
    }

    mutating func shadow(x: Float = 0, y: Float, radius: Float, strength: Float) {
        let center = screen(Vector(x, y, 0))
        let spreadX = radius * pixelsPerUnit
        let spreadY = 0.165 * pixelsPerUnit
        let ink = dark ? Vector(0.046, 0.021, 0.095) : Vector(0.38, 0.25, 0.58)
        let minY = max(0, Int(center.y - spreadY))
        let maxY = min(rows - 1, Int(center.y + spreadY))
        let minX = max(0, Int(center.x - spreadX))
        let maxX = min(width - 1, Int(center.x + spreadX))
        guard minX <= maxX, minY <= maxY else { return }
        for row in minY...maxY {
            let dy = (Float(row) + 0.5 - center.y) / spreadY
            for column in minX...maxX {
                let dx = (Float(column) + 0.5 - center.x) / spreadX
                let remaining = max(0, 1 - dx * dx - dy * dy)
                let alpha = strength * remaining * remaining * remaining * remaining
                pixels[row * width + column] = pack(ink * (255 * alpha), alpha: UInt32(alpha * 255 + 0.5))
            }
        }
    }

    mutating func draw(
        _ mesh: ArtworkMesh, pose: Pose, finish: Finish,
        scale: Float = 1, extension length: Float = 0
    ) {
        let projected = mesh.vertices.map { vertex in
            let point = vertex.position * scale + Vector(0, copysign(length, vertex.position.y), 0)
            let normal = pose.rotation.act(vertex.normal)
            let world = pose.point(point)
            let view = simd_normalize(Self.camera - world)
            let facing = simd_dot(normal, view)
            return Projected(screen: screen(world), color: finish.light(normal, view: view, facing: facing, dark: dark), facing: facing)
        }
        let width = width
        let rows = rows
        depth.withUnsafeMutableBufferPointer { depth in
            pixels.withUnsafeMutableBufferPointer { pixels in
                for triangle in mesh.triangles {
                    let a = projected[Int(triangle.x)]
                    let b = projected[Int(triangle.y)]
                    let c = projected[Int(triangle.z)]
                    guard max(a.facing, b.facing, c.facing) >= 0 else { continue }
                    Self.rasterize(a, b, c, width: width, rows: rows, pixels: pixels, depth: depth)
                }
            }
        }
    }

    private static func rasterize(
        _ a: Projected, _ b: Projected, _ c: Projected, width: Int, rows: Int,
        pixels: UnsafeMutableBufferPointer<UInt32>, depth: UnsafeMutableBufferPointer<Float>
    ) {
        let ab = b.screen - a.screen
        let ac = c.screen - a.screen
        let area = ab.x * ac.y - ab.y * ac.x
        guard abs(area) > 0.0001 else { return }
        let left = max(0, Int(floor(min(a.screen.x, b.screen.x, c.screen.x))))
        let right = min(width - 1, Int(ceil(max(a.screen.x, b.screen.x, c.screen.x))))
        let top = max(0, Int(floor(min(a.screen.y, b.screen.y, c.screen.y))))
        let bottom = min(rows - 1, Int(ceil(max(a.screen.y, b.screen.y, c.screen.y))))
        guard left <= right, top <= bottom else { return }

        let towardsB = Point(ac.y, -ac.x) / area
        let towardsC = Point(-ab.y, ab.x) / area
        let colorAB = b.color - a.color
        let colorAC = c.color - a.color
        for y in top...bottom {
            let offset = Point(Float(left) + 0.5 - a.screen.x, Float(y) + 0.5 - a.screen.y)
            var u = simd_dot(offset, towardsB)
            var v = simd_dot(offset, towardsC)
            for index in (y * width + left)...(y * width + right) {
                if u >= -0.00001, v >= -0.00001, u + v <= 1.00001 {
                    let z = a.screen.z + ab.z * u + ac.z * v
                    if z > depth[index] {
                        depth[index] = z
                        pixels[index] = pack(a.color + colorAB * u + colorAC * v, alpha: 255)
                    }
                }
                u += towardsB.x
                v += towardsC.x
            }
        }
    }

    private func screen(_ world: Vector) -> Vector {
        let pixelsAtDepth = pixelsPerUnit * (Self.camera.z / (Self.camera.z - world.z))
        return Vector(Float(width) / 2 + world.x * pixelsAtDepth, Float(rows) / 2 - world.y * pixelsAtDepth, world.z)
    }

    func image() -> CGImage? {
        let outputWidth = width / 2
        let outputRows = rows / 2
        var resolved = [UInt32](repeating: 0, count: outputWidth * outputRows)
        for row in 0..<outputRows {
            for column in 0..<outputWidth {
                let i = row * 2 * width + column * 2
                let a = pixels[i]
                let b = pixels[i + 1]
                let c = pixels[i + width]
                let d = pixels[i + width + 1]
                // Average premultiplied BGRA coverage without letting channels carry into each other.
                let redBlue: UInt32 = 0x00ff00ff
                let averageRB = ((a & redBlue) + (b & redBlue) + (c & redBlue) + (d & redBlue) + 0x00020002) >> 2
                let averageAG = (((a >> 8) & redBlue) + ((b >> 8) & redBlue) + ((c >> 8) & redBlue) + ((d >> 8) & redBlue) + 0x00020002) >> 2
                resolved[row * outputWidth + column] = (averageRB & redBlue) | ((averageAG & redBlue) << 8)
            }
        }
        let bytes = resolved.withUnsafeBytes { Data($0) }
        guard let provider = CGDataProvider(data: bytes as CFData),
              let space = CGColorSpace(name: CGColorSpace.sRGB)
        else { return nil }
        let bitmap = CGBitmapInfo.byteOrder32Little.union(CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue))
        return CGImage(
            width: outputWidth, height: outputRows, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: outputWidth * 4,
            space: space, bitmapInfo: bitmap, provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent
        )
    }
}

private func pack(_ color: Vector, alpha: UInt32) -> UInt32 {
    let rgb = SIMD3<UInt32>(simd_clamp(color, Vector.zero, Vector(repeating: Float(alpha))) + 0.5)
    return (alpha << 24) | (rgb.x << 16) | (rgb.y << 8) | rgb.z
}

private enum ArtworkScene {
    private static let keyBase = ArtworkMesh.roundedRectangle(0.70, 0.395, corner: 0.205, halfDepth: 0.129, bevel: 0.083)
    private static let keyTop = ArtworkMesh.roundedRectangle(0.649, 0.352, corner: 0.172, halfDepth: 0.083, bevel: 0.065, crown: 0.042)
    private static let deck = ArtworkMesh.roundedRectangle(1.08, 0.53, corner: 0.30, halfDepth: 0.085, bevel: 0.064)
    private static let deckInset = ArtworkMesh.roundedRectangle(0.95, 0.445, corner: 0.244, halfDepth: 0.068, bevel: 0.051)
    private static let shield = ArtworkMesh.shield(scale: 1.08, halfDepth: 0.15, bevel: 0.095)
    private static let shieldInset = ArtworkMesh.shield(scale: 0.92, halfDepth: 0.078, bevel: 0.07, crown: 0.089)
    private static let globeMeridian = ArtworkMesh.torus(radius: 0.594, tube: 0.019)
    private static let globeLatitude = ArtworkMesh.torus(radius: 0.52, tube: 0.016)
    private static let orbitStart: Float = -2.66
    private static let orbitEnd: Float = 2.90
    private static let planetOrbit = ArtworkMesh.torus(radius: 0.927, tube: 0.059, from: orbitStart, to: orbitEnd)
    private static let medal = ArtworkMesh.roundedRectangle(0.67, 0.67, corner: 0.34, halfDepth: 0.165, bevel: 0.125)
    private static let medalInset = ArtworkMesh.roundedRectangle(0.592, 0.592, corner: 0.281, halfDepth: 0.093, bevel: 0.084, crown: 0.063)
    private static let beads: [Finish] = [.lilac, .blue, .silver, .violet, .lilac, .blush, .silver]

    static func frame(stage: Int, time: Float, levels: [Double], travel: Float, dark: Bool, rows: Int) -> CGImage? {
        var raster = ArtworkRaster(rows: rows, dark: dark)
        switch stage {
        case 1: permissions(time: time, in: &raster)
        case 2: languages(time: time, in: &raster)
        case 3: waveform(time: time, levels: levels, travel: travel, trial: true, in: &raster)
        case 4: complete(time: time, in: &raster)
        default: waveform(time: time, levels: levels, travel: travel, trial: false, in: &raster)
        }
        return raster.image()
    }

    private static func waveform(
        time: Float, levels: [Double], travel: Float, trial: Bool, in raster: inout ArtworkRaster
    ) {
        let bob = 0.043 * sin(time * 1.5)
        let tilt = rotate(-0.73 + 0.04 * sin(time), -0.15 + 0.067 * sin(time * 0.8), -0.10)
        let platform = Pose(center: Vector(-0.025, trial ? -0.56 : -0.44, -0.06), rotation: tilt)
        let key = platform.offset(Vector(0, bob * (1 - travel), (trial ? 0.21 : 0.07) - 0.128 * travel))
        raster.shadow(x: 0.065, y: trial ? -1.04 : -0.94, radius: trial ? 1.38 : 1.07, strength: raster.dark ? 0.64 : 0.24)
        if trial {
            raster.draw(deck, pose: platform, finish: .violet)
            raster.draw(deckInset, pose: platform.offset(Vector(0, 0, 0.056)), finish: .frost)
            for x: Float in [-0.78, 0.78] {
                stroke([Vector(x, -0.13, 0.136), Vector(x, 0.13, 0.136)], radius: 0.017, pose: platform, finish: .ink, in: &raster)
            }
        }
        raster.draw(keyBase, pose: key, finish: trial ? .ink : .violet)
        raster.draw(keyTop, pose: key.offset(Vector(0, 0, 0.094)), finish: trial ? .frost : .pearl)
        let glyphPlane: Float = 0.214
        stroke(
            [Vector(-0.29, 0.105, glyphPlane - 0.008), Vector(-0.16, 0.105, glyphPlane),
             Vector(0.06, -0.107, glyphPlane), Vector(0.27, -0.107, glyphPlane - 0.008)],
            radius: 0.024, pose: key, finish: .ink, in: &raster
        )
        stroke(
            [Vector(0.063, 0.105, glyphPlane), Vector(0.27, 0.105, glyphPlane - 0.008)],
            radius: 0.024, pose: key, finish: .ink, in: &raster
        )

        for (index, finish) in beads.enumerated() {
            let sample = index < levels.count && levels[index].isFinite ? levels[index] : 0
            let level = Float(sample.clamped(to: 0...1))
            let height = level * 0.274
            let x = Float(index - 3) * 0.449
            let center = Vector(x, 0.298 + bob + height + 0.035 * level, 0.075 - abs(x) * 0.028)
            raster.draw(.capsule, pose: Pose(center: center), finish: finish, scale: 0.144, extension: height)
        }
    }

    private static func permissions(time: Float, in raster: inout ArtworkRaster) {
        let pose = Pose(
            center: Vector(-0.025, 0.035 + 0.052 * sin(1.5 * time), 0),
            rotation: rotate(0.12, -0.26 + 0.10 * sin(time), -0.13)
        )
        raster.shadow(x: 0.10, y: -0.94, radius: 1.04, strength: raster.dark ? 0.63 : 0.23)
        raster.draw(shield, pose: pose, finish: .violet)
        raster.draw(shieldInset, pose: pose.offset(Vector(0, 0, 0.093)), finish: .frost)
        let mic = pose.offset(Vector(0, 0, 0.061))
        raster.draw(.capsule, pose: mic.offset(Vector(0, 0.126, 0.178)), finish: .ink, scale: 0.158, extension: 0.136)
        raster.draw(.capsule, pose: mic.offset(Vector(0, 0.153, 0.265)), finish: .blue, scale: 0.114, extension: 0.138)
        for y: Float in [0.094, 0.15, 0.206] {
            stroke([Vector(-0.052, y, 0.37), Vector(0.052, y, 0.37)], radius: 0.012, pose: mic, finish: .ink, in: &raster)
        }
        let yoke: [Vector] = (0...8).map { step in
            let angle = Float(step) * .pi / 8
            return Vector(-cos(angle) * 0.228, -sin(angle) * 0.239 - 0.022, 0.26)
        }
        stroke(yoke, radius: 0.035, pose: mic, finish: .violet, in: &raster)
        stroke([Vector(0, -0.25, 0.239), Vector(0, -0.382, 0.229)], radius: 0.031, pose: mic, finish: .violet, in: &raster)
        stroke([Vector(-0.105, -0.385, 0.231), Vector(0.105, -0.385, 0.231)], radius: 0.029, pose: mic, finish: .violet, in: &raster)
        raster.draw(.capsule, pose: Pose(center: Vector(0.972, 0.37 + 0.07 * sin(time + 0.8), -0.12)), finish: .blush, scale: 0.091)
        raster.draw(.capsule, pose: Pose(center: Vector(1.156, 0.55 + 0.06 * sin(time + 1.5), -0.22)), finish: .lilac, scale: 0.052)
    }

    private static func languages(time: Float, in raster: inout ArtworkRaster) {
        let center = Vector(0, 0.078 + 0.062 * sin(time * 1.25), 0)
        let globe = Pose(center: center, rotation: rotate(0.15, 0.34 + time * 0.30, -0.27))
        let orbit = Pose(center: center, rotation: rotate(0.94 + 0.16 * sin(time * 0.75), -0.24, 0.31))
        raster.shadow(x: 0.065, y: -0.94, radius: 1.16, strength: raster.dark ? 0.61 : 0.22)
        raster.draw(.capsule, pose: globe, finish: .violet, scale: 0.586)
        for angle: Float in [0, .pi / 3, .pi * 2 / 3] {
            raster.draw(globeMeridian, pose: globe.offset(.zero, rotation: rotate(0, angle)), finish: .lilac)
        }
        for y: Float in [-0.282, 0.282] {
            raster.draw(globeLatitude, pose: globe.offset(Vector(0, y, 0), rotation: rotate(.pi / 2)), finish: .lilac)
        }
        raster.draw(planetOrbit, pose: orbit, finish: .silver)
        for (angle, radius, finish) in [(orbitStart, Float(0.110), Finish.blue), (orbitEnd, Float(0.080), Finish.blush)] {
            let point = Vector(cos(angle) * 0.927, sin(angle) * 0.927, 0)
            raster.draw(.capsule, pose: orbit.offset(point), finish: finish, scale: radius)
        }
        raster.draw(
            .capsule, pose: Pose(center: Vector(1.105, 0.66 + 0.07 * sin(time + 1), 0.08)),
            finish: .blush, scale: 0.071
        )
    }

    private static func complete(time: Float, in raster: inout ArtworkRaster) {
        let pose = Pose(
            center: Vector(-0.013, 0.093 + 0.054 * sin(time * 1.4), 0),
            rotation: rotate(-0.16, -0.29 + 0.12 * sin(time * 0.85), -0.15)
        )
        raster.shadow(x: 0.07, y: -0.94, radius: 1.13, strength: raster.dark ? 0.65 : 0.23)
        raster.draw(medal, pose: pose, finish: .silver)
        raster.draw(medalInset, pose: pose.offset(Vector(0, 0, 0.10)), finish: .enamel)
        stroke(
            [Vector(-0.30, 0.018, 0.235), Vector(-0.09, -0.189, 0.248), Vector(0.297, 0.225, 0.225)],
            radius: 0.072, pose: pose, finish: .porcelain, in: &raster
        )
        raster.draw(.capsule, pose: Pose(center: Vector(0.939, 0.57 + 0.065 * sin(time + 0.7), 0.05)), finish: .blush, scale: 0.115)
        raster.draw(.capsule, pose: Pose(center: Vector(1.13, 0.79 + 0.065 * sin(time + 1.4), -0.08)), finish: .lilac, scale: 0.056)
        raster.draw(.capsule, pose: Pose(center: Vector(-0.94, -0.44 + 0.075 * sin(time + 2), -0.13)), finish: .blue, scale: 0.072)
    }

    private static func stroke(_ points: [Vector], radius: Float, pose: Pose, finish: Finish, in raster: inout ArtworkRaster) {
        for (a, b) in zip(points, points.dropFirst()) {
            let direction = b - a
            let rotation = Rotation(from: Vector(0, 1, 0), to: simd_normalize(direction))
            raster.draw(
                .smallCapsule, pose: pose.offset((a + b) * 0.5, rotation: rotation),
                finish: finish, scale: radius, extension: simd_length(direction) * 0.5
            )
        }
    }
}
