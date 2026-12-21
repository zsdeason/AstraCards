// swift-tools-version:5.10
import PackageDescription

let package = Package(
  name: "AstraCards", platforms: [.macOS(.v14)],
  products: [
    .library(name: "AstraCards", targets: ["AstraCards"]),
    .library(name: "AstraCardsUI", targets: ["AstraCardsUI"]),
  ],
  targets: [
    .target(name: "AstraCards"), .target(name: "AstraCardsUI", dependencies: ["AstraCards"]),
    .executableTarget(name: "astra-card", dependencies: ["AstraCards"]),
    .executableTarget(name: "astra-cards-demo", dependencies: ["AstraCardsUI"]),
    .testTarget(name: "AstraCardsTests", dependencies: ["AstraCards"], exclude: ["Fixtures"]),
    .testTarget(name: "AstraCardsUITests", dependencies: ["AstraCardsUI"]),
  ])
