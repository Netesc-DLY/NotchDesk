import CoreMedia
import CoreVideo
import Foundation
import IOSurface
import Metal
import QuartzCore
import os

/// CVPixelBuffer、IOSurface、CVMetalTexture 均保留到 GPU 完成。
/// 只在不同队列间转交只读引用，生产路径没有锁像素、内存拷贝或 CPU 回读。
final class SurfaceFrame: @unchecked Sendable {
    let received = CACurrentMediaTime()
    let buffer: CVPixelBuffer
    let surface: IOSurfaceRef
    let size: CGSize

    convenience init(sample: CMSampleBuffer, pixels: CGSize) throws {
        guard sample.isValid, CMSampleBufferDataIsReady(sample),
              let buffer = CMSampleBufferGetImageBuffer(sample) else {
            throw DeskError("ScreenCaptureKit 返回了无图像的画面。")
        }
        try self.init(buffer: buffer, pixels: pixels)
    }

    init(buffer: CVPixelBuffer, pixels: CGSize) throws {
        guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA,
              !CVPixelBufferIsPlanar(buffer),
              CVPixelBufferGetWidth(buffer) == Int(pixels.width),
              CVPixelBufferGetHeight(buffer) == Int(pixels.height),
              let source = CVPixelBufferGetIOSurface(buffer)?.takeUnretainedValue(),
              IOSurfaceGetWidth(source) == Int(pixels.width),
              IOSurfaceGetHeight(source) == Int(pixels.height) else {
            throw DeskError("捕获画面格式或尺寸异常，需要等尺寸的 BGRA IOSurface。")
        }
        self.size = pixels
        self.buffer = buffer
        self.surface = source
    }
}

final class MetalPipe {
    let device: MTLDevice
    private let commands: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private let cache: CVMetalTextureCache
    private let cacheTick = OSAllocatedUnfairLock(initialState: UInt64(0))

    init() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let commands = device.makeCommandQueue() else {
            throw DeskError("无法使用 Metal 设备或命令队列。")
        }
        self.device = device
        self.commands = commands
        var textures: CVMetalTextureCache?
        let result = CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &textures)
        guard result == kCVReturnSuccess, let textures else {
            throw DeskError("无法创建 Metal 纹理缓存（\(result)）。")
        }
        cache = textures
        let library: MTLLibrary
        if let url = Bundle.main.url(forResource: "default", withExtension: "metallib") {
            library = try device.makeLibrary(URL: url)
        } else {
            #if SWIFT_PACKAGE
            guard let url = Bundle.module.url(forResource: "PassThrough", withExtension: "metal") else {
                throw DeskError("SwiftPM 资源中缺少 Metal 着色器。")
            }
            library = try device.makeLibrary(source: String(contentsOf: url, encoding: .utf8), options: nil)
            #else
            library = try device.makeDefaultLibrary(bundle: .main)
            #endif
        }
        let desc = MTLRenderPipelineDescriptor()
        desc.label = "NotchDesk • BGRA 1:1"
        desc.vertexFunction = library.makeFunction(name: "desktopVertex")
        desc.fragmentFunction = library.makeFunction(name: "desktopPixel")
        desc.colorAttachments[0].pixelFormat = .bgra8Unorm
        pipeline = try device.makeRenderPipelineState(descriptor: desc)
    }

    func map(_ frame: SurfaceFrame) throws -> (CVMetalTexture, MTLTexture) {
        var bridge: CVMetalTexture?
        let rc = CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault, cache, frame.buffer, nil, .bgra8Unorm,
            Int(frame.size.width), Int(frame.size.height), 0, &bridge
        )
        guard rc == kCVReturnSuccess, let bridge, let texture = CVMetalTextureGetTexture(bridge),
              let backing = texture.iosurface,
              IOSurfaceGetID(backing) == IOSurfaceGetID(frame.surface) else {
            throw DeskError("无法将同一 IOSurface 映射为 Metal 纹理（\(rc)）。")
        }
        return (bridge, texture)
    }

    func offscreen(_ size: CGSize, storage: MTLStorageMode = .private) throws -> MTLTexture {
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm,
                                                            width: Int(size.width),
                                                            height: Int(size.height),
                                                            mipmapped: false)
        desc.usage = [.renderTarget]
        desc.storageMode = storage
        guard let target = device.makeTexture(descriptor: desc) else {
            throw DeskError("无法创建离屏验证纹理。")
        }
        return target
    }

    func encode(_ frame: SurfaceFrame, to target: MTLTexture) throws -> MTLCommandBuffer {
        let (bridge, source) = try map(frame)
        guard target.width == source.width, target.height == source.height,
              target.pixelFormat == .bgra8Unorm, let command = commands.makeCommandBuffer() else {
            throw DeskError("物理屏绘制目标尺寸变化或 Metal 队列不可用。")
        }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else {
            throw DeskError("无法创建 Metal 渲染编码器。")
        }
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentTexture(source, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        command.addCompletedHandler { [frame, bridge] _ in
            withExtendedLifetime((frame, bridge)) {}
        }
        // 定期清理已不再引用的 IOSurface 映射，避免长时间运行时缓存累积。
        let shouldFlush = cacheTick.withLock { count -> Bool in
            count &+= 1
            return count.isMultiple(of: 120)
        }
        if shouldFlush { CVMetalTextureCacheFlush(cache, 0) }
        return command
    }

    /// 切主屏前，先用真实虚拟屏样本做一次完整 GPU 验证，不阻塞主线程。
    func validate(_ frame: SurfaceFrame) async throws {
        let command = try encode(frame, to: offscreen(frame.size))
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            command.addCompletedHandler { result in
                if result.status == .completed {
                    continuation.resume()
                } else {
                    continuation.resume(throwing: DeskError("切换前 Metal 验证未通过。"))
                }
            }
            command.commit()
        }
    }
}
