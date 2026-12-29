import Foundation
import MetalKit
import XCTest
@testable import Spector

/// Hosted by Spector.app, so the tests exercise the same Bundle.main as the
/// waiting passenger screen. No synthetic assets or fallback shaders are used.
final class DriveRenderTests: XCTestCase {
    @MainActor
    func testBundledSceneLayout() throws {
        for name in ["car", "road", "canyon", "oasis"] {
            let data = try XCTUnwrap(DriveRenderer.asset(name, "bin"), name)
            guard data.count >= 8 else { return XCTFail("Truncated header for \(name)") }
            let (vertices, indices) = data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
                (Int(bytes.loadUnaligned(as: UInt32.self)),
                 Int(bytes.loadUnaligned(fromByteOffset: 4, as: UInt32.self)))
            }
            XCTAssertGreaterThan(vertices, 2, name)
            XCTAssertGreaterThan(indices, 2, name)
            XCTAssertEqual(indices % 3, 0, name)
            XCTAssertEqual(data.count, 8 + vertices * 48 + indices * 4, name)
        }
        let expectedSizes = [
            "noise.rgba": 640 * 640 * 4, "shade.rg": 1024 * 8192, "comfort.sdb": 245252,
            "logo.rgba": 1640 * 244 * 4, "sign.rgba": 1024 * 512 * 4,
            "reflection.rgba": 512 * 4096 * 4, "stone.rgba": 640 * 640 * 4
        ]
        for (name, size) in expectedSizes {
            let url = try XCTUnwrap(Bundle.main.url(forResource: name, withExtension: nil,
                                                    subdirectory: "SpectorDrive"), name)
            let values = try url.resourceValues(forKeys: [.fileSizeKey])
            XCTAssertEqual(try XCTUnwrap(values.fileSize), size, name)
        }
    }

    @MainActor
    func testFleetDecodingAndSelection() throws {
        let fleet = try XCTUnwrap(DriveRenderer.asset("fleet", "sdf"))
        let session = DriveSession()
        XCTAssertEqual(session.selected, .camry)
        for model in DriveVehicle.allCases where model != .comfort {
            let mesh = try XCTUnwrap(DriveRenderer.vehicleData(fleet, model: model))
            let (v, i) = mesh.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
                (Int(bytes.loadUnaligned(as: UInt32.self)),
                 Int(bytes.loadUnaligned(fromByteOffset: 4, as: UInt32.self)))
            }
            XCTAssertEqual(mesh.count, 8 + v * 48 + i * 4)
            XCTAssertGreaterThan(i / 3, 100_000)
            XCTAssertNil(DriveRenderer.vehicleData(Data(fleet.prefix(32)), model: model))
            session.chooseVehicle(model)
            XCTAssertEqual(session.selected, model)
        }
        session.set(.gas, level: 1, generation: session.generation)
        for frame in 0...120 { session.tick(Double(frame) / 60) }
        XCTAssertTrue(session.motion.started)
        session.chooseVehicle(.camry)
        XCTAssertEqual(session.selected, .rover)
        session.suspend()
        session.chooseVehicle(.comfort)
        XCTAssertFalse(session.paused)
        XCTAssertFalse(session.motion.started)
        XCTAssertEqual(session.selected, .comfort)
        session.restart()
        XCTAssertEqual(session.selected, .comfort)
    }

    func testResolutionAdaptsOnlyToSustainedPressureAndRecoversSlowly() {
        var budget = DriveRenderBudget()
        for _ in 0..<60 {
            budget.record(seconds: .nan)
            budget.record(seconds: .infinity)
            budget.record(seconds: -1)
            budget.record(seconds: 0)
        }
        budget.record(seconds: 0.10)
        for _ in 1..<30 { budget.record(seconds: 0.012) }
        XCTAssertEqual(budget.scale, 1, "One slow frame must not soften the scene")
        for _ in 0..<29 { budget.record(seconds: 0.017) }
        XCTAssertEqual(budget.scale, 1)
        budget.record(seconds: 0.017)
        XCTAssertEqual(budget.scale, 0.875)
        for _ in 0..<179 { budget.record(seconds: 0.005) }
        XCTAssertEqual(budget.scale, 0.875)
        budget.record(seconds: 0.005)
        XCTAssertEqual(budget.scale, 1)
        for _ in 0..<240 { budget.record(seconds: 0.025) }
        XCTAssertEqual(budget.scale, 0.625)
    }

    func testThermalCapAndPowerRecoveryUseTheActualFramePeriod() {
        var budget = DriveRenderBudget()
        budget.configure(framesPerSecond: 30, constrained: true)
        XCTAssertEqual(budget.scale, 0.75)
        for _ in 0..<180 { budget.record(seconds: 0.006) }
        XCTAssertEqual(budget.scale, 0.75)
        for _ in 0..<60 { budget.record(seconds: 0.020) }
        XCTAssertEqual(budget.scale, 0.75, "20 ms is within budget at 30 Hz")
        budget.configure(framesPerSecond: 60, constrained: false)
        XCTAssertEqual(budget.scale, 0.75)
        for _ in 0..<360 { budget.record(seconds: 0.006) }
        XCTAssertEqual(budget.scale, 1)
    }

    func testFrameGateRejectsBacklogAndLatchesGPUFailures() {
        let gate = DriveFrameGate()
        XCTAssertEqual(gate.acquire(), .admitted)
        XCTAssertEqual(gate.acquire(), .admitted)
        for _ in 0..<90 { XCTAssertEqual(gate.acquire(), .busy) }
        XCTAssertEqual(gate.scale(framesPerSecond: 60, constrained: false), 0.625)
        gate.release()
        XCTAssertEqual(gate.acquire(), .admitted)
        gate.release(failed: true)
        XCTAssertEqual(gate.acquire(), .failed)
        gate.release()
        XCTAssertEqual(gate.acquire(), .failed)
    }

    @MainActor
    func testCancellationLeavesViewUntouched() async throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let view = MTKView(frame: .zero, device: device)
        view.isPaused = true
        view.colorPixelFormat = .bgra8Unorm_srgb
        let task = Task { @MainActor in
            await DriveRenderer.prepare(in: view, model: .camry)
        }
        task.cancel()
        let renderer = await task.value
        XCTAssertNil(renderer)
        XCTAssertEqual(view.colorPixelFormat, .bgra8Unorm_srgb)
    }

    @MainActor
    func testMetalRendererBindsBundledScene() async throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice(),
                                   "This simulator cannot verify Metal. Use a Metal-capable host.")
        let library = try XCTUnwrap(device.makeDefaultLibrary(), "Missing compiled default.metallib")
        XCTAssertNotNil(library.makeFunction(name: "driveVertex"))
        XCTAssertNotNil(library.makeFunction(name: "driveFragment"))
        let view = MTKView(frame: CGRect(x: 0, y: 0, width: 300, height: 480), device: device)
        view.isPaused = true
        // Production initialization validates every index, creates the real
        // pipeline, allocates GPU buffers and submits the texture uploads.
        let ready = await DriveRenderer.prepare(in: view, model: .camry)
        let renderer = try XCTUnwrap(ready, "Drive scene initialization failed")
        XCTAssertEqual(renderer.selectedModel, .camry)
        view.autoResizeDrawable = false
        view.contentScaleFactor = 2
        view.preferredFramesPerSecond = 60
        renderer.adjustDrawable(in: view, constrained: false)
        XCTAssertEqual(view.drawableSize, CGSize(width: 600, height: 960))
        renderer.adjustDrawable(in: view, constrained: true)
        XCTAssertEqual(view.drawableSize, CGSize(width: 450, height: 720))
        XCTAssertEqual(view.bounds.size, CGSize(width: 300, height: 480))
        XCTAssertEqual(view.contentScaleFactor, 2)
        let cancelled = Task { @MainActor in await renderer.select(.mercedes) }
        cancelled.cancel()
        let changed = await cancelled.value
        XCTAssertFalse(changed)
        XCTAssertEqual(renderer.selectedModel, .camry)
        #if DEBUG
        // No window or physical display is needed. Verify actual GPU output,
        // including traffic, glazing and the imported vehicle on the GPU.
        var motion = DriveMotion()
        motion.gas = true
        for _ in 0..<180 { motion.advance(1 / 60) }
        let vectors = motion.uniforms(aspect: 192.0 / 384.0)
        let cars = motion.visibleCars(vectors)
        XCTAssertFalse(cars.isEmpty)
        let frame = try await pixels(renderer, view, vectors, cars)
        let empty = try await pixels(renderer, view, vectors, [])
        XCTAssertTrue(frame != empty, "Traffic is missing from the rendered scene")
        XCTAssertGreaterThan(Set(frame).count, 256, "Flat or empty render target")
        let rover = await renderer.select(.rover)
        XCTAssertTrue(rover)
        let changedBody = try await pixels(renderer, view, vectors, cars)
        let difference = zip(frame, changedBody).reduce(0) { n, pair in
            n + (pair.0 == pair.1 ? 0 : 1)
        }
        XCTAssertGreaterThan(difference, frame.count / 100, "Car selection did not affect the scene")
        #endif
        for model in [DriveVehicle.mercedes, .comfort] {
            let success = await renderer.select(model)
            XCTAssertTrue(success)
            XCTAssertEqual(renderer.selectedModel, model)
        }
        XCTAssertEqual(view.colorPixelFormat, .bgra8Unorm)
        XCTAssertEqual(view.depthStencilPixelFormat, .depth32Float)
        XCTAssertEqual(view.sampleCount, device.supportsTextureSampleCount(4) ? 4 : 1)
        XCTAssertTrue(view.framebufferOnly)
        // Off-window MTKViews may legally provide no drawable. Verify the
        // binding guards without treating that state as successful rendering.
        let uniforms = DriveMotion().uniforms(aspect: 300.0 / 480.0)
        XCTAssertEqual(uniforms.count, 7)
        XCTAssertEqual(uniforms.count * MemoryLayout<SIMD4<Float>>.stride, 112)
        XCTAssertFalse(renderer.render(in: view, uniforms: Array(uniforms.prefix(6))))
        var corrupted = uniforms
        guard corrupted.count == 7 else { return }
        corrupted[6].x = .nan
        XCTAssertFalse(renderer.render(in: view, uniforms: corrupted))
        let invalid = RoadUser(slot: 1, tint: 2, distant: false,
                               pose: SIMD4(.infinity, 0, 0, 0), lamps: .zero, chassis: .zero)
        XCTAssertFalse(renderer.render(in: view, uniforms: uniforms, traffic: [invalid]))
        let valid = RoadUser(slot: 1, tint: 2, distant: false,
                             pose: SIMD4(0, 30, 1, 0), lamps: .zero, chassis: .zero)
        let overflow = Array(repeating: valid, count: 25)
        XCTAssertFalse(renderer.render(in: view, uniforms: uniforms, traffic: overflow))
        view.colorPixelFormat = .bgra8Unorm_srgb
        XCTAssertFalse(renderer.render(in: view, uniforms: uniforms))
    }

    #if DEBUG
    @MainActor
    private func pixels(_ renderer: DriveRenderer, _ view: MTKView,
                        _ uniforms: [SIMD4<Float>], _ traffic: [RoadUser]) async throws -> [UInt32] {
        let device = try XCTUnwrap(view.device)
        let width = 192, height = 384
        let pitch = width * 4  // Multiple of 256 for the Metal blit.
        func target(_ format: MTLPixelFormat, samples: Int) throws -> MTLTexture {
            let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format,
                width: width, height: height, mipmapped: false)
            if samples > 1 { desc.textureType = .type2DMultisample }
            desc.sampleCount = samples
            desc.storageMode = .private
            desc.usage = .renderTarget
            return try XCTUnwrap(device.makeTexture(descriptor: desc))
        }
        let pass = MTLRenderPassDescriptor()
        let color = try XCTUnwrap(pass.colorAttachments[0])
        let image = try target(.bgra8Unorm, samples: 1)
        color.loadAction = .clear
        color.storeAction = .store
        color.texture = image
        if view.sampleCount > 1 {
            color.texture = try target(.bgra8Unorm, samples: view.sampleCount)
            color.resolveTexture = image
            color.storeAction = .multisampleResolve
        }
        pass.depthAttachment.texture = try target(.depth32Float, samples: view.sampleCount)
        let result = try XCTUnwrap(device.makeBuffer(length: pitch * height, options: .storageModeShared))
        let command = try XCTUnwrap(renderer.encodeOffscreen(pass: pass, uniforms: uniforms, traffic: traffic))
        let blit = try XCTUnwrap(command.makeBlitCommandEncoder())
        blit.copy(from: image, sourceSlice: 0, sourceLevel: 0,
                  sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                  sourceSize: MTLSize(width: width, height: height, depth: 1),
                  to: result, destinationOffset: 0, destinationBytesPerRow: pitch,
                  destinationBytesPerImage: pitch * height)
        blit.endEncoding()
        let success: Bool = await withCheckedContinuation { continuation in
            command.addCompletedHandler { completed in
                continuation.resume(returning: completed.status == .completed)
            }
            command.commit()
        }
        XCTAssertTrue(success, "GPU did not complete the offscreen frame")
        guard success else { return [] }
        let base = result.contents().assumingMemoryBound(to: UInt32.self)
        return withExtendedLifetime(result) {
            Array(UnsafeBufferPointer(start: base, count: width * height))
        }
    }
    #endif
}
