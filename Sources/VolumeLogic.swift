import Foundation

/// 音量の決定ロジック（CoreAudio / UI に依存しない）。
struct VolumeLogic {
    enum Source: Equatable {
        case system(device: UInt32, volume: Float, muted: Bool)  // 既定デバイスの音量に連動
        case keys                                                // 音量キー + スライダー
    }

    var level: Float          // 0...1（スライダー位置）
    var muted: Bool
    /// デバイスの音量のほうが大きい状態で連動に入った。下げて追いつくまでは level を維持する
    private(set) var holding = false
    private var device: UInt32?

    init(level: Float, muted: Bool) {
        self.level = level.isFinite ? min(1, max(0, level)) : 0
        self.muted = muted
    }

    mutating func update(_ source: Source) {
        switch source {
        case .keys:
            device = nil          // 直前の level / muted をそのまま引き継ぐ
            holding = false
        case let .system(dev, volume, m):
            let v = volume.isFinite ? min(1, max(0, volume)) : 0
            if device != dev {
                device = dev
                holding = v > level + 0.005
            }
            if holding {
                if v <= level + 0.005 { holding = false; level = v; muted = m }
                else if m { muted = true }
            } else {
                level = v
                muted = m
            }
        }
    }

    mutating func step(_ delta: Float) {
        muted = false
        level = min(1, max(0, level + delta))
    }

    static func gain(level: Float, muted: Bool) -> Float {
        muted ? 0 : level * level * level
    }
}

/// IO コールバック 1 回分のゲインの移動先。上げる方向は upSeconds、下げる方向は 20ms かけて動く。
@inline(__always)
func slewedGain(current: Float, target: Float, frames: Int, rate: Double, upSeconds: Double) -> Float {
    let up = Float(Double(frames) / (rate * upSeconds))
    let down = Float(Double(frames) / (rate * 0.02))
    return target > current ? min(target, current + up) : max(target, current - down)
}
