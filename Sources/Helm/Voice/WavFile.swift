// Sources/Helm/Voice/WavFile.swift
import Foundation

enum WavFile {
    /// Writes mono 16-bit PCM samples at `sampleRate` to a .wav file.
    static func write(samples: [Int16], sampleRate: Int, to url: URL) {
        var data = Data()
        let byteRate = sampleRate * 2
        let dataSize = samples.count * 2
        func append(_ s: String) { data.append(s.data(using: .ascii)!) }
        func append32(_ v: UInt32) { var x = v.littleEndian; withUnsafeBytes(of: &x) { data.append(contentsOf: $0) } }
        func append16(_ v: UInt16) { var x = v.littleEndian; withUnsafeBytes(of: &x) { data.append(contentsOf: $0) } }
        append("RIFF"); append32(UInt32(36 + dataSize)); append("WAVE")
        append("fmt "); append32(16); append16(1); append16(1)
        append32(UInt32(sampleRate)); append32(UInt32(byteRate)); append16(2); append16(16)
        append("data"); append32(UInt32(dataSize))
        for s in samples { append16(UInt16(bitPattern: s)) }
        try? data.write(to: url)
    }
}
