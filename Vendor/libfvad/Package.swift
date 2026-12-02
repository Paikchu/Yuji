// swift-tools-version: 5.9
import PackageDescription

let package = Package(
  name: "libfvad",
  products: [.library(name: "CFVAD", targets: ["CFVAD"])],
  targets: [
    .target(name: "CFVAD", path: ".", sources: ["src"], publicHeadersPath: "include")
  ])
