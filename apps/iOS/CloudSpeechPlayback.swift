import AVFoundation
import Foundation

@MainActor final class CloudSpeechPlayback: NSObject, AVAudioPlayerDelegate {
    private var player: AVAudioPlayer?
    private var metering: Task<Void, Never>?
    private var onLevel: ((Double) -> Void)?
    private var completion: ((Bool) -> Void)?

    func play(_ data: Data, onLevel: @escaping (Double) -> Void, completed: @escaping (Bool) -> Void) throws {
        stop()
        do {
            let player = try AVAudioPlayer(data: data)
            self.player = player; self.onLevel = onLevel; completion = completed
            player.delegate = self; player.isMeteringEnabled = true
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .spokenAudio)
            try session.setActive(true)
            guard player.prepareToPlay(), player.play() else { throw AppFailure.message("语音暂时无法播放。") }
            metering = Task { [weak self, weak player] in
                while !Task.isCancelled {
                    guard let self, let player, self.player === player, player.isPlaying else { return }
                    player.updateMeters()
                    let level = (Double(player.averagePower(forChannel: 0)) + 50) / 44
                    self.onLevel?(min(1, max(0, level)))
                    do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
                }
            }
        } catch { stop(); throw error }
    }
    func stop() {
        let hadPlayer = player != nil
        metering?.cancel(); metering = nil
        completion = nil; onLevel?(0); onLevel = nil
        player?.stop(); player = nil
        if hadPlayer { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
    }
    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        finish(ObjectIdentifier(player), success: flag)
    }
    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        finish(ObjectIdentifier(player), success: false)
    }
    nonisolated private func finish(_ id: ObjectIdentifier, success: Bool) {
        Task { @MainActor [weak self] in
            guard let self, let player = self.player, ObjectIdentifier(player) == id else { return }
            let callback = self.completion; self.stop(); callback?(success)
        }
    }
}
