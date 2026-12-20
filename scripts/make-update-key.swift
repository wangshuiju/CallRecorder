// 生成一对更新签名密钥（ed25519）。私钥写进 .env，屏幕上只显示公钥。
// 用法：swift scripts/make-update-key.swift <.env 路径>
// 文件已存在时不动它，只显示其中私钥对应的公钥。公钥要写进 scripts/Info.plist 的 SUPublicEDKey。
import CryptoKit
import Foundation

let name = "SPARKLE_PRIVATE_KEY="
func fail(_ s: String) -> Never { FileHandle.standardError.write(Data((s + "\n").utf8)); exit(1) }
guard CommandLine.arguments.count == 2 else { fail("用法：swift scripts/make-update-key.swift <.env 路径>") }
let path = CommandLine.arguments[1]

if !FileManager.default.fileExists(atPath: path) {
    let seed = Curve25519.Signing.PrivateKey().rawRepresentation.base64EncodedString()
    let fd = open(path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
    guard fd >= 0 else { fail("写不了 \(path)：\(String(cString: strerror(errno)))") }
    let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    try file.write(contentsOf: Data("# 小望听听更新包的签名私钥。丢了就没法再给已安装的用户推送更新，泄露了别人就能冒充我们发更新。\n\(name)\(seed)\n".utf8))
    try file.synchronize()
}
guard let line = try String(contentsOfFile: path, encoding: .utf8).split(separator: "\n").first(where: { $0.hasPrefix(name) }),
      let seed = Data(base64Encoded: String(line.dropFirst(name.count))),
      let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: seed) else { fail("\(path) 里没有可用的 \(name)…") }
print(key.publicKey.rawRepresentation.base64EncodedString())
