# Adobe Experience Platform Edge Network Mobile Extension

[![SPM](https://img.shields.io/github/v/release/adobe/aepsdk-edge-ios?label=SPM&logo=apple&logoColor=white&color=orange)](https://github.com/adobe/aepsdk-edge-ios/releases)
[![CircleCI](https://img.shields.io/circleci/project/github/adobe/aepsdk-edge-ios/main.svg?label=Build&logo=circleci)](https://circleci.com/gh/adobe/workflows/aepsdk-edge-ios)
[![Code Coverage](https://img.shields.io/codecov/c/github/adobe/aepsdk-edge-ios/main.svg?label=Coverage&logo=codecov)](https://codecov.io/gh/adobe/aepsdk-edge-ios/branch/main)

## About this project

The Adobe Experience Platform Edge Network mobile extension enables data transmission to the Edge Network from a mobile application. This extension enables the implementation of Adobe Experience Cloud capabilities, allowing multiple Adobe solutions to be used through a single network call and forwarding the information to Adobe Experience Platform.

The Edge Network mobile extension is part of the [Adobe Experience Platform Mobile SDK](https://developer.adobe.com/client-sdks) and requires the `AEPCore` and `AEPServices` extensions for event handling. The `AEPEdgeIdentity` extension is also required for identity management, such as managing Experience Cloud IDs (ECID).

For more details, see the [Adobe Experience Platform Edge Network](https://developer.adobe.com/client-sdks/documentation/edge-network/) documentation.

## Requirements
- Xcode 15.3 (or newer)
- Swift 5.10 (or newer)

## Installation

The following installation options are currently supported:

### Swift Package Manager

Refer to the [Swift Package Manager documentation](https://github.com/apple/swift-package-manager) for more details.

To add the `AEPEdge` package to the application, select:

**File > Add Package Dependencies** from the Xcode menu.

> [!NOTE]
> Menu options may vary depending on the Xcode version being used.

Enter the repository URL for the `AEPEdge` package: `https://github.com/adobe/aepsdk-edge-ios.git`.

When prompted, specify a version or a range of versions for the version rule.

Alternatively, to add `AEPEdge` directly to the dependencies in a project with a `Package.swift` file, use the following configuration:

```swift
dependencies: [
    .package(url: "https://github.com/adobe/aepsdk-edge-ios.git", .upToNextMajor(from: "5.0.0"))
],
targets: [
    .target(
        name: "YourTarget",
        dependencies: ["AEPEdge"],
        path: "your/path"
    )
]
```

### Binaries

To generate an `AEPEdge.xcframework`, use the following command:

```shell
make archive
```

The generated xcframework will be located in the `build` folder. Drag and drop the `.xcframeworks` into the app target in Xcode.

`AEPEdge.xcframework` links `AEPCore`, `AEPServices` and `AEPRulesEngine` dynamically and does not embed them; add the matching core XCFrameworks from the [aepsdk-core-ios releases](https://github.com/adobe/aepsdk-core-ios/releases) to the app as well.

## Development

The `AEPEdge` framework target in `AEPEdge.xcodeproj` (used by `make archive` to build `AEPEdge.xcframework`) compiles and links against the released core XCFrameworks. To download them after cloning the project, run the following command from the root directory:

```shell
make setup-deps
```

This downloads `AEPCore`, `AEPServices` and `AEPRulesEngine` from the [aepsdk-core-ios release](https://github.com/adobe/aepsdk-core-ios/releases) pinned by `AEPCORE_VERSION` in the `Makefile` into the git-ignored `.deps` folder. `make archive`, `make open` and the other framework build targets run it automatically. To use another core release, pass the version, for example `make setup-deps AEPCORE_VERSION=5.13.0`.

### Open the Xcode project

To open the project in Xcode, run the following command from the root directory of the repository:

```shell
make open
```

### Sample apps

The `TestAppiOS` and `TestApptvOS` sample apps live in the Swift Package Manager project `TestApps/AEPEdgeTestApps/AEPEdgeTestApps.xcodeproj`. It uses this checkout of `AEPEdge` as a local package and fetches `AEPCore`, `AEPEdgeIdentity` and (for `TestAppiOS`) `AEPAssurance` from their GitHub repositories. To open it, or to build both apps, run:

```shell
make open-app
make build-sample-apps
```

### Command line integration

To run all test suites from the command line, use the following command:

```shell
make test
```

Tests run from the Swift Package Manager test project `TestApps/AEPEdgeSPMTests/AEPEdgeSPMTests.xcodeproj`. It uses this checkout of `AEPEdge` as a local package and fetches `AEPCore`, `AEPEdgeIdentity` and the test-only `AEPTestUtils` package from their GitHub repositories; no sibling checkouts are needed. To try a local change in one of those packages, drag its folder into the open project in Xcode (local package override) and do not commit that change.

`AEPTestUtils` is never a dependency of `Package.swift`; run `make check-test-setup` to verify the test setup and that `AEPEdge.xcodeproj` compiles the same files as `Package.swift`. If the repository lives in a privacy-protected folder (for example `~/Documents`), pass a DerivedData path outside of it, for example `make test TEST_DERIVED_DATA=~/Library/Developer/Xcode/DerivedData/AEPEdgeSPMTests`.

### Code style

This project uses [SwiftLint](https://github.com/realm/SwiftLint) to check and enforce Swift style and conventions. Install it with [Homebrew](https://brew.sh) (`brew install swiftlint`); `make lint`, `make lint-autocorrect`, the Xcode build phase and the pre-commit hook use the `swiftlint` found on your `PATH`. Style checks are automatically applied when the `AEPEdge` target is built from Xcode; if SwiftLint is not installed, the build shows a warning instead.

To install the required tools and enable the Git pre-commit hook for automatic style correction on each commit, update the project's Git config `core.hooksPath` by running:

```shell
make setup-tools
```

### Kept until aepsdk-commons is fixed

The GitHub workflows (`build-and-test.yml`, `release.yml`, `update-versions.yml`, `upstream-integration-test.yml`) call the shared [aepsdk-commons](https://github.com/adobe/aepsdk-commons) workflows, which still run CocoaPods steps. Until those steps become optional, this repository keeps a stub `Gemfile` (for `bundle install`) and the no-op `make ci-pod-install` and `make test-podspec` targets. CocoaPods is not used anywhere else.

## Related Projects

| Project | Description |
| --- | --- |
| [Core](https://github.com/adobe/aepsdk-core-ios) | The Core extension represents the foundation of the Adobe Experience Platform Mobile SDK. |
| [Consent for Edge Network](https://github.com/adobe/aepsdk-edgeconsent-ios) | The Consent for Edge Network extension enables consent preferences collection from your mobile app when using the Adobe Experience Platform Mobile SDK and the Edge Network extension. |
| [Identity for Edge Network](https://github.com/adobe/aepsdk-edgeidentity-ios) | The Identity for Edge Network extension enables handling of user identity data from a mobile app when using the Adobe Experience Platform Mobile SDK and the Edge Network extension. |
| [Lifecycle for Edge Network](https://github.com/adobe/aepsdk-core-ios) | The Lifecycle for Edge Network extension enables application lifecycle data collection from your mobile app when using the Adobe Experience Platform Mobile SDK and the Edge Network extension. |
| [Assurance](https://github.com/adobe/aepsdk-assurance-ios) | The Assurance extension helps you inspect, proof, simulate, and validate how you collect data or serve experiences in your mobile app. |

## Contributing

Contributions are welcomed! See the [Contributing Guide](./.github/CONTRIBUTING.md) for more information.

## Licensing

This project is licensed under the Apache V2 License. See [LICENSE](LICENSE) for more information.

## Security policy

See the [SECURITY POLICY](SECURITY.md) for more details.
