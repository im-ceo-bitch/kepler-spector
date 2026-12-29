import Foundation
import MetalKit
import XCTest
@testable import Spector

/// Hosted by Spector.app, so the tests exercise the same Bundle.main as the
/// waiting passenger screen. No synthetic assets or fallback shaders are used.
final class DriveRenderTests: XCTestCase {
    func testBundledSceneLayout() throws {
        for name in ["car", "road", "canyon", "oasis"] {
            let url = try XCTUnwrap(Bundle.main.url(forResource: name, withExtension: "bin",
                                                    subdirectory: "SpectorDrive"), name)
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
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
            "noise.rgba": 1024 * 1024 * 4, "shade.rg": 2048 * 4096 * 2,
            "logo.rgba": 1640 * 244 * 4, "sign.rgba": 1024 * 512 * 4,
            "reflection.rgba": 1024 * 2560 * 4, "stone.rgba": 1024 * 1024 * 4
        ]
        for (name, size) in expectedSizes {
            let url = try XCTUnwrap(Bundle.main.url(forResource: name, withExtension: nil,
                                                    subdirectory: "SpectorDrive"), name)
            let values = try url.resourceValues(forKeys: [.fileSizeKey])
            XCTAssertEqual(try XCTUnwrap(values.fileSize), size, name)
        }
    }

    @MainActor
    func testMetalRendererBindsBundledScene() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice(),
                                   "This simulator cannot verify Metal. Use a Metal-capable host.")
        let library = try XCTUnwrap(device.makeDefaultLibrary(), "Missing compiled default.metallib")
        XCTAssertNotNil(library.makeFunction(name: "driveVertex"))
        XCTAssertNotNil(library.makeFunction(name: "driveFragment"))
        let view = MTKView(frame: CGRect(x: 0, y: 0, width: 300, height: 480), device: device)
        view.isPaused = true
        // Production initialization validates every index, creates the real
        // pipeline, allocates GPU buffers and submits the texture uploads.
        let renderer = try XCTUnwrap(DriveRenderer(view: view), "Drive scene initialization failed")
        XCTAssertEqual(view.colorPixelFormat, .bgra8Unorm)
        XCTAssertEqual(view.depthStencilPixelFormat, .depth32Float)
        XCTAssertEqual(view.sampleCount, device.supportsTextureSampleCount(4) ? 4 : 1)
        XCTAssertTrue(view.framebufferOnly)
        // Off-window MTKViews may legally provide no drawable. Verify the
        // binding guards without treating that state as successful rendering.
        let invalid = Array(repeating: SIMD4<Float>.zero, count: 5)
        XCTAssertFalse(renderer.render(in: view, uniforms: invalid))
        view.colorPixelFormat = .bgra8Unorm_srgb
        XCTAssertFalse(renderer.render(in: view, uniforms: invalid + [.zero]))
    }
}
