import XCTest
import CoreAudio
@testable import BoringMeeting

/// `DeviceChangeWatch` / `WatchedProperty`: pure description of watched CoreAudio properties (no hardware access).
final class DeviceChangeWatchTests: XCTestCase {

    private let unknown = AudioObjectID(kAudioObjectUnknown)
    private let system = AudioObjectID(kAudioObjectSystemObject)
    private let input = kAudioObjectPropertyScopeInput
    private let output = kAudioObjectPropertyScopeOutput

    private func pairs(_ props: [WatchedProperty]) -> Set<[UInt32]> {
        Set(props.map { [$0.object, $0.selector, $0.scope] })
    }

    func testSystemPropertiesAreExactlyThreeGlobalSelectors() {
        let props = DeviceChangeWatch.systemProperties
        XCTAssertEqual(props.count, 3)
        XCTAssertEqual(Set(props.map(\.selector)), [kAudioHardwarePropertyDefaultInputDevice,
                                                    kAudioHardwarePropertyDefaultOutputDevice,
                                                    kAudioHardwarePropertyDevices])
        XCTAssertTrue(props.allSatisfy { $0.scope == kAudioObjectPropertyScopeGlobal && $0.object == system })
    }

    func testSystemPropertiesRepeatedCallsAreEqual() {
        XCTAssertEqual(DeviceChangeWatch.systemProperties, DeviceChangeWatch.systemProperties)
    }

    func testDevicePropertiesSelectorSet() {
        let device: AudioObjectID = 42
        let props = DeviceChangeWatch.deviceProperties(for: device)
        let expected: Set<[UInt32]> = [
            [device, kAudioDevicePropertyDataSource, input],
            [device, kAudioDevicePropertyDataSource, output],
            [device, kAudioDevicePropertyStreamConfiguration, input],
            [device, kAudioDevicePropertyJackIsConnected, input],
            [device, kAudioDevicePropertyJackIsConnected, output]
        ]
        XCTAssertEqual(pairs(props), expected)
        XCTAssertEqual(props.count, expected.count, "no duplicates")
    }

    func testUnknownDeviceHasNoDeviceProperties() {
        XCTAssertTrue(DeviceChangeWatch.deviceProperties(for: unknown).isEmpty)
    }

    func testSameDeviceAsInputAndOutputIsDeduplicated() {
        let props = DeviceChangeWatch.properties(inputDevice: 42, outputDevice: 42)
        XCTAssertEqual(props.count, Set(props).count)
        XCTAssertEqual(pairs(props).count, props.count)
        XCTAssertEqual(props.count, 3 + 5)
        XCTAssertEqual(props.filter { $0.object == 42 }.count, 5)
    }

    func testTwoDifferentDevicesGetOwnEntries() {
        let props = DeviceChangeWatch.properties(inputDevice: 42, outputDevice: 43)
        XCTAssertEqual(props.count, 3 + 10)
        XCTAssertEqual(Set(props.filter { $0.object == 42 }), Set(DeviceChangeWatch.deviceProperties(for: 42)))
        XCTAssertEqual(Set(props.filter { $0.object == 43 }), Set(DeviceChangeWatch.deviceProperties(for: 43)))
        XCTAssertEqual(props.count, Set(props).count)
    }

    func testUnknownDevicesProduceOnlySystemProperties() {
        let props = DeviceChangeWatch.properties(inputDevice: unknown, outputDevice: unknown)
        XCTAssertEqual(Set(props), Set(DeviceChangeWatch.systemProperties))
        XCTAssertEqual(props.count, 3)
    }

    func testOneUnknownDeviceOnlyKnownOneGetsEntries() {
        let a = DeviceChangeWatch.properties(inputDevice: 42, outputDevice: unknown)
        let b = DeviceChangeWatch.properties(inputDevice: unknown, outputDevice: 42)
        XCTAssertEqual(a.count, 8)
        XCTAssertEqual(Set(a), Set(b))
        XCTAssertFalse(a.contains { $0.object == unknown })
    }

    func testSystemPropertiesAlwaysIncluded() {
        let props = DeviceChangeWatch.properties(inputDevice: 7, outputDevice: 9)
        XCTAssertTrue(Set(DeviceChangeWatch.systemProperties).isSubset(of: Set(props)))
    }

    func testRepeatedCallsAreIdempotent() {
        XCTAssertEqual(DeviceChangeWatch.properties(inputDevice: 7, outputDevice: 9),
                       DeviceChangeWatch.properties(inputDevice: 7, outputDevice: 9))
    }

    func testWatchedPropertyAddressUsesMainElement() {
        let p = WatchedProperty(object: 5, selector: kAudioDevicePropertyDataSource, scope: input)
        XCTAssertEqual(p.address.mSelector, kAudioDevicePropertyDataSource)
        XCTAssertEqual(p.address.mScope, input)
        XCTAssertEqual(p.address.mElement, kAudioObjectPropertyElementMain)
    }

    func testFourCCKnownSelectors() {
        XCTAssertEqual(DeviceChangeWatch.fourCC(kAudioHardwarePropertyDefaultInputDevice), "dIn ")
        XCTAssertEqual(DeviceChangeWatch.fourCC(kAudioHardwarePropertyDevices), "dev#")
    }

    func testFourCCDoesNotCrashOnOddValues() {
        for value: UInt32 in [0, 1, 0x00010203, 0xFFFF_FFFF, 0x7F7F_7F7F, 0x1F20_2020] {
            XCTAssertFalse(DeviceChangeWatch.fourCC(value).isEmpty, "value \(value)")
        }
    }

    // MARK: - extended flag

    private var singleDefaultInput: WatchedProperty {
        WatchedProperty(object: system, selector: kAudioHardwarePropertyDefaultInputDevice,
                        scope: kAudioObjectPropertyScopeGlobal)
    }

    func testBasicPropertiesIsOnlyDefaultInput() {
        XCTAssertEqual(DeviceChangeWatch.basicProperties, [singleDefaultInput])
    }

    func testNonExtendedReturnsSingleEntryForAnyDevices() {
        for (i, o) in [(AudioObjectID(42), AudioObjectID(42)), (42, 43), (unknown, unknown), (42, unknown)] {
            let props = DeviceChangeWatch.properties(inputDevice: i, outputDevice: o, extended: false)
            XCTAssertEqual(props, [singleDefaultInput], "input \(i) output \(o)")
        }
    }

    func testExtendedTrueEqualsDefaultBehaviour() {
        XCTAssertEqual(DeviceChangeWatch.properties(inputDevice: 42, outputDevice: 43, extended: true),
                       DeviceChangeWatch.properties(inputDevice: 42, outputDevice: 43))
        XCTAssertEqual(DeviceChangeWatch.properties(inputDevice: 42, outputDevice: 42, extended: true).count, 8)
    }

    @MainActor
    func testListenerWatchesExtendedFlag() {
        XCTAssertFalse(DefaultInputListener().watchesExtended)
        XCTAssertTrue(DefaultInputListener(watchesExtended: true).watchesExtended)
    }
}
