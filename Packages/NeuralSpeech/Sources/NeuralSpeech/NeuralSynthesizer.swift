import Foundation

/// What the app's speech output needs from any on-device voice engine: mono float PCM, delivered as soon as it exists.
public protocol NeuralSynthesizer: Sendable {
    var engineId: String { get }
    var sampleRate: Double { get }
    /// Loads weights on first use. Safe to call repeatedly.
    func load(voice: String) async throws
    func unload() async
    /// Mono PCM chunks in playback order. Cancelling the consuming task stops synthesis. `style` selects an emotion variant
    /// when the engine has one; engines without styles ignore it.
    func stream(_ text: String, voice: String, speed: Float, style: String?) -> AsyncThrowingStream<[Float], Error>
    /// The engine applies `speed` itself (otherwise the player time-stretches).
    var supportsNativeSpeed: Bool { get }
}
