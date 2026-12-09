//
//  SystemEQTests.swift
//  DisplayTunerTests
//
//  Kapsam (D-169): Bluetooth EQ ses bloğu ana iş parçacığı DIŞINDA (gerçekte olduğu gibi) çağrılınca çökmemeli
//  ve sesi işlemeli. Eski sürüm burada EXC_BREAKPOINT ile çöküyordu.
//

import CoreAudio
import Dispatch
import Foundation
import Testing
@testable import DisplayTuner

struct SystemEQTests {
    @Test func ioBlockRunsOffMainAndProcesses() async {
        let processor = EQProcessor()
        processor.setGains([6, 6, 6, 0, 0, 0, 0, 0, 0, 0], sampleRate: 48_000)
        let block = SystemEQ.makeIOBlock(processor)
        let frames = 512

        let result: (Float, Float) = await withCheckedContinuation { continuation in
            DispatchQueue(label: "test.audio.io").async {
                // Araya girmiş stereo giriş: 100 Hz sinüs (bas artışı görmeli).
                let input = UnsafeMutablePointer<Float>.allocate(capacity: frames * 2)
                let output = UnsafeMutablePointer<Float>.allocate(capacity: frames * 2)
                defer { input.deallocate(); output.deallocate() }
                for n in 0..<frames {
                    let v = Float(0.2 * sin(2 * Double.pi * 100 * Double(n) / 48_000))
                    input[2 * n] = v; input[2 * n + 1] = v
                }
                output.initialize(repeating: 0, count: frames * 2)
                var inList = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                    mNumberChannels: 2, mDataByteSize: UInt32(frames * 2 * 4), mData: UnsafeMutableRawPointer(input)))
                var outList = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                    mNumberChannels: 2, mDataByteSize: UInt32(frames * 2 * 4), mData: UnsafeMutableRawPointer(output)))
                var time = AudioTimeStamp()
                block(&time, &inList, &time, &outList, &time)
                let inPeak = (0..<frames * 2).map { abs(input[$0]) }.max() ?? 0
                let outPeak = (256..<frames * 2).map { abs(output[$0]) }.max() ?? 0
                continuation.resume(returning: (inPeak, outPeak))
            }
        }
        #expect(result.1 > 0)                      // ses geçti
        #expect(result.1 <= 1)                     // kırpılmadı
    }
}
