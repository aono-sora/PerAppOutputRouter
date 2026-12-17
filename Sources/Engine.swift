import CoreAudio
import Foundation

struct EngineError: Error, CustomStringConvertible {
    let description: String
    init(_ what: String, _ status: OSStatus) { description = "\(what) (OSStatus \(status))" }
}

func routerLog(_ msg: String) {
    let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/PerAppOutputRouter.log")
    let line = "\(Date()) \(msg)\n"
    if let h = try? FileHandle(forWritingTo: url) {
        h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); try? h.close()
    } else {
        try? line.write(to: url, atomically: true, encoding: .utf8)
    }
}

/// IO スレッドで使う状態（開始直後の無音・フェードイン、診断用ピーク記録）
final class IOState {
    var played = 0
    let rate: Double
    var volume: Float          // 現在のゲイン（IO スレッドが更新）
    var target: Float          // 目標のゲイン（メインスレッドが更新）
    var upSeconds: Double = 0.05
    let mute: Int
    let ramp: Int
    var diag: [(tap: Float, other: Float, frames: Int)] = []
    init(rate: Double, gain: Float) {
        self.rate = rate
        volume = gain
        target = gain
        mute = Int(rate * 0.15)   // 開始直後 150ms は無音（リサンプラ立ち上がりのノイズ除け）
        ramp = Int(rate * 0.25)   // その後 250ms かけてフェードイン
        diag.reserveCapacity(40)
    }
    @inline(__always) func gain(_ n: Int) -> Float {
        if n < mute { return 0 }
        let k = n - mute
        if k >= ramp { return 1 }
        let x = Float(k) / Float(ramp)
        return x * x
    }
}

/// Process Tap で取り込んだ音を、Aggregate Device 経由で指定の出力デバイスへ流す。
final class RouterEngine {
    private(set) var processIDs: [AudioObjectID] = []
    private(set) var outputUID: String = ""
    private(set) var isRunning = false

    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private var ioState: IOState?

    func setGain(_ gain: Float, upSeconds: Double) {
        ioState?.upSeconds = upSeconds
        ioState?.target = gain
    }
    private let ioQueue = DispatchQueue(label: "PerAppOutputRouter.io", qos: .userInteractive)

    func start(processIDs: [AudioObjectID], outputUID: String, gain: Float) throws {
        stop()
        do {
            let desc = CATapDescription(stereoMixdownOfProcesses: processIDs)
            desc.uuid = UUID()
            desc.muteBehavior = CATapMuteBehavior(rawValue: 2) ?? .muted   // 元の出力（本体スピーカー等）からは消す
            desc.isPrivate = true
            desc.name = "PerAppOutputRouter tap"

            var st = AudioHardwareCreateProcessTap(desc, &tapID)
            guard st == noErr else { throw EngineError("Process Tap の作成に失敗（権限未許可の可能性）", st) }

            // tap の形式（チャンネル数）
            var fa = CA.address(kAudioTapPropertyFormat)
            var asbd = AudioStreamBasicDescription()
            var fsize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
            st = AudioObjectGetPropertyData(tapID, &fa, 0, nil, &fsize, &asbd)
            guard st == noErr, asbd.mChannelsPerFrame > 0 else { throw EngineError("Tap 形式の取得に失敗", st) }
            let tapCh = Int(asbd.mChannelsPerFrame)

            let aggUID = UUID().uuidString
            let dict: [String: Any] = [
                kAudioAggregateDeviceNameKey: "PerAppOutputRouter",
                kAudioAggregateDeviceUIDKey: aggUID,
                kAudioAggregateDeviceMainSubDeviceKey: outputUID,
                kAudioAggregateDeviceIsPrivateKey: true,
                kAudioAggregateDeviceIsStackedKey: false,
                kAudioAggregateDeviceTapAutoStartKey: true,
                kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
                kAudioAggregateDeviceTapListKey: [[
                    kAudioSubTapDriftCompensationKey: true,
                    kAudioSubTapUIDKey: desc.uuid.uuidString,
                ]],
            ]
            st = AudioHardwareCreateAggregateDevice(dict as CFDictionary, &aggID)
            guard st == noErr else { throw EngineError("Aggregate Device の作成に失敗", st) }

            var ra = CA.address(kAudioDevicePropertyNominalSampleRate)
            var rate: Float64 = 48000
            var rsize = UInt32(MemoryLayout<Float64>.size)
            _ = AudioObjectGetPropertyData(aggID, &ra, 0, nil, &rsize, &rate)
            let state = IOState(rate: rate, gain: gain)
            ioState = state

            st = AudioDeviceCreateIOProcIDWithBlock(&procID, aggID, ioQueue) { _, inData, _, outData, _ in
                RouterEngine.route(inData, outData, tapChannels: tapCh, state: state)
            }
            guard st == noErr else { throw EngineError("IOProc の作成に失敗", st) }

            st = AudioDeviceStart(aggID, procID)
            guard st == noErr else { throw EngineError("再生開始に失敗", st) }

            self.processIDs = processIDs
            self.outputUID = outputUID
            self.isRunning = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                let d = state.diag.prefix(30).map { String(format: "tap=%.3f other=%.3f n=%d", $0.tap, $0.other, $0.frames) }
                routerLog("start rate=\(rate) tapCh=\(tapCh) first callbacks: " + d.joined(separator: " | "))
            }
        } catch {
            stop()
            throw error
        }
    }

    func stop() {
        if aggID != kAudioObjectUnknown {
            if let procID {
                AudioDeviceStop(aggID, procID)
                AudioDeviceDestroyIOProcID(aggID, procID)
            }
            AudioHardwareDestroyAggregateDevice(aggID)
        }
        if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID) }
        procID = nil
        aggID = AudioObjectID(kAudioObjectUnknown)
        tapID = AudioObjectID(kAudioObjectUnknown)
        ioState = nil
        processIDs = []
        isRunning = false
    }

    /// 入力（出力デバイス自身の入力 + 末尾に tap）から tap 分を取り出し、出力バッファへコピー。
    private static func route(_ inData: UnsafePointer<AudioBufferList>,
                              _ outData: UnsafeMutablePointer<AudioBufferList>,
                              tapChannels: Int,
                              state: IOState) {
        let ins = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inData))
        let outs = UnsafeMutableAudioBufferListPointer(outData)
        for b in outs { if let d = b.mData { memset(d, 0, Int(b.mDataByteSize)) } }
        guard ins.count > 0, outs.count > 0 else { return }

        var start = ins.count
        var acc = 0
        while start > 0 && acc < tapChannels {
            start -= 1
            acc += Int(ins[start].mNumberChannels)
        }
        guard acc > 0 else { return }
        let srcInterleaved = Int(ins[start].mNumberChannels) == acc
        let srcCh = acc
        let srcPerBuf = max(1, Int(ins[start].mNumberChannels))
        let srcFrames = Int(ins[start].mDataByteSize) / (4 * srcPerBuf)

        let dstInterleaved = outs.count == 1
        let dstCh = dstInterleaved ? Int(outs[0].mNumberChannels) : outs.count
        let dstPerBuf = max(1, Int(outs[0].mNumberChannels))
        let dstFrames = Int(outs[0].mDataByteSize) / (4 * dstPerBuf)
        let frames = min(srcFrames, dstFrames)

        // 診断: 開始直後 30 回分の tap / それ以外の入力のピーク
        if state.diag.count < 30 {
            var tp: Float = 0, op: Float = 0
            for bi in 0..<ins.count {
                guard let p = ins[bi].mData?.assumingMemoryBound(to: Float.self) else { continue }
                let n = Int(ins[bi].mDataByteSize) / 4
                var m: Float = 0
                for k in 0..<n { let v = abs(p[k]); if v > m || v.isNaN { m = v } }
                if bi >= start { tp = max(tp, m) } else { op = max(op, m) }
            }
            state.diag.append((tp, op, srcFrames))
        }

        guard frames > 0, dstCh > 0 else { return }
        let base = state.played
        let g0 = state.volume
        let g1 = slewedGain(current: g0, target: state.target, frames: frames, rate: state.rate, upSeconds: state.upSeconds)
        let gStep = (g1 - g0) / Float(frames)
        for c in 0..<dstCh {
            let sc = c < srcCh ? c : (srcCh == 1 ? 0 : -1)
            if sc < 0 { continue }
            let srcPtr: UnsafeMutablePointer<Float>?
            let srcStride: Int
            if srcInterleaved {
                srcPtr = ins[start].mData?.assumingMemoryBound(to: Float.self).advanced(by: sc)
                srcStride = srcCh
            } else {
                srcPtr = ins[start + sc].mData?.assumingMemoryBound(to: Float.self)
                srcStride = 1
            }
            let dstPtr: UnsafeMutablePointer<Float>?
            let dstStride: Int
            if dstInterleaved {
                dstPtr = outs[0].mData?.assumingMemoryBound(to: Float.self).advanced(by: c)
                dstStride = dstCh
            } else {
                dstPtr = outs[c].mData?.assumingMemoryBound(to: Float.self)
                dstStride = 1
            }
            guard let s = srcPtr, let d = dstPtr else { continue }
            for f in 0..<frames {
                var v = s[f * srcStride]
                if !v.isFinite { v = 0 }
                v = max(-1, min(1, v)) * state.gain(base + f) * (g0 + gStep * Float(f + 1))
                d[f * dstStride] = v
            }
        }
        state.volume = g1
        state.played = base + frames
    }
}
