import Foundation
import MetalKit

/// The completion handler executes off the main thread. It retains only this
/// latch, so closing Drive never leaves a callback retaining the game or view.
private final class DriveGPUStatus: @unchecked Sendable {
    private let lock = NSLock()
    private var failed = false

    var healthy: Bool {
        lock.lock()
        defer { lock.unlock() }
        return !failed
    }

    func observe(_ command: MTLCommandBuffer) {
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
    private struct Mesh {
        let buffer: MTLBuffer
        let indexOffset: Int
        let count: Int
    }

    private let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private let depth: MTLDepthStencilState
    private let samples: Int
    private let meshes: [Mesh]
    private let textures: [MTLTexture]
    private let status = DriveGPUStatus()

    init?(view: MTKView) {
        guard let device = view.device ?? MTLCreateSystemDefaultDevice(),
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
        guard let pipeline = try? device.makeRenderPipelineState(descriptor: configuration),
              let depthState = device.makeDepthStencilState(descriptor: depth) else { return nil }

        var meshes: [Mesh] = []
        for name in ["car", "road", "oasis", "canyon"] {
            guard let data = Self.asset(name, "bin"),
                  let mesh = Self.mesh(data, name: name, on: device) else { return nil }
            meshes.append(mesh)
        }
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
        guard let background = Self.mesh(sky, name: "sky", on: device) else { return nil }
        meshes.append(background)

        // All uploads precede the first frame on the same serial command queue.
        // Metal releases the temporary staging buffers once the blit completes.
        guard let upload = queue.makeCommandBuffer(),
              let blit = upload.makeBlitCommandEncoder() else { return nil }
        upload.label = "Drive texture upload"
        var textures: [MTLTexture] = []
        let resources = [
            ("noise", 1024, 1024), ("shade", 2048, 4096),
            ("logo", 1640, 244), ("sign", 1024, 512),
            ("reflection", 1024, 2560), ("stone", 1024, 1024)
        ]
        for (name, width, height) in resources {
            guard let texture = Self.texture(name, width, height, on: device, via: blit) else {
                blit.endEncoding()
                return nil
            }
            textures.append(texture)
        }
        blit.endEncoding()

        self.queue = queue
        self.pipeline = pipeline
        self.depth = depthState
        self.samples = samples
        self.meshes = meshes
        self.textures = textures
        status.observe(upload)
        upload.commit()

        view.device = device
        view.framebufferOnly = true
        view.colorPixelFormat = .bgra8Unorm
        view.depthStencilPixelFormat = .depth32Float
        #if !targetEnvironment(simulator) && !targetEnvironment(macCatalyst)
        view.depthStencilStorageMode = .memoryless
        #endif
        view.sampleCount = samples
        view.clearDepth = 1
    }

    private static func asset(_ name: String, _ ext: String) -> Data? {
        guard let url = Bundle.main.url(forResource: name, withExtension: ext,
                                        subdirectory: "SpectorDrive") else { return nil }
        return try? Data(contentsOf: url, options: .mappedIfSafe)
    }

    private static func mesh(_ data: Data, name: String, on device: MTLDevice) -> Mesh? {
        // Little-endian UInt32 counts, 12 tightly packed floats per vertex, UInt32 indices.
        // The header is stripped to bind the first float at offset zero.
        guard data.count >= 8 else { return nil }
        return data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> Mesh? in
            let vertexCount = raw.loadUnaligned(as: UInt32.self)
            let indexCount = Int(raw.loadUnaligned(fromByteOffset: 4, as: UInt32.self))
            let vertexBytes = Int(vertexCount) * 48
            guard vertexCount >= 3, indexCount > 0, indexCount.isMultiple(of: 3),
                  raw.count == 8 + vertexBytes + indexCount * 4,
                  raw.count - 8 <= device.maxBufferLength,
                  let base = raw.baseAddress else { return nil }
            // Reject malformed indices before a shader can read outside the mesh.
            for offset in stride(from: 8 + vertexBytes, to: raw.count, by: 4) {
                if raw.loadUnaligned(fromByteOffset: offset, as: UInt32.self) >= vertexCount {
                    return nil
                }
            }
            guard let buffer = device.makeBuffer(bytes: base.advanced(by: 8),
                                                 length: raw.count - 8,
                                                 options: .storageModeShared) else { return nil }
            buffer.label = name
            return Mesh(buffer: buffer, indexOffset: vertexBytes, count: indexCount)
        }
    }

    private static func texture(_ name: String, _ width: Int, _ height: Int,
                                on device: MTLDevice, via blit: MTLBlitCommandEncoder) -> MTLTexture? {
        let shadow = name == "shade"
        let rowBytes = width * (shadow ? 2 : 4)
        let pitch = (rowBytes + 255) & ~255
        guard let data = asset(name, shadow ? "rg" : "rgba"),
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
            pixelFormat: shadow ? .rg8Unorm : .rgba8Unorm,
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

    /// Returns false on invalid bindings, failed encoding, or an earlier GPU error.
    /// An unavailable drawable during resizing or backgrounding is transient.
    @discardableResult
    func render(in view: MTKView, uniforms: [SIMD4<Float>]) -> Bool {
        guard status.healthy, uniforms.count == 6, view.device === queue.device,
              view.sampleCount == samples, view.colorPixelFormat == .bgra8Unorm,
              view.depthStencilPixelFormat == .depth32Float else { return false }
        guard view.drawableSize.width > 0, view.drawableSize.height > 0,
              let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable else {
            return true
        }
        guard pass.depthAttachment.texture != nil else { return false }
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.clearDepth = 1
        pass.depthAttachment.storeAction = .dontCare
        guard let command = queue.makeCommandBuffer(),
              let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return false }
        encoder.setRenderPipelineState(pipeline)
        encoder.setDepthStencilState(depth)
        encoder.setCullMode(.none)
        let bound = uniforms.withUnsafeBytes { bytes -> Bool in
            guard bytes.count == 96, let base = bytes.baseAddress else { return false }
            encoder.setVertexBytes(base, length: bytes.count, index: 1)
            encoder.setFragmentBytes(base, length: bytes.count, index: 1)
            return true
        }
        guard bound else {
            encoder.endEncoding()
            return false
        }
        for (index, texture) in textures.enumerated() {
            encoder.setFragmentTexture(texture, index: index)
        }
        for mesh in meshes {
            encoder.setVertexBuffer(mesh.buffer, offset: 0, index: 0)
            encoder.drawIndexedPrimitives(type: .triangle, indexCount: mesh.count,
                                          indexType: .uint32, indexBuffer: mesh.buffer,
                                          indexBufferOffset: mesh.indexOffset)
        }
        encoder.endEncoding()
        command.present(drawable)
        status.observe(command)
        command.commit()
        return true
    }
}
