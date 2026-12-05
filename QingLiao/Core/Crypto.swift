import Foundation
#if canImport(CommonCrypto)
import CommonCrypto
#endif
#if canImport(CryptoKit)
import CryptoKit
#endif

enum Crypto {
    /// AES-128-ECB + PKCS#7，iLink CDN 用。
    static func aesECB(_ data: Data, key: Data, encrypt: Bool) throws -> Data {
        #if canImport(CommonCrypto)
        guard key.count == kCCKeySizeAES128 else { throw BackendError("AES key 长度不对") }
        var out = Data(count: data.count + kCCBlockSizeAES128)
        let outCapacity = out.count
        var moved = 0
        let status = out.withUnsafeMutableBytes { outPtr in
            data.withUnsafeBytes { inPtr in
                key.withUnsafeBytes { keyPtr in
                    CCCrypt(
                        CCOperation(encrypt ? kCCEncrypt : kCCDecrypt),
                        CCAlgorithm(kCCAlgorithmAES),
                        CCOptions(kCCOptionECBMode | kCCOptionPKCS7Padding),
                        keyPtr.baseAddress, key.count,
                        nil,
                        inPtr.baseAddress, data.count,
                        outPtr.baseAddress, outCapacity,
                        &moved
                    )
                }
            }
        }
        guard status == kCCSuccess else { throw BackendError("AES 处理失败 (\(status))") }
        out.removeSubrange(moved...)
        return out
        #else
        throw BackendError("当前平台没有 CommonCrypto")
        #endif
    }

    static func md5Hex(_ data: Data) -> String {
        #if canImport(CryptoKit)
        return Insecure.MD5.hash(data: data).map { String(format: "%02x", $0) }.joined()
        #else
        return ""
        #endif
    }

    /// PKCS#7 填充后的长度
    static func paddedSize(_ raw: Int) -> Int { (raw / 16 + 1) * 16 }
}
