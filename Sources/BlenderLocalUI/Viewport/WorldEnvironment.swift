import Foundation
import ImageIO
import CoreGraphics
import Metal

/// The World's Environment Texture as Material Preview lights with it: the
/// image, small (1024 across at most) and with its mip levels, which stand in
/// for the blur a rough surface reflects. Held while a 3D View is in Material
/// Preview and the World has one; let go otherwise.
enum WorldEnvironment {
    /// Matches `struct EnvironmentUniforms` in Shaders.metal.
    struct Uniforms {
        /// x: 1 when an environment lights the pass, y: Strength, z: the last
        /// mip level.
        var params: SIMD4<Float> = .zero
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var path: String?
    nonisolated(unsafe) private static var texture: MTLTexture?
    nonisolated(unsafe) private static var strength: Float = 1
    nonisolated(unsafe) private static var queue: MTLCommandQueue?

    /// What the pass binds: the texture and its uniforms, nil texture and
    /// zeros when the studio lights are to be used.
    static var current: (texture: MTLTexture?, uniforms: Uniforms) {
        lock.lock(); defer { lock.unlock() }
        guard let texture else { return (nil, Uniforms()) }
        return (texture, Uniforms(params: SIMD4(1, strength, Float(texture.mipmapLevelCount - 1), 0)))
    }

    /// The image at `path` lights Material Preview from now on (nil: none).
    /// Read again only when the path changes. Returns whether one is held.
    @discardableResult
    static func set(path newPath: String?, strength newStrength: Float) -> Bool {
        lock.lock()
        strength = newStrength
        if newPath == path { let held = texture != nil; lock.unlock(); return held }
        lock.unlock()
        let made = newPath.flatMap(load)
        lock.lock()
        path = newPath
        texture = made
        lock.unlock()
        return made != nil
    }

    private static func load(_ path: String) -> MTLTexture? {
        guard let device = MTLCreateSystemDefaultDevice(),
              let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil) else { return nil }
        // Decoded small: a 4K HDRI whole is 128 MB of floats.
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceThumbnailMaxPixelSize: 1024,
                                        kCGImageSourceShouldAllowFloat: true]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
                ?? CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldAllowFloat: true] as CFDictionary),
              let space = CGColorSpace(name: CGColorSpace.extendedLinearSRGB) else { return nil }
        let scale = min(1, 1024 / Double(max(image.width, 1)))
        let width = max(Int(Double(image.width) * scale), 4), height = max(Int(Double(image.height) * scale), 2)
        let info = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.floatComponents.rawValue
            | CGBitmapInfo.byteOrder16Little.rawValue
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 16,
                                      bytesPerRow: width * 8, space: space, bitmapInfo: info) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let pixels = context.data else { return nil }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: width,
                                                                  height: height, mipmapped: true)
        descriptor.usage = [.shaderRead, .renderTarget]
        guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
        texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0,
                        withBytes: pixels, bytesPerRow: width * 8)
        if queue == nil { queue = device.makeCommandQueue() }
        if let commands = queue?.makeCommandBuffer(), let blit = commands.makeBlitCommandEncoder() {
            blit.generateMipmaps(for: texture)
            blit.endEncoding()
            commands.commit()
        }
        #if DEBUG
        print("[bk-env] \((path as NSString).lastPathComponent): \(image.width)x\(image.height) kept as \(width)x\(height), \(texture.mipmapLevelCount) levels")
        fflush(stdout)
        #endif
        return texture
    }
}
