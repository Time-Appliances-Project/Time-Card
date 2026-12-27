.PHONY: check check-remote build-app build-store-candidate archive-store-candidate build-cli-app clean

ARCHS ?= $(shell uname -m)
STORE_DERIVED_DATA ?= .build/xcode-store-candidate
STORE_ARCHIVE ?= .build/TimeCard-Store-Candidate.xcarchive


check-remote:
	cmake -E make_directory .build/remote-tests
	xcrun swiftc -parse-as-library -swift-version 5 \
		App/TimeFlowModels.swift App/RemoteConnectionModels.swift App/RemoteSessionModels.swift App/RemoteSSHTransport.swift App/RemoteCardMonitor.swift \
		Tests/RemoteConnectionTests.swift -o .build/remote-tests/remote-connection-tests
	.build/remote-tests/remote-connection-tests
	xcrun swiftc -parse-as-library -swift-version 5 App/RemoteConnectionModels.swift App/RemoteSSHTransport.swift App/CalibrationSession.swift Tests/CalibrationTests.swift -o .build/remote-tests/calibration-tests
	.build/remote-tests/calibration-tests
	xcrun swiftc -parse-as-library -swift-version 5 -D APP_STORE \
		App/RemoteConnectionModels.swift Tests/RemoteStoreGateTests.swift \
		-o .build/remote-tests/remote-store-gate-tests
	.build/remote-tests/remote-store-gate-tests --remote-host example.invalid

check: check-remote
	xcrun swiftc -O -parse-as-library -swift-version 5 App/TimeFlowModels.swift App/TimingMetrologyModels.swift App/NonlinearDynamicsModels.swift App/ClockDynamicsCapture.swift Tests/NonlinearDynamicsTests.swift -o .build/remote-tests/nonlinear-dynamics-tests
	.build/remote-tests/nonlinear-dynamics-tests
	xcrun swiftc -parse-as-library -swift-version 5 App/TimeFlowModels.swift Tests/TimeFlowTests.swift -o .build/remote-tests/time-flow-tests
	.build/remote-tests/time-flow-tests
	cmake -S . -B .build/cmake -DCMAKE_BUILD_TYPE=Debug
	cmake --build .build/cmake --parallel
	ctest --test-dir .build/cmake --output-on-failure
	cmake -E make_directory .build/cmake/swift-module-cache
	xcrun swiftc -parse-as-library -swift-version 5 \
		-module-cache-path .build/cmake/swift-module-cache \
		App/TimeCardClient.swift App/MotionModels.swift Tests/TimeCardClientTests.swift \
		-framework IOKit -framework CoreFoundation \
		-o .build/cmake/timecard-control-center-model-tests
	.build/cmake/timecard-control-center-model-tests
	xcrun swiftc -parse-as-library -swift-version 5 \
		-module-cache-path .build/cmake/swift-module-cache \
		App/TimeCardClient.swift App/MotionModels.swift App/LEDPolicyModels.swift Tests/LEDPolicyTests.swift \
		-framework IOKit -framework CoreFoundation -o .build/cmake/timecard-led-policy-tests
	.build/cmake/timecard-led-policy-tests
	xcrun swiftc -parse-as-library -swift-version 5 \
		-module-cache-path .build/cmake/swift-module-cache \
		App/MotionModels.swift Tests/MotionStartupTests.swift -o .build/cmake/timecard-motion-startup-tests
	.build/cmake/timecard-motion-startup-tests
	xcrun swiftc -parse-as-library -swift-version 5 \
		-module-cache-path .build/cmake/swift-module-cache \
		App/TimeCardClient.swift App/MotionModels.swift App/AtomicClockModels.swift \
		Tests/WorkspaceUsabilityTests.swift -framework IOKit -framework CoreFoundation \
		-o .build/cmake/timecard-workspace-usability-tests
	.build/cmake/timecard-workspace-usability-tests
	xcrun swiftc -parse-as-library -swift-version 5 \
		-module-cache-path .build/cmake/swift-module-cache \
		App/TimingMetrologyModels.swift App/SA53MetrologyModels.swift App/AtomicClockModels.swift \
		Tests/TimingMetrologyTests.swift -o .build/cmake/timecard-metrology-tests
	.build/cmake/timecard-metrology-tests
	xcrun swiftc -parse-as-library -swift-version 5 \
		-module-cache-path .build/cmake/swift-module-cache \
		App/TimeCardClient.swift App/MotionModels.swift Tests/PPSTests.swift \
		-framework IOKit -framework CoreFoundation -o .build/cmake/timecard-pps-model-tests
	.build/cmake/timecard-pps-model-tests
	xcrun swiftc -parse-as-library -swift-version 5 \
		-module-cache-path .build/cmake/swift-module-cache \
		App/TimeCardClient.swift App/MotionModels.swift App/ConfigurationProfiles.swift App/ConfigurationProfileClient.swift \
		Tests/ConfigurationProfileTests.swift \
		-framework IOKit -framework CoreFoundation \
		-o .build/cmake/timecard-profile-tests
	.build/cmake/timecard-profile-tests
	xcrun swiftc -parse-as-library -swift-version 5 \
		-module-cache-path .build/cmake/swift-module-cache \
		App/TimeCardClient.swift App/MotionModels.swift App/ConfigurationProfiles.swift App/WindowsProfileMigration.swift \
		Tests/WindowsProfileMigrationTests.swift -framework IOKit -framework CoreFoundation \
		-o .build/cmake/timecard-windows-profile-tests
	.build/cmake/timecard-windows-profile-tests
	xcrun swiftc -parse-as-library -swift-version 5 \
		-module-cache-path .build/cmake/swift-module-cache \
		App/TimeCardClient.swift App/MotionModels.swift App/ConfigurationProfiles.swift App/ProfileLibrary.swift \
		Tests/ProfileLibraryTests.swift -framework IOKit -framework CoreFoundation \
		-o .build/cmake/timecard-profile-library-tests
	.build/cmake/timecard-profile-library-tests
	xcrun swiftc -parse-as-library -swift-version 5 \
		-module-cache-path .build/cmake/swift-module-cache \
		App/TimeCardClient.swift App/MotionModels.swift App/AtomicClockModels.swift App/AtomicClockClient.swift \
		Tests/PeripheralTests.swift -framework IOKit -framework CoreFoundation \
		-o .build/cmake/timecard-peripheral-tests
	.build/cmake/timecard-peripheral-tests
	xcrun swiftc -parse-as-library -swift-version 5 \
		-module-cache-path .build/cmake/swift-module-cache \
		App/ReceiverModels.swift App/ReceiverCapture.swift App/TelemetryModels.swift \
		Tests/ReceiverTelemetryTests.swift \
		-o .build/cmake/timecard-receiver-telemetry-tests
	.build/cmake/timecard-receiver-telemetry-tests
	xcrun swiftc -parse-as-library -swift-version 5 \
		-module-cache-path .build/cmake/swift-module-cache \
		App/ReceiverModels.swift App/TimeTrustModels.swift Tests/TimeTrustTests.swift \
		-o .build/cmake/timecard-time-trust-tests
	.build/cmake/timecard-time-trust-tests
	xcrun swiftc -parse-as-library -swift-version 5 \
		-module-cache-path .build/cmake/swift-module-cache \
		App/ReceiverModels.swift App/TimeTrustModels.swift Tests/ReceiverLiveTests.swift \
		-o .build/cmake/timecard-receiver-live-tests
	.build/cmake/timecard-receiver-live-tests
	xcrun swiftc -parse-as-library -swift-version 5 \
		-module-cache-path .build/cmake/swift-module-cache \
		App/SerialSessionModels.swift App/SerialSessionTransport.swift App/SerialSessionController.swift \
		Tests/SerialSessionTests.swift -o .build/cmake/timecard-serial-session-tests
	.build/cmake/timecard-serial-session-tests
	xcrun swift Tests/StoreEntitlementTests.swift
	xcrun swift Tests/PrivacyManifestTests.swift

build-app:
	cmake -E remove_directory \
		"$(CURDIR)/.build/xcode-app/Build/Products/Debug/Time Card Studio.app"
	xcodebuild -project TimeCardMacOS.xcodeproj -scheme TimeCardMacOS \
		-configuration Debug -derivedDataPath .build/xcode-app \
		ARCHS="$(ARCHS)" ONLY_ACTIVE_ARCH=NO CODE_SIGNING_ALLOWED=NO build
	cmake \
		-DTIMECARD_APP_BUNDLE="$(CURDIR)/.build/xcode-app/Build/Products/Debug/Time Card Studio.app" \
		-P Tests/AppBundleTests.cmake

build-cli-app:
	xcodebuild -project TimeCardMacOS.xcodeproj -scheme timecardctl \
		-configuration Debug -derivedDataPath .build/xcode-cli \
		ARCHS="$(ARCHS)" ONLY_ACTIVE_ARCH=NO CODE_SIGNING_ALLOWED=NO build

# Compilation/package check only. This does not sign, install, export or upload.
build-store-candidate:
	xcodebuild -project TimeCardMacOS.xcodeproj -scheme TimeCardMacOS \
		-configuration Release -xcconfig Configuration/AppStore.xcconfig \
		-derivedDataPath "$(STORE_DERIVED_DATA)" \
		ARCHS="arm64 x86_64" ONLY_ACTIVE_ARCH=NO CODE_SIGNING_ALLOWED=NO build
	cmake \
		-DTIMECARD_APP_BUNDLE="$(abspath $(STORE_DERIVED_DATA))/Build/Products/Release/Time Card Studio.app" \
		-P Tests/AppBundleTests.cmake

# Unsigned archive preflight only. Distribution signing is a separate step.
archive-store-candidate:
	xcodebuild -project TimeCardMacOS.xcodeproj -scheme TimeCardMacOS \
		-configuration Release -xcconfig Configuration/AppStore.xcconfig \
		-derivedDataPath "$(STORE_DERIVED_DATA)" \
		-archivePath "$(STORE_ARCHIVE)" \
		ARCHS="arm64 x86_64" ONLY_ACTIVE_ARCH=NO CODE_SIGNING_ALLOWED=NO archive
	cmake \
		-DTIMECARD_APP_ARCHIVE="$(abspath $(STORE_ARCHIVE))" \
		-P Tests/AppArchiveTests.cmake

clean:
	cmake -E remove_directory .build
