#if SILOQUY_REDESIGN
import CoreAudio
import Testing
@testable import Siloquy

struct DevMicrophoneTests {
    private let devices: [(id: AudioDeviceID, uid: String, name: String)] = [
        (1, "internal", "Built-in mic"),
        (2, "headset", "Headset")
    ]

    @Test func followsMacOSWithoutPinningTheFirstMicrophone() {
        let choice = DevMicrophoneChoice.restored(mode: .systemDefault, uid: "internal", priorities: [])
        #expect(choice == .followSystem)
        #expect(choice.resolve(devices: devices, systemDefault: 1, priorities: []) == 1)
        #expect(choice.resolve(devices: devices, systemDefault: 2, priorities: []) == 2)
        #expect(choice.resolve(devices: devices, systemDefault: nil, priorities: []) == nil)
    }

    @Test func aPinnedMicSurvivesDisconnectAndChangingHardwareIDs() {
        let choice = DevMicrophoneChoice.restored(mode: .custom, uid: "headset", priorities: [])
        #expect(choice == .device("headset"))
        #expect(choice.resolve(devices: devices, systemDefault: 1, priorities: []) == 2)
        let other = [(id: AudioDeviceID(2), uid: "other", name: "Headset")]
        #expect(choice.resolve(devices: other, systemDefault: 2, priorities: []) == nil)
        let reconnected = other + [(id: AudioDeviceID(3), uid: "headset", name: "Headset")]
        #expect(choice.resolve(devices: reconnected, systemDefault: 2, priorities: []) == 3)
    }

    @Test func savedPriorityOrderIsKeptAndDoesNotSelectUnlistedDevices() {
        let priorities = [
            PrioritizedDevice(id: "internal", name: "Built-in mic", priority: 1),
            PrioritizedDevice(id: "headset", name: "Headset", priority: 0)
        ]
        let choice = DevMicrophoneChoice.restored(mode: .prioritized, uid: nil, priorities: priorities)
        #expect(choice == .savedPriorities)
        #expect(choice.resolve(devices: devices, systemDefault: 1, priorities: priorities) == 2)
        #expect(choice.resolve(devices: [devices[0]], systemDefault: 1, priorities: priorities) == 1)
        #expect(choice.resolve(devices: [(3, "other", "USB")], systemDefault: 3, priorities: priorities) == nil)
    }

    @Test func incompleteLegacyPreferencesStartOnMacOSInput() {
        #expect(DevMicrophoneChoice.restored(mode: .custom, uid: nil, priorities: []) == .followSystem)
        #expect(DevMicrophoneChoice.restored(mode: .prioritized, uid: "internal", priorities: []) == .followSystem)
    }

    @Test func disconnectCancelsWhenThereIsNoPermittedReplacement() {
        let pinned = DevMicrophoneChoice.device("headset")
        let remaining = [devices[0]]
        #expect(pinned.routeChange(active: 2, devices: remaining, systemDefault: 1, priorities: []) == .interrupted)
        let reused = [(id: AudioDeviceID(2), uid: "other", name: "Headset")]
        #expect(pinned.routeChange(active: 2, devices: reused, systemDefault: 2, priorities: []) == .interrupted)
        let system = DevMicrophoneChoice.followSystem
        #expect(system.routeChange(active: 2, devices: devices, systemDefault: 1, priorities: []) == .unchanged)
        #expect(system.routeChange(active: 2, devices: remaining, systemDefault: 1, priorities: []) == .switchTo(1))
        #expect(system.routeChange(active: 2, devices: remaining, systemDefault: 2, priorities: []) == .interrupted)
        let priorities = [PrioritizedDevice(id: "internal", name: "Built-in mic", priority: 0)]
        let saved = DevMicrophoneChoice.savedPriorities
        #expect(saved.routeChange(active: 2, devices: remaining, systemDefault: nil, priorities: priorities) == .switchTo(1))
        #expect(saved.routeChange(active: 2, devices: remaining, systemDefault: 1, priorities: []) == .interrupted)
    }
}
#endif
