export EXTENSION_NAME = AEPEdge
PROJECT_NAME = $(EXTENSION_NAME)
SCHEME_NAME_XCFRAMEWORK = AEPEdgeXCF
TEST_APP_IOS_SCHEME = TestAppiOS
TEST_APP_TVOS_SCHEME = TestApptvOS
# The sample apps live in an SPM-only project: AEPEdge is the local package, AEPCore, AEPEdgeIdentity
# and AEPAssurance come from their remote packages.
TEST_APP_PROJECT = TestApps/AEPEdgeTestApps/AEPEdgeTestApps.xcodeproj
# Tests run from the SPM test project: AEPEdge is the local package, AEPCore, AEPEdgeIdentity
# and AEPTestUtils come from their remote packages.
TEST_PROJECT = TestApps/AEPEdgeSPMTests/AEPEdgeSPMTests.xcodeproj
# Keep DerivedData outside of TCC-protected folders (e.g. ~/Documents) so the simulator can load test bundles.
TEST_DERIVED_DATA ?= build/out

# The AEPEdge framework target (AEPEdge.xcodeproj) compiles and links against the released core
# XCFrameworks. `make setup-deps` downloads them from the aepsdk-core-ios GitHub release into
# $(DEPS_DIR) (gitignored); they are linked with "Do Not Embed", so AEPEdge.xcframework only
# references them via @rpath (they are not embedded or statically linked).
AEPCORE_VERSION ?= 5.13.0
DEPS_DIR = .deps
DEPS_XCFRAMEWORKS = AEPCore AEPServices AEPRulesEngine
DEPS_RELEASE_URL = https://github.com/adobe/aepsdk-core-ios/releases/download/$(AEPCORE_VERSION)

CURR_DIR := ${CURDIR}
IOS_SIMULATOR_ARCHIVE_PATH = $(CURR_DIR)/build/ios_simulator.xcarchive/Products/Library/Frameworks/
IOS_SIMULATOR_ARCHIVE_DSYM_PATH = $(CURR_DIR)/build/ios_simulator.xcarchive/dSYMs/
IOS_ARCHIVE_PATH = $(CURR_DIR)/build/ios.xcarchive/Products/Library/Frameworks/
IOS_ARCHIVE_DSYM_PATH = $(CURR_DIR)/build/ios.xcarchive/dSYMs/
TVOS_SIMULATOR_ARCHIVE_PATH = $(CURR_DIR)/build/tvos_simulator.xcarchive/Products/Library/Frameworks/
TVOS_SIMULATOR_ARCHIVE_DSYM_PATH = $(CURR_DIR)/build/tvos_simulator.xcarchive/dSYMs/
TVOS_ARCHIVE_PATH = $(CURR_DIR)/build/tvos.xcarchive/Products/Library/Frameworks/
TVOS_ARCHIVE_DSYM_PATH = $(CURR_DIR)/build/tvos.xcarchive/dSYMs/

# CI variables - using values with defaults. Set defaults to values that are most useful for local development.
IOS_DEVICE_NAME ?= iPhone 18 Pro
# If OS version is not specified, uses the first device name match in the list of available simulators
IOS_VERSION ?= 
ifeq ($(strip $(IOS_VERSION)),)
    IOS_DESTINATION = "platform=iOS Simulator,name=$(IOS_DEVICE_NAME)"
else
    IOS_DESTINATION = "platform=iOS Simulator,name=$(IOS_DEVICE_NAME),OS=$(IOS_VERSION)"
endif

TVOS_DEVICE_NAME ?= Apple TV 4K (3rd generation)
# If OS version is not specified, uses the first device name match in the list of available simulators
TVOS_VERSION ?=
ifeq ($(strip $(TVOS_VERSION)),)
	TVOS_DESTINATION = "platform=tvOS Simulator,name=$(TVOS_DEVICE_NAME)"
else
	TVOS_DESTINATION = "platform=tvOS Simulator,name=$(TVOS_DEVICE_NAME),OS=$(TVOS_VERSION)"
endif

setup-tools: install-githook

setup: setup-deps

# Downloads the pinned core release XCFrameworks into $(DEPS_DIR). Re-downloads when AEPCORE_VERSION changes.
setup-deps:
	@if [ "$$(cat $(DEPS_DIR)/.version 2>/dev/null)" = "$(AEPCORE_VERSION)" ]; then \
		echo "Core XCFrameworks $(AEPCORE_VERSION) already in $(DEPS_DIR)"; \
	else \
		set -e; \
		rm -rf $(DEPS_DIR) && mkdir -p $(DEPS_DIR); \
		for f in $(DEPS_XCFRAMEWORKS); do \
			echo "Downloading $$f.xcframework $(AEPCORE_VERSION)"; \
			curl -sSfL -o $(DEPS_DIR)/$$f.xcframework.zip $(DEPS_RELEASE_URL)/$$f.xcframework.zip; \
			unzip -q -o $(DEPS_DIR)/$$f.xcframework.zip -d $(DEPS_DIR); \
			rm $(DEPS_DIR)/$$f.xcframework.zip; \
		done; \
		echo "$(AEPCORE_VERSION)" > $(DEPS_DIR)/.version; \
	fi

clean:
	rm -rf build

clean-deps:
	rm -rf $(DEPS_DIR)

open: setup-deps
	open $(PROJECT_NAME).xcodeproj

ci-archive: archive

archive: _archive

_archive: clean setup-deps build-ios build-tvos
	@echo "######################################################################"
	@echo "### Generating iOS and tvOS Frameworks for $(PROJECT_NAME)"
	@echo "######################################################################"
	xcodebuild -create-xcframework -framework "$(IOS_SIMULATOR_ARCHIVE_PATH)$(PROJECT_NAME).framework" -debug-symbols "$(IOS_SIMULATOR_ARCHIVE_DSYM_PATH)$(PROJECT_NAME).framework.dSYM" \
	-framework "$(TVOS_SIMULATOR_ARCHIVE_PATH)$(PROJECT_NAME).framework" -debug-symbols "$(TVOS_SIMULATOR_ARCHIVE_DSYM_PATH)$(PROJECT_NAME).framework.dSYM" \
	-framework "$(IOS_ARCHIVE_PATH)$(PROJECT_NAME).framework" -debug-symbols "$(IOS_ARCHIVE_DSYM_PATH)$(PROJECT_NAME).framework.dSYM" \
	-framework "$(TVOS_ARCHIVE_PATH)$(PROJECT_NAME).framework" -debug-symbols "$(TVOS_ARCHIVE_DSYM_PATH)$(PROJECT_NAME).framework.dSYM" -output ./build/$(PROJECT_NAME).xcframework
	
build-ios: setup-deps
	@echo "######################################################################"
	@echo "### Building iOS archive"
	@echo "######################################################################"
	xcodebuild archive -project $(PROJECT_NAME).xcodeproj -scheme $(SCHEME_NAME_XCFRAMEWORK) -archivePath "./build/ios.xcarchive" -sdk iphoneos -destination="iOS" SKIP_INSTALL=NO BUILD_LIBRARY_FOR_DISTRIBUTION=YES ADB_SKIP_LINT=YES
	xcodebuild archive -project $(PROJECT_NAME).xcodeproj -scheme $(SCHEME_NAME_XCFRAMEWORK) -archivePath "./build/ios_simulator.xcarchive" -sdk iphonesimulator -destination="iOS Simulator" SKIP_INSTALL=NO BUILD_LIBRARY_FOR_DISTRIBUTION=YES ADB_SKIP_LINT=YES

build-tvos: setup-deps
	@echo "######################################################################"
	@echo "### Building tvOS archive"
	@echo "######################################################################"
	xcodebuild archive -project $(PROJECT_NAME).xcodeproj -scheme $(SCHEME_NAME_XCFRAMEWORK) -archivePath "./build/tvos.xcarchive" -sdk appletvos -destination="tvOS" SKIP_INSTALL=NO BUILD_LIBRARY_FOR_DISTRIBUTION=YES ADB_SKIP_LINT=YES
	xcodebuild archive -project $(PROJECT_NAME).xcodeproj -scheme $(SCHEME_NAME_XCFRAMEWORK) -archivePath "./build/tvos_simulator.xcarchive" -sdk appletvsimulator -destination="tvOS Simulator" SKIP_INSTALL=NO BUILD_LIBRARY_FOR_DISTRIBUTION=YES ADB_SKIP_LINT=YES

zip:
	cd build && zip -r -X $(PROJECT_NAME).xcframework.zip $(PROJECT_NAME).xcframework/
	swift package compute-checksum build/$(PROJECT_NAME).xcframework.zip

open-app:
	open $(TEST_APP_PROJECT)

build-sample-apps: build-app

build-app:
	@echo "######################################################################"
	@echo "### Building $(TEST_APP_IOS_SCHEME)"
	@echo "######################################################################"
	xcodebuild clean build -project $(TEST_APP_PROJECT) -scheme $(TEST_APP_IOS_SCHEME) -destination 'generic/platform=iOS Simulator'

	@echo "######################################################################"
	@echo "### Building $(TEST_APP_TVOS_SCHEME)"
	@echo "######################################################################"
	xcodebuild clean build -project $(TEST_APP_PROJECT) -scheme $(TEST_APP_TVOS_SCHEME) -destination 'generic/platform=tvOS Simulator'

test: unit-test-ios functional-test-ios unit-test-tvos functional-test-tvos

unit-test-ios:
	@echo "######################################################################"
	@echo "### Unit Testing iOS"
	@echo "######################################################################"
	rm -rf build/reports/iosUnitResults.xcresult
	xcodebuild test -project $(TEST_PROJECT) -scheme "UnitTests" -destination $(IOS_DESTINATION) -derivedDataPath $(TEST_DERIVED_DATA) -resultBundlePath build/reports/iosUnitResults.xcresult -enableCodeCoverage YES

functional-test-ios:
	@echo "######################################################################"
	@echo "### Functional Testing iOS"
	@echo "######################################################################"
	rm -rf build/reports/iosFunctionalResults.xcresult
	xcodebuild test -project $(TEST_PROJECT) -scheme "FunctionalTests" -destination $(IOS_DESTINATION) -derivedDataPath $(TEST_DERIVED_DATA) -resultBundlePath build/reports/iosFunctionalResults.xcresult -enableCodeCoverage YES

unit-test-tvos:
	@echo "######################################################################"
	@echo "### Unit Testing tvOS"
	@echo "######################################################################"
	rm -rf build/reports/tvosUnitResults.xcresult
	xcodebuild test -project $(TEST_PROJECT) -scheme "UnitTests" -destination $(TVOS_DESTINATION) -derivedDataPath $(TEST_DERIVED_DATA) -resultBundlePath build/reports/tvosUnitResults.xcresult -enableCodeCoverage YES

functional-test-tvos:
	@echo "######################################################################"
	@echo "### Functional Testing tvOS"
	@echo "######################################################################"
	rm -rf build/reports/tvosFunctionalResults.xcresult
	xcodebuild test -project $(TEST_PROJECT) -scheme "FunctionalTests" -destination $(TVOS_DESTINATION) -derivedDataPath $(TEST_DERIVED_DATA) -resultBundlePath build/reports/tvosFunctionalResults.xcresult -enableCodeCoverage YES

# Verifies Package.swift ships no test code and every test file is in the SPM test project.
check-test-setup:
	(sh ./Script/check-test-setup.sh)

# CI alias for build and test workflow
integration-test-ios: upstream-integration-test-ios

# Runs the Edge Network (Konductor) integration tests from the SPM test project
# Usage: 
# make upstream-integration-test-ios MOBILE_PROPERTY_ID=<property_id> EDGE_LOCATION_HINT=<location_hint>
# If MOBILE_PROPERTY_ID is not specified, test target will use its default value.
.SILENT: upstream-integration-test-ios # Silences Makefile's automatic echo of commands
upstream-integration-test-ios:
	if [ -z "$$EDGE_ENVIRONMENT" ]; then \
		echo ''; \
		echo '-------------------------- WARNING -------------------------------'; \
		echo 'EDGE_ENVIRONMENT was NOT set; the test will use its default value.'; \
		echo '------------------------------------------------------------------'; \
		echo ''; \
	fi; \
	rm -rf build/reports/iosIntegrationUpstreamResults.xcresult; \
	xcodebuild test \
	-project $(TEST_PROJECT) \
	-scheme UpstreamIntegrationTests \
	-destination $(IOS_DESTINATION) \
	-derivedDataPath $(TEST_DERIVED_DATA) \
	-resultBundlePath build/reports/iosIntegrationUpstreamResults.xcresult \
	-enableCodeCoverage YES \
	TAGS_MOBILE_PROPERTY_ID=$(TAGS_MOBILE_PROPERTY_ID) \
	EDGE_LOCATION_HINT=$(EDGE_LOCATION_HINT)

install-githook:
	git config core.hooksPath .githooks

lint-autocorrect:
	swiftlint --fix

lint:
	swiftlint lint Sources TestApps

# CocoaPods is no longer supported. These no-op targets remain only because the shared
# adobe/aepsdk-commons workflows (ios-setup-dependencies-action, ios-release.yml) still call them.
ci-pod-install:
	@echo "CocoaPods is no longer supported; skipping pod install."

test-podspec:
	@echo "CocoaPods is no longer supported; skipping podspec verification."

test-SPM-integration:
	sh ./Script/test-SPM.sh

# Builds the AEPEdge target in Swift 6 language mode. AEPEDGE_SWIFT_VERSION is
# only referenced by the AEPEdge target, so the prebuilt core dependencies keep their own modes.
build-swift6: setup-deps
	xcodebuild build -project $(PROJECT_NAME).xcodeproj -scheme $(PROJECT_NAME) -destination 'generic/platform=iOS Simulator' AEPEDGE_SWIFT_VERSION=6.0 ADB_SKIP_LINT=YES
	xcodebuild build -project $(PROJECT_NAME).xcodeproj -scheme $(PROJECT_NAME) -destination 'generic/platform=tvOS Simulator' AEPEDGE_SWIFT_VERSION=6.0 ADB_SKIP_LINT=YES

# Compiles a Swift 6 consumer that calls the public completion-handler APIs with
# plain closures from @MainActor code (protects the @Sendable contract). The
# consumer target is built in Swift 6 language mode; AEPEdge and its dependencies
# keep their own declared language modes, matching a real Swift 6 app's build.

test-swift6-consumer:
	sh ./Script/test-swift6-consumer.sh

# Compile-only build of the package on the minimum supported toolchain (Xcode 15.3+/Swift 5.10).
# Uses swift build because Xcode 15.4 cannot open project files written by newer Xcode versions.
build-min-toolchain:
	swift build --scratch-path build/min-toolchain-ios --sdk "$$(xcrun --sdk iphonesimulator --show-sdk-path)" --triple arm64-apple-ios15.0-simulator
	swift build --scratch-path build/min-toolchain-tvos --sdk "$$(xcrun --sdk appletvsimulator --show-sdk-path)" --triple arm64-apple-tvos15.0-simulator
