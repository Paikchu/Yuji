import CryptoKit
import Foundation

let args = CommandLine.arguments
guard args.count == 4, let key = Data(base64Encoded: args[1]),
  let signature = Data(base64Encoded: args[3])
else { exit(2) }
let verifier = try Curve25519.Signing.PublicKey(rawRepresentation: key)
let data = try Data(contentsOf: URL(fileURLWithPath: args[2]))
guard verifier.isValidSignature(signature, for: data) else {
  fputs("Signing key does not match the app's pinned public key.\n", stderr)
  exit(1)
}
