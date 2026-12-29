import Foundation
import MetalKit

/// Keep the HUD at the native UIKit resolution. Only the 3D drawable changes.
/// The four linear scales are spaced 1/8 apart. The asymmetric thresholds and
/// settling windows protect against resolution pumping on short-lived spikes.
struct DriveRenderBudget {
    private var target = 60
    private var minimumLevel = 0
    private var level = 0
    private var measured = 0
    private var pressured = 0
    private var headroom = 0

    var scale: CGFloat { 1 - CGFloat(level) / 8 }

    mutating func configure(framesPerSecond: Int, constrained: Bool) {
        let rate = framesPerSecond > 30 ? 60 : 30
        let floor = constrained ? 2 : 0
        guard rate != target || floor != minimumLevel else { return }
        target = rate
        minimumLevel = floor
        level = max(floor, level)
        reset()
    }

    mutating func record(seconds: Double, missed: Bool = false) {
        // CPU-only runs, dropped drawables and some simulators have no timestamps.
        guard missed || (seconds.isFinite && seconds > 0) else { return }
        measured += 1
        let fraction = seconds * Double(target)
        if missed || fraction > 0.91 {
            pressured += 1
            headroom = 0
        } else if fraction < 0.54 {
            headroom += 1
        } else {
            headroom = 0
        }
        // Require several sustained good windows before increasing resolution.
        if headroom >= 3 * target {
            level = max(minimumLevel, level - 1)
            reset()
        } else if measured >= target / 2 {
            if pressured * 3 >= measured {
                level = min(3, level + 1)
                reset()
            } else {
                measured = 0
                pressured = 0
            }
        }
    }

    private mutating func reset() {
        measured = 0
        pressured = 0
        headroom = 0
    }
}

/// Never queue a third stale frame behind two pending presents. Completion may
/// run on a Metal thread, so all state (including upload errors) is locked.
final class DriveFrameGate: @unchecked Sendable {
    enum Admission { case admitted, busy, failed }

    private let lock = NSLock()
    private var inFlight = 0
    private var failed = false
    private var budget = DriveRenderBudget()

    func scale(framesPerSecond: Int, constrained: Bool) -> CGFloat {
        lock.lock()
        defer { lock.unlock() }
        budget.configure(framesPerSecond: framesPerSecond, constrained: constrained)
        return budget.scale
    }

    func acquire() -> Admission {
        lock.lock()
        defer { lock.unlock() }
        if failed { return .failed }
        guard inFlight < 2 else {
            budget.record(seconds: 0, missed: true)
            return .busy
        }
        inFlight += 1
        return .admitted
    }

    func release(failed: Bool = false, gpuSeconds: Double = 0) {
        lock.lock()
        defer { lock.unlock() }
        precondition(inFlight > 0)
        inFlight -= 1
        if failed { self.failed = true }
        else { budget.record(seconds: gpuSeconds) }
    }

    func observeUpload(_ command: MTLCommandBuffer) {
        command.addCompletedHandler { [self] completed in
            if completed.status == .error {
                lock.lock()
                failed = true
                lock.unlock()
            }
        }
    }
}

/// Resources belong to one game session. The view and its delegate are owned by
/// the caller. No timer, display link or command buffer is retained here.
@MainActor
final class DriveRenderer {
    // Metal object references are shared only after uploads have been
    // submitted. No CPU code writes a submitted mesh or texture again.
    private struct Mesh: @unchecked Sendable {
        let buffer: MTLBuffer
        let indexOffset: Int
        let count: Int
        let opaqueCount: Int
    }

    private struct Section {
        let low, high: Float
        let from, end: Int
    }

    // An MTKView is never transferred to the worker. Only the device,
    // immutable GPU resources and read-only mapped files cross isolation.
    private struct Hardware: @unchecked Sendable {
        let device: MTLDevice
    }

    private final class Scene: @unchecked Sendable {
        let resources: URL
        let sections: [[Section]]
        let otherDrivers: [Mesh]
        let queue: MTLCommandQueue
        let pipeline: MTLRenderPipelineState
        let depth: MTLDepthStencilState
        let glassPipeline: MTLRenderPipelineState
        let glassDepth: MTLDepthStencilState
        let samples: Int
        let meshes: [Mesh]
        let textures: [MTLTexture]
        let status = DriveFrameGate()

        init?(device: MTLDevice, resources: URL) {
            self.resources = resources
            guard !Task.isCancelled,
                  let queue = device.makeCommandQueue(),
                  let library = device.makeDefaultLibrary(),
                  let vertex = library.makeFunction(name: "driveVertex"),
                  let fragment = library.makeFunction(name: "driveFragment") else { return nil }

            let samples = device.supportsTextureSampleCount(4) ? 4 : 1
            let configuration = MTLRenderPipelineDescriptor()
            configuration.label = "Spector Drive"
            configuration.vertexFunction = vertex
            configuration.fragmentFunction = fragment
            configuration.colorAttachments[0].pixelFormat = .bgra8Unorm
            configuration.depthAttachmentPixelFormat = .depth32Float
            configuration.rasterSampleCount = samples
            let depth = MTLDepthStencilDescriptor()
            depth.depthCompareFunction = .lessEqual
            depth.isDepthWriteEnabled = true
            guard !Task.isCancelled, let pipeline = try? device.makeRenderPipelineState(descriptor: configuration),
                  let depthState = device.makeDepthStencilState(descriptor: depth) else { return nil }

            // Draw the tinted far panes first and the near glass last. Opaque
            // seats, pillars, reflectors and brake elements still occlude them.
            configuration.label = "Comfort glazing"
            guard let blend = configuration.colorAttachments[0] else { return nil }
            blend.isBlendingEnabled = true
            blend.sourceRGBBlendFactor = .sourceAlpha
            blend.destinationRGBBlendFactor = .oneMinusSourceAlpha
            blend.sourceAlphaBlendFactor = .one
            blend.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            depth.isDepthWriteEnabled = false
            guard !Task.isCancelled, let glazing = try? device.makeRenderPipelineState(descriptor: configuration),
                  let glassDepth = device.makeDepthStencilState(descriptor: depth) else { return nil }

            var meshes: [Mesh] = []
            for name in ["road", "oasis", "canyon"] {
                guard !Task.isCancelled else { return nil }
                let part: Mesh? = autoreleasepool {
                    guard let data = DriveRenderer.asset(name, "bin", in: resources) else { return nil }
                    return DriveRenderer.mesh(data, name: name, on: device)
                }
                guard let mesh = part else { return nil }
                meshes.append(mesh)
            }
            var ranges: [[Section]] = []
            for (i, name) in ["road", "oasis", "canyon"].enumerated() {
                guard let raw = DriveRenderer.asset(name, "runs", in: resources),
                      let parsed = DriveRenderer.sections(raw, expected: meshes[i].count) else { return nil }
                ranges.append(parsed)
            }
            guard !Task.isCancelled, let rawTraffic = DriveRenderer.asset("traffic", "bin", in: resources),
                  let traffic = DriveRenderer.trafficMeshes(rawTraffic, device: device) else { return nil }
            self.sections = ranges
            self.otherDrivers = traffic
            // The sky covers only remaining far-depth samples, after opaque geometry.
            var sky = Data()
            let vertices: [Float] = [
                -1,-1,0, 0,0,1, 0,0,0, 30,0,0,
                 3,-1,0, 0,0,1, 0,0,0, 30,0,0,
                -1, 3,0, 0,0,1, 0,0,0, 30,0,0
            ]
            [UInt32(3),3].withUnsafeBytes { sky.append(contentsOf: $0) }
            vertices.withUnsafeBytes { sky.append(contentsOf: $0) }
            [UInt32(0),1,2].withUnsafeBytes { sky.append(contentsOf: $0) }
            guard let background = DriveRenderer.mesh(sky, name: "sky", on: device) else { return nil }
            meshes.append(background)

            // All uploads precede the first frame on the same serial command queue.
            // Metal releases the temporary staging buffers once the blit completes.
            guard let upload = queue.makeCommandBuffer(),
                  let blit = upload.makeBlitCommandEncoder() else { return nil }
            upload.label = "Drive texture upload"
            var textures: [MTLTexture] = []
            let textureSpecs = [
                ("noise", 640, 640), ("shade", 1024, 8192),
                ("logo", 1640, 244), ("sign", 1024, 512),
                ("reflection", 512, 4096), ("stone", 640, 640)
            ]
            for (name, width, height) in textureSpecs {
                guard !Task.isCancelled,
                      let texture = DriveRenderer.texture(name, width, height, in: resources, on: device, via: blit) else {
                    blit.endEncoding()
                    return nil
                }
                textures.append(texture)
            }
            blit.endEncoding()

            guard !Task.isCancelled else { return nil }
            self.queue = queue
            self.pipeline = pipeline
            self.glassPipeline = glazing
            self.glassDepth = glassDepth
            self.depth = depthState
            self.samples = samples
            self.meshes = meshes
            self.textures = textures
            status.observeUpload(upload)
            upload.commit()
        }
    }

    /// Serial resource work bounds peak allocations when switching cars or
    /// closing and reopening the game quickly. Actor calls inherit cancellation.
    private actor Loader {
        func scene(_ hardware: Hardware, resources: URL) -> Scene? {
            guard !Task.isCancelled else { return nil }
            return autoreleasepool { Scene(device: hardware.device, resources: resources) }
        }

        func vehicle(in scene: Scene, model: DriveVehicle) -> Mesh? {
            guard !Task.isCancelled else { return nil }
            return autoreleasepool {
                // Release the mapped fleet after the selected model is decoded.
                // Comfort uses its own stream and is never resident alongside a
                // second model except while a replacement is being validated.
                let decoded: Data?
                if model == .comfort {
                    decoded = DriveRenderer.asset("car", "bin", in: scene.resources)
                } else {
                    guard let fleet = DriveRenderer.asset("fleet", "sdf", in: scene.resources) else { return nil }
                    decoded = DriveRenderer.vehicleData(fleet, model: model)
                }
                guard let data = decoded, !Task.isCancelled else { return nil }
                return DriveRenderer.mesh(data, name: "car", on: scene.queue.device)
            }
        }
    }

    private static let loader = Loader()
    private let scene: Scene
    private var revision: UInt = 0
    private var vehicle: Mesh?
    private(set) var selectedModel: DriveVehicle = .comfort

    private init(scene: Scene) { self.scene = scene }

    /// Compile pipelines, verify indices and stage uploads away from UIKit.
    /// Bind the view only after the requested vehicle has also been decoded.
    static func prepare(in view: MTKView, model: DriveVehicle,
                        resources: URL? = DriveAssets.defaultDirectory) async -> DriveRenderer? {
        guard !Task.isCancelled, let resources, resources.isFileURL,
              let device = view.device ?? MTLCreateSystemDefaultDevice(),
              let scene = await loader.scene(Hardware(device: device), resources: resources),
              !Task.isCancelled else { return nil }
        let renderer = DriveRenderer(scene: scene)
        guard await renderer.select(model), !Task.isCancelled else { return nil }
        if view.device !== device { view.device = device }
        view.framebufferOnly = true
        view.colorPixelFormat = .bgra8Unorm
        view.depthStencilPixelFormat = .depth32Float
        #if !targetEnvironment(simulator) && !targetEnvironment(macCatalyst)
        view.depthStencilStorageMode = .memoryless
        #endif
        view.sampleCount = scene.samples
        view.clearDepth = 1
        return renderer
    }

    /// Keep the previous vehicle valid until a replacement passes validation.
    /// A late decode cannot overwrite the result of a more recent selection.
    func select(_ model: DriveVehicle) async -> Bool {
        guard !Task.isCancelled else { return false }
        revision &+= 1
        let ticket = revision
        if model == selectedModel, vehicle != nil { return true }
        guard let mesh = await Self.loader.vehicle(in: scene, model: model),
              ticket == revision, !Task.isCancelled else { return false }
        vehicle = mesh
        selectedModel = model
        return true
    }

    nonisolated static func asset(_ name: String, _ ext: String,
                                  in resources: URL? = DriveAssets.defaultDirectory) -> Data? {
        guard let resources, resources.isFileURL, !name.contains("/"), !ext.contains("/") else { return nil }
        let url = resources.appendingPathComponent(name + "." + ext)
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        guard ext == "bin", name != "traffic" else { return data }
        guard data.count >= 12, data.count <= 32 * 1024 * 1024 else { return nil }
        var decoded = Data(count: data.count - 4)
        let valid = decoded.withUnsafeMutableBytes { (dst: UnsafeMutableRawBufferPointer) in
            data.withUnsafeBytes { (src: UnsafeRawBufferPointer) in
                sd_decode_asset(src.baseAddress, src.count, dst.baseAddress, dst.count,
                                0) == 1
            }
        }
        return valid ? decoded : nil
    }

    // Only the active imported vehicle has a resident Metal buffer. Previous
    // GPU submissions keep their own buffers alive until rendering completes.
    nonisolated static func vehicleData(_ fleet: Data, model: DriveVehicle) -> Data? {
        fleet.withUnsafeBytes { (source: UnsafeRawBufferPointer) -> Data? in
            let id = Int32(model.rawValue)
            let size = sd_vehicle(source.baseAddress, source.count, id, nil, 0)
            guard size > 0 else { return nil }
            var output = Data(count: size)
            let valid = output.withUnsafeMutableBytes { (dst: UnsafeMutableRawBufferPointer) in
                sd_vehicle(source.baseAddress, source.count, id, dst.baseAddress, dst.count) == size
            }
            return valid ? output : nil
        }
    }

    private nonisolated static func sections(_ data: Data, expected: Int) -> [Section]? {
        guard data.count >= 16 else { return nil }
        return data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> [Section]? in
            let n = Int(raw.loadUnaligned(as: UInt32.self))
            guard n <= 128, data.count == 4 + 12*n else { return nil }
            var start = 0
            var result: [Section] = []
            for i in 0..<n {
                let offset = 4 + i*12
                let low = raw.loadUnaligned(fromByteOffset: offset, as: Float.self)
                let high = raw.loadUnaligned(fromByteOffset: offset+4, as: Float.self)
                let count = Int(raw.loadUnaligned(fromByteOffset: offset+8, as: UInt32.self))
                guard low.isFinite, high.isFinite, low <= high, count > 0,
                      count.isMultiple(of: 3), start+count <= expected else { return nil }
                result.append(Section(low: low, high: high, from: start, end: start+count))
                start += count
            }
            return start == expected ? result : nil
        }
    }

    private nonisolated static func trafficMeshes(_ data: Data, device: MTLDevice) -> [Mesh]? {
        guard data.count < 8*1024*1024 else { return nil }
        var list: [Mesh] = []
        var cursor = 0
        for _ in 0..<8 {
            guard cursor+8 <= data.count else { return nil }
            let end = data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> Int in
                let v = Int(raw.loadUnaligned(fromByteOffset: cursor, as: UInt32.self))
                let i = Int(raw.loadUnaligned(fromByteOffset: cursor+4, as: UInt32.self))
                return cursor + 8 + v * 48 + i * 4
            }
            guard end <= data.count,
                  let part = mesh(data.subdata(in: cursor..<end), name: "traffic", on: device) else { return nil }
            list.append(part)
            cursor = end
        }
        return cursor == data.count ? list : nil
    }

    private nonisolated static func mesh(_ data: Data, name: String, on device: MTLDevice) -> Mesh? {
        // Little-endian UInt32 counts, 12 tightly packed floats per vertex, UInt32 indices.
        // The header is stripped to bind the first float at offset zero.
        guard !Task.isCancelled, data.count >= 8 else { return nil }
        return data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> Mesh? in
            let vertexCount = raw.loadUnaligned(as: UInt32.self)
            let indexCount = Int(raw.loadUnaligned(fromByteOffset: 4, as: UInt32.self))
            let vertexBytes = Int(vertexCount) * 48
            guard vertexCount >= 3, indexCount > 0, indexCount.isMultiple(of: 3),
                  raw.count == 8 + vertexBytes + indexCount * 4,
                  raw.count - 8 <= device.maxBufferLength,
                  let base = raw.baseAddress else { return nil }
            // Reject malformed indices before a shader can read outside the mesh.
            // Validate in chunks so cancellation does not have to wait for
            // a million index reads in an unoptimized development build.
            let start = 8 + vertexBytes
            for first in stride(from: 0, to: indexCount, by: 16_384) {
                let count = min(16_384, indexCount - first)
                guard !Task.isCancelled,
                      sd_indices_valid(base.advanced(by: start + first * 4), count * 4, vertexCount) == 1
                else { return nil }
            }
            guard let buffer = device.makeBuffer(bytes: base.advanced(by: 8),
                                                 length: raw.count - 8,
                                                 options: .storageModeShared) else { return nil }
            buffer.label = name
            let opaque = name == "car" ? Int(sd_opaque_indices(base, raw.count)) : indexCount
            guard opaque > 0, opaque <= indexCount, opaque.isMultiple(of: 3) else { return nil }
            return Mesh(buffer: buffer, indexOffset: vertexBytes, count: indexCount, opaqueCount: opaque)
        }
    }

    private nonisolated static func texture(_ name: String, _ width: Int, _ height: Int, in directory: URL,
                                on device: MTLDevice, via blit: MTLBlitCommandEncoder) -> MTLTexture? {
        let shadow = name == "shade"
        let rowBytes = width * (shadow ? 1 : 4)
        let pitch = (rowBytes + 255) & ~255
        guard let data = asset(name, shadow ? "rg" : "rgba", in: directory),
              data.count == rowBytes * height,
              let staging = device.makeBuffer(length: pitch * height,
                                              options: .storageModeShared) else { return nil }
        let copied = data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> Bool in
            guard let base = bytes.baseAddress else { return false }
            let dst = staging.contents()
            if rowBytes == pitch {
                dst.copyMemory(from: base, byteCount: bytes.count)
            } else {
                for y in 0..<height {
                    dst.advanced(by: y * pitch).copyMemory(from: base.advanced(by: y * rowBytes),
                                                          byteCount: rowBytes)
                }
            }
            return true
        }
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: shadow ? .r8Unorm : .rgba8Unorm,
            width: width, height: height, mipmapped: !shadow
        )
        desc.storageMode = .private
        desc.usage = .shaderRead
        guard copied, let texture = device.makeTexture(descriptor: desc) else { return nil }
        texture.label = name
        blit.copy(from: staging, sourceOffset: 0, sourceBytesPerRow: pitch,
                  sourceBytesPerImage: 0, sourceSize: MTLSize(width: width, height: height, depth: 1),
                  to: texture, destinationSlice: 0, destinationLevel: 0,
                  destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
        if !shadow { blit.generateMipmaps(for: texture) }
        return texture
    }

    /// Called before asking MTKView for the next descriptor/drawable. Never
    /// change the display scale of the controls or the camera's projection.
    func adjustDrawable(in view: MTKView, constrained: Bool) {
        let bounds = view.bounds
        guard bounds.width > 0, bounds.height > 0 else { return }
        let scale = min(2, view.contentScaleFactor) * scene.status.scale(
            framesPerSecond: view.preferredFramesPerSecond, constrained: constrained)
        let size = CGSize(width: max(1, (bounds.width * scale).rounded()),
                          height: max(1, (bounds.height * scale).rounded()))
        if view.drawableSize != size { view.drawableSize = size }
    }

    /// Returns false on invalid bindings, failed encoding, or an earlier GPU error.
    /// An unavailable drawable during resizing or backgrounding is transient.
    @discardableResult
    func render(in view: MTKView, uniforms: [SIMD4<Float>], model: DriveVehicle = .comfort,
                traffic: [RoadUser] = []) -> Bool {
        guard Self.valid(uniforms, traffic), view.device === scene.queue.device,
              view.sampleCount == scene.samples, view.colorPixelFormat == .bgra8Unorm,
              view.depthStencilPixelFormat == .depth32Float else { return false }
        // SwiftUI may publish a new choice just before updateUIView pauses
        // the display link. Never draw an old mesh with a new wheelbase.
        guard selectedModel == model else { return true }
        let status = scene.status
        switch status.acquire() {
        case .failed: return false
        case .busy: return true
        case .admitted: break
        }
        var submitted = false
        defer { if !submitted { status.release() } }
        guard view.drawableSize.width > 0, view.drawableSize.height > 0,
              let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable else {
            return true
        }
        guard let command = encodeValidated(pass: pass, uniforms: uniforms, traffic: traffic) else { return false }
        command.present(drawable)
        command.addCompletedHandler { completed in
            status.release(failed: completed.status == .error,
                           gpuSeconds: completed.gpuEndTime - completed.gpuStartTime)
        }
        submitted = true
        command.commit()
        return true
    }

    private static func valid(_ uniforms: [SIMD4<Float>], _ traffic: [RoadUser]) -> Bool {
        func finite(_ v: SIMD4<Float>) -> Bool {
            v.x.isFinite && v.y.isFinite && v.z.isFinite && v.w.isFinite
        }
        return uniforms.count == 7 && traffic.count <= Int(SD_CAP) &&
              traffic.allSatisfy({ (0...3).contains($0.slot) && (0...7).contains($0.tint)
                  && finite($0.pose) && finite($0.lamps) && finite($0.chassis) }) &&
              uniforms.allSatisfy({ finite($0) })
    }

    #if DEBUG
    /// Hosted tests supply a render target instead of an on-screen drawable.
    /// The test appends a readback, then commits on the game's own queue.
    func encodeOffscreen(pass: MTLRenderPassDescriptor, uniforms: [SIMD4<Float>],
                         traffic: [RoadUser]) -> MTLCommandBuffer? {
        guard Self.valid(uniforms, traffic) else { return nil }
        return encodeValidated(pass: pass, uniforms: uniforms, traffic: traffic)
    }
    #endif

    private func encodeValidated(pass: MTLRenderPassDescriptor, uniforms: [SIMD4<Float>],
                                 traffic: [RoadUser]) -> MTLCommandBuffer? {
        guard let body = vehicle, pass.depthAttachment.texture != nil else { return nil }
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.clearDepth = 1
        pass.depthAttachment.storeAction = .dontCare
        guard let command = scene.queue.makeCommandBuffer(),
              let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return nil }
        encoder.setRenderPipelineState(scene.pipeline)
        encoder.setDepthStencilState(scene.depth)
        encoder.setCullMode(.none)
        var values = uniforms
        values[0].w = Float(selectedModel.rawValue)
        values[1].w = -Float(traffic.count)
        // Each setBytes call snapshots its argument before returning. No
        // mutable CPU buffer is shared with previously submitted GPU work.
        func bind(_ vectors: [SIMD4<Float>]) {
            vectors.withUnsafeBytes { bytes in
                if let base = bytes.baseAddress {
                    encoder.setVertexBytes(base, length: bytes.count, index: 1)
                    encoder.setFragmentBytes(base, length: bytes.count, index: 1)
                }
            }
        }
        // Fixed capacity allows the compiler to use stack memory. The GPU
        // reads only the prefix indicated by the signed car count.
        withUnsafeTemporaryAllocation(of: SIMD4<Float>.self, capacity: Int(SD_CAP)) { shadows in
            guard let base = shadows.baseAddress else { return }
            if traffic.isEmpty { base.initialize(to: .zero) }
            for (index, car) in traffic.enumerated() {
                base.advanced(by: index).initialize(to: car.pose)
            }
            encoder.setFragmentBytes(base, length: max(1, traffic.count) * MemoryLayout<SIMD4<Float>>.stride, index: 2)
        }
        bind(values)
        for (index, texture) in scene.textures.enumerated() {
            encoder.setFragmentTexture(texture, index: index)
        }
        let looking = values[1].y
        let narrow = values[2].w < 1.24
        let low = values[0].y - ((looking > 0.84 && narrow) ? 55 : 478)
        let high = values[0].y + ((looking < -0.84 && narrow) ? 55 : 478)
        func opaque(_ mesh: Mesh, from start: Int = 0, to end: Int? = nil) {
            encoder.setVertexBuffer(mesh.buffer, offset: 0, index: 0)
            encoder.drawIndexedPrimitives(type: .triangle, indexCount: (end ?? mesh.opaqueCount) - start,
                                          indexType: .uint32, indexBuffer: mesh.buffer,
                                          indexBufferOffset: mesh.indexOffset + 4*start)
        }
        opaque(body)
        for (index, bins) in scene.sections.enumerated() {
            guard let first = bins.first(where: { $0.low < high && $0.high > low }),
                  let last = bins.last(where: { $0.low < high && $0.high > low }) else { continue }
            opaque(scene.meshes[index], from: first.from, to: last.end)
        }
        if !traffic.isEmpty {
            var other = values
            for car in traffic {
                other[0].w = Float(car.slot)
                other[1].w = Float(1+car.tint)
                other[4] = car.pose
                other[5] = car.lamps
                other[6] = car.chassis
                bind(other)
                opaque(scene.otherDrivers[car.slot + (car.distant ? 4 : 0)])
            }
            bind(values)
        }
        // Far depth covers just the sky pixels left by the opaque passes.
        opaque(scene.meshes[scene.sections.count])
        if body.opaqueCount < body.count {
            encoder.setRenderPipelineState(scene.glassPipeline)
            encoder.setDepthStencilState(scene.glassDepth)
            encoder.setFrontFacing(.counterClockwise)
            encoder.setVertexBuffer(body.buffer, offset: 0, index: 0)
            for side in [MTLCullMode.front, MTLCullMode.back] {
                encoder.setCullMode(side)
                encoder.drawIndexedPrimitives(type: .triangle, indexCount: body.count - body.opaqueCount,
                                              indexType: .uint32, indexBuffer: body.buffer,
                                              indexBufferOffset: body.indexOffset + body.opaqueCount * 4)
            }
        }
        encoder.endEncoding()
        return command
    }
}
