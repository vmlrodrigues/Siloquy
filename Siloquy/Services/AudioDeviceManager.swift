import Foundation
import CoreAudio
import AVFoundation
import os

struct PrioritizedDevice: Codable, Identifiable {
    let id: String
    let name: String
    let priority: Int
}

enum AudioInputMode: String, CaseIterable {
    case systemDefault = "System Default"
    case custom = "Custom Device"
    case prioritized = "Prioritized"
}

#if SILOQUY_REDESIGN
/// A Core Audio ID can change when a microphone reconnects. Only the UID
/// identifies the same physical input between sessions.
enum DevMicrophoneChoice: Hashable {
    case followSystem
    case device(String)
    case savedPriorities

    static func restored(mode: AudioInputMode, uid: String?, priorities: [PrioritizedDevice]) -> Self {
        switch mode {
        case .custom:
            if let uid, !uid.isEmpty { return .device(uid) }
        case .prioritized:
            if !priorities.isEmpty { return .savedPriorities }
        case .systemDefault:
            break
        }
        return .followSystem
    }

    func resolve(
        devices: [(id: AudioDeviceID, uid: String, name: String)],
        systemDefault: AudioDeviceID?,
        priorities: [PrioritizedDevice]
    ) -> AudioDeviceID? {
        switch self {
        case .followSystem:
            return systemDefault
        case .device(let uid):
            return devices.first { $0.uid == uid }?.id
        case .savedPriorities:
            for item in priorities.sorted(by: { $0.priority < $1.priority }) {
                if let device = devices.first(where: { $0.uid == item.id }) { return device.id }
            }
            return nil
        }
    }

    enum RouteChange: Equatable {
        case unchanged
        case switchTo(AudioDeviceID)
        case interrupted
    }

    func routeChange(
        active: AudioDeviceID,
        devices: [(id: AudioDeviceID, uid: String, name: String)],
        systemDefault: AudioDeviceID?,
        priorities: [PrioritizedDevice]
    ) -> RouteChange {
        if let connected = devices.first(where: { $0.id == active }) {
            if case .device(let uid) = self, uid != connected.uid {
                // The same Core Audio ID now belongs to different hardware.
                return .interrupted
            }
            return .unchanged
        }
        guard let next = resolve(devices: devices, systemDefault: systemDefault, priorities: priorities),
              devices.contains(where: { $0.id == next }) else { return .interrupted }
        return .switchTo(next)
    }
}

extension Notification.Name {
    static let recordingInputLost = Notification.Name("recordingInputLost")
}
#endif

class AudioDeviceManager: ObservableObject {
    private let logger = Logger(subsystem: "com.victorrodrigues.siloquy", category: "AudioDeviceManager")
    @Published var availableDevices: [(id: AudioDeviceID, uid: String, name: String)] = []
    @Published var selectedDeviceID: AudioDeviceID?
    #if SILOQUY_REDESIGN
    @Published private(set) var microphoneChoice = DevMicrophoneChoice.followSystem
    private var deviceListener: AudioObjectPropertyListenerBlock?
    var inputMode: AudioInputMode {
        switch microphoneChoice {
        case .followSystem: return .systemDefault
        case .savedPriorities: return .prioritized
        case .device: return .custom
        }
    }
    #else
    @Published var inputMode: AudioInputMode = .custom
    #endif
    @Published var prioritizedDevices: [PrioritizedDevice] = []

    #if SILOQUY_REDESIGN
    var isRecordingActive = false {
        didSet {
            // Do not retarget an existing recording when the system default changes.
            selectedDeviceID = isRecordingActive ? preferredDeviceID() : nil
        }
    }
    #else
    var isRecordingActive: Bool = false
    #endif

    static let shared = AudioDeviceManager()

    init() {
        loadPrioritizedDevices()

        #if SILOQUY_REDESIGN
        let savedMode = UserDefaults.standard.audioInputModeRawValue.flatMap(AudioInputMode.init(rawValue:))
        microphoneChoice = .restored(mode: savedMode ?? .systemDefault,
                                     uid: UserDefaults.standard.selectedAudioDeviceUID,
                                     priorities: prioritizedDevices)
        loadAvailableDevices()
        #else
        if let savedMode = UserDefaults.standard.audioInputModeRawValue,
           let mode = AudioInputMode(rawValue: savedMode) {
            inputMode = mode
        } else {
            inputMode = .systemDefault
        }

        loadAvailableDevices { [weak self] in
            self?.initializeSelectedDevice()
        }
        #endif

        setupDeviceChangeNotifications()
    }

    /// Returns the current system default input device from macOS
    func getSystemDefaultDevice() -> AudioDeviceID? {
        var deviceID = AudioDeviceID(0)
        var propertySize = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &propertySize,
            &deviceID
        )

        guard status == noErr, deviceID != 0 else {
            logger.error("Failed to get system default device: \(status, privacy: .public)")
            return nil
        }
        return deviceID
    }

    func getSystemDefaultDeviceName() -> String? {
        guard let deviceID = getSystemDefaultDevice() else { return nil }
        return getDeviceName(deviceID: deviceID)
    }
    
    #if SILOQUY_REDESIGN
    func selectMicrophone(_ choice: DevMicrophoneChoice) {
        guard !isRecordingActive, choice != microphoneChoice else { return }
        switch choice {
        case .followSystem:
            break
        case .device(let uid):
            guard availableDevices.contains(where: { $0.uid == uid }) else { return }
            UserDefaults.standard.selectedAudioDeviceUID = uid
        case .savedPriorities:
            guard !prioritizedDevices.isEmpty else { return }
        }
        microphoneChoice = choice
        UserDefaults.standard.audioInputModeRawValue = inputMode.rawValue
        notifyDeviceChange()
    }

    private func preferredDeviceID() -> AudioDeviceID? {
        microphoneChoice.resolve(devices: availableDevices,
                                 systemDefault: microphoneChoice == .followSystem ? getSystemDefaultDevice() : nil,
                                 priorities: prioritizedDevices)
    }

    func getCurrentDevice() -> AudioDeviceID {
        (isRecordingActive ? selectedDeviceID : preferredDeviceID()) ?? 0
    }

    var microphoneSummary: String {
        let id = getCurrentDevice()
        guard id != 0 else {
            return microphoneChoice == .followSystem ? "No microphone available" : "Saved microphone unavailable"
        }
        return availableDevices.first(where: { $0.id == id })?.name ?? getDeviceName(deviceID: id) ?? "Microphone"
    }

    var microphoneUnavailableReason: String? {
        guard getCurrentDevice() == 0 else { return nil }
        if microphoneChoice == .followSystem {
            return "Connect a microphone or select a sound input in System Settings."
        }
        return "Reconnect your microphone or choose Follow macOS in Siloquy settings."
    }
    #else
    private func initializeSelectedDevice() {
        switch inputMode {
        case .systemDefault:
            logger.notice("🎙️ Using System Default mode")
        case .prioritized:
            selectHighestPriorityAvailableDevice()
        case .custom:
            if let savedUID = UserDefaults.standard.selectedAudioDeviceUID {
                if let device = availableDevices.first(where: { $0.uid == savedUID }) {
                    selectedDeviceID = device.id
                } else {
                    logger.warning("🎙️ Saved device UID \(savedUID, privacy: .public) is no longer available")
                    UserDefaults.standard.removeObject(forKey: UserDefaults.Keys.selectedAudioDeviceUID)
                    fallbackToDefaultDevice()
                }
            } else {
                fallbackToDefaultDevice()
            }
        }
    }
    
    private func isDeviceAvailable(_ deviceID: AudioDeviceID) -> Bool {
        return availableDevices.contains { $0.id == deviceID }
    }
    
    private func fallbackToDefaultDevice() {
        logger.notice("🎙️ Current device unavailable, selecting new device...")

        guard let newDeviceID = findBestAvailableDevice() else {
            logger.error("No input devices available!")
            selectedDeviceID = nil
            notifyDeviceChange()
            return
        }

        let newDeviceName = getDeviceName(deviceID: newDeviceID) ?? "Unknown Device"
        logger.notice("🎙️ Auto-selecting new device: \(newDeviceName, privacy: .public)")
        selectDevice(id: newDeviceID)
    }

    func findBestAvailableDevice() -> AudioDeviceID? {
        if let device = availableDevices.first(where: { isBuiltInDevice($0.id) }) {
            return device.id
        }
        if let device = availableDevices.first {
            logger.warning("🎙️ No built-in device found, using: \(device.name, privacy: .public)")
            return device.id
        }
        return nil
    }

    private func isBuiltInDevice(_ deviceID: AudioDeviceID) -> Bool {
        guard let uid = getDeviceUID(deviceID: deviceID) else {
            return false
        }
        return uid.contains("BuiltIn")
    }
    
    #endif

    func loadAvailableDevices(completion: (() -> Void)? = nil) {
        var propertySize: UInt32 = 0
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        
        var result = AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &propertySize
        )
        
        let deviceCount = Int(propertySize) / MemoryLayout<AudioDeviceID>.size
        
        var deviceIDs = [AudioDeviceID](repeating: 0, count: deviceCount)
        
        result = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &propertySize,
            &deviceIDs
        )
        
        if result != noErr {
            logger.error("Error getting audio devices: \(result, privacy: .public)")
            return
        }
        
        let devices = deviceIDs.compactMap { deviceID -> (id: AudioDeviceID, uid: String, name: String)? in
            guard let name = getDeviceName(deviceID: deviceID),
                  let uid = getDeviceUID(deviceID: deviceID),
                  isValidInputDevice(deviceID: deviceID) else {
                return nil
            }
            return (id: deviceID, uid: uid, name: name)
        }
        
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.availableDevices = devices.map { ($0.id, $0.uid, $0.name) }
            #if !SILOQUY_REDESIGN
            if let currentID = self.selectedDeviceID, !devices.contains(where: { $0.id == currentID }) {
                self.logger.warning("🎙️ Currently selected device is no longer available")
                if !self.isRecordingActive {
                    if self.inputMode == .prioritized {
                        self.selectHighestPriorityAvailableDevice()
                    } else {
                        self.fallbackToDefaultDevice()
                    }
                }
            }
            #endif
            completion?()
        }
    }
    
    func getDeviceName(deviceID: AudioDeviceID) -> String? {
        let name: CFString? = getDeviceProperty(deviceID: deviceID,
                                              selector: kAudioDevicePropertyDeviceNameCFString)
        return name as String?
    }
    
    private func isValidInputDevice(deviceID: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )

        var propertySize: UInt32 = 0
        var result = AudioObjectGetPropertyDataSize(
            deviceID,
            &address,
            0,
            nil,
            &propertySize
        )

        if result != noErr {
            logger.error("Error checking input capability for device \(deviceID, privacy: .public): \(result, privacy: .public)")
            return false
        }

        let bufferList = UnsafeMutablePointer<AudioBufferList>.allocate(capacity: Int(propertySize))
        defer { bufferList.deallocate() }

        result = AudioObjectGetPropertyData(
            deviceID,
            &address,
            0,
            nil,
            &propertySize,
            bufferList
        )

        if result != noErr {
            logger.error("Error getting stream configuration for device \(deviceID, privacy: .public): \(result, privacy: .public)")
            return false
        }

        let bufferCount = Int(bufferList.pointee.mNumberBuffers)
        return bufferCount > 0
    }

    #if !SILOQUY_REDESIGN
    func selectDevice(id: AudioDeviceID) {
        if let deviceToSelect = availableDevices.first(where: { $0.id == id }) {
            let uid = deviceToSelect.uid
            DispatchQueue.main.async {
                self.selectedDeviceID = id
                UserDefaults.standard.selectedAudioDeviceUID = uid
                self.notifyDeviceChange()
            }
        } else {
            logger.error("Attempted to select unavailable device: \(id, privacy: .public)")
            fallbackToDefaultDevice()
        }
    }

    func selectDeviceAndSwitchToCustomMode(id: AudioDeviceID) {
        if let deviceToSelect = availableDevices.first(where: { $0.id == id }) {
            let uid = deviceToSelect.uid
            DispatchQueue.main.async {
                self.inputMode = .custom
                self.selectedDeviceID = id
                UserDefaults.standard.audioInputModeRawValue = AudioInputMode.custom.rawValue
                UserDefaults.standard.selectedAudioDeviceUID = uid
                self.notifyDeviceChange()
            }
        } else {
            logger.error("Attempted to select unavailable device: \(id, privacy: .public)")
            fallbackToDefaultDevice()
        }
    }

    func selectInputMode(_ mode: AudioInputMode) {
        inputMode = mode
        UserDefaults.standard.audioInputModeRawValue = mode.rawValue

        switch mode {
        case .systemDefault:
            break
        case .custom:
            if selectedDeviceID == nil {
                if let firstDevice = availableDevices.first {
                    selectDevice(id: firstDevice.id)
                }
            }
        case .prioritized:
            if selectedDeviceID == nil {
                selectHighestPriorityAvailableDevice()
            }
        }

        notifyDeviceChange()
    }
    
    func getCurrentDevice() -> AudioDeviceID {
        switch inputMode {
        case .systemDefault:
            return getSystemDefaultDevice() ?? findBestAvailableDevice() ?? 0
        case .custom:
            if let id = selectedDeviceID, isDeviceAvailable(id) {
                return id
            }
            return findBestAvailableDevice() ?? 0
        case .prioritized:
            let sortedDevices = prioritizedDevices.sorted { $0.priority < $1.priority }
            for device in sortedDevices {
                if let available = availableDevices.first(where: { $0.uid == device.id }) {
                    return available.id
                }
            }
            return findBestAvailableDevice() ?? 0
        }
    }
    
    #endif

    private func loadPrioritizedDevices() {
        if let data = UserDefaults.standard.prioritizedDevicesData,
           let devices = try? JSONDecoder().decode([PrioritizedDevice].self, from: data) {
            prioritizedDevices = devices
        }
    }
    
    #if SILOQUY_REDESIGN
    private static let watchedProperties = [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultInputDevice]

    private func setupDeviceChangeNotifications() {
        // A change in Sound settings can leave the device list exactly as it was.
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.loadAvailableDevices { [weak self] in self?.inputsDidChange() }
        }
        deviceListener = listener
        for property in Self.watchedProperties {
            var address = createPropertyAddress(selector: property)
            let status = AudioObjectAddPropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject), &address, .main, listener
            )
            if status != noErr {
                logger.error("Could not observe microphone changes: \(status, privacy: .public)")
            }
        }
    }

    private func inputsDidChange() {
        notifyDeviceChange()
        guard isRecordingActive, let previous = selectedDeviceID else { return }

        // Recover only along the chosen route. A missing pinned mic must
        // neither capture another input nor overwrite the saved preference.
        switch microphoneChoice.routeChange(active: previous, devices: availableDevices,
                                            systemDefault: microphoneChoice == .followSystem ? getSystemDefaultDevice() : nil,
                                            priorities: prioritizedDevices) {
        case .unchanged:
            return
        case .switchTo(let replacement):
            selectedDeviceID = replacement
            NotificationCenter.default.post(name: .audioDeviceSwitchRequired, object: nil,
                                            userInfo: ["newDeviceID": replacement])
        case .interrupted:
            selectedDeviceID = nil
            NotificationCenter.default.post(name: .recordingInputLost, object: nil)
        }
    }

    deinit {
        if let listener = deviceListener {
            for property in Self.watchedProperties {
                var address = createPropertyAddress(selector: property)
                AudioObjectRemovePropertyListenerBlock(
                    AudioObjectID(kAudioObjectSystemObject), &address, .main, listener
                )
            }
        }
    }
    #else
    func savePrioritizedDevices() {
        if let data = try? JSONEncoder().encode(prioritizedDevices) {
            UserDefaults.standard.prioritizedDevicesData = data
        }
    }
    
    func addPrioritizedDevice(uid: String, name: String) {
        guard !prioritizedDevices.contains(where: { $0.id == uid }) else { return }
        let nextPriority = (prioritizedDevices.map { $0.priority }.max() ?? -1) + 1
        let device = PrioritizedDevice(id: uid, name: name, priority: nextPriority)
        prioritizedDevices.append(device)
        savePrioritizedDevices()
    }
    
    func removePrioritizedDevice(id: String) {
        let wasSelected = selectedDeviceID == availableDevices.first(where: { $0.uid == id })?.id
        prioritizedDevices.removeAll { $0.id == id }
        
        let updatedDevices = prioritizedDevices.enumerated().map { index, device in
            PrioritizedDevice(id: device.id, name: device.name, priority: index)
        }
        
        prioritizedDevices = updatedDevices
        savePrioritizedDevices()
        
        if wasSelected && inputMode == .prioritized {
            selectHighestPriorityAvailableDevice()
        }
    }
    
    func updatePriorities(devices: [PrioritizedDevice]) {
        prioritizedDevices = devices
        savePrioritizedDevices()
        
        if inputMode == .prioritized {
            selectHighestPriorityAvailableDevice()
        }
        
        notifyDeviceChange()
    }
    
    private func selectHighestPriorityAvailableDevice() {
        let sortedDevices = prioritizedDevices.sorted { $0.priority < $1.priority }

        for device in sortedDevices {
            if let availableDevice = availableDevices.first(where: { $0.uid == device.id }) {
                selectedDeviceID = availableDevice.id
                logger.notice("🎙️ Selected prioritized device: \(device.name, privacy: .public)")
                notifyDeviceChange()
                return
            }
        }

        fallbackToDefaultDevice()
    }
    
    private func setupDeviceChangeNotifications() {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        
        let systemObjectID = AudioObjectID(kAudioObjectSystemObject)
        
        let status = AudioObjectAddPropertyListener(
            systemObjectID,
            &address,
            { (_, _, _, userData) -> OSStatus in
                let manager = Unmanaged<AudioDeviceManager>.fromOpaque(userData!).takeUnretainedValue()
                DispatchQueue.main.async {
                    manager.handleDeviceListChange()
                }
                return noErr
            },
            UnsafeMutableRawPointer(Unmanaged.passUnretained(self).toOpaque())
        )
        
        if status != noErr {
            logger.error("Failed to add device change listener: \(status, privacy: .public)")
        }
    }
    
    private func handleDeviceListChange() {
        logger.notice("🎙️ Device list change detected")

        loadAvailableDevices { [weak self] in
            guard let self = self else { return }

            if self.inputMode == .systemDefault {
                self.notifyDeviceChange()
                return
            }

            if self.isRecordingActive {
                guard let currentID = self.selectedDeviceID else { return }

                if !self.isDeviceAvailable(currentID) {
                    self.logger.warning("🎙️ Recording device \(currentID, privacy: .public) no longer available - requesting switch")

                    let newDeviceID: AudioDeviceID?
                    if self.inputMode == .prioritized {
                        let sortedDevices = self.prioritizedDevices.sorted { $0.priority < $1.priority }
                        let priorityDeviceID = sortedDevices.compactMap { device in
                            self.availableDevices.first(where: { $0.uid == device.id })?.id
                        }.first

                        if let deviceID = priorityDeviceID {
                            newDeviceID = deviceID
                        } else {
                            self.logger.warning("🎙️ No priority devices available, using fallback")
                            newDeviceID = self.findBestAvailableDevice()
                        }
                    } else {
                        newDeviceID = self.findBestAvailableDevice()
                    }

                    if let deviceID = newDeviceID {
                        self.selectedDeviceID = deviceID
                        NotificationCenter.default.post(
                            name: .audioDeviceSwitchRequired,
                            object: nil,
                            userInfo: ["newDeviceID": deviceID]
                        )
                    } else {
                        self.logger.error("No audio input devices available!")
                        NotificationCenter.default.post(name: .toggleMiniRecorder, object: nil)
                    }
                }
                return
            }

            if self.inputMode == .prioritized {
                self.selectHighestPriorityAvailableDevice()
            } else if self.inputMode == .custom,
                      let currentID = self.selectedDeviceID,
                      !self.isDeviceAvailable(currentID) {
                self.fallbackToDefaultDevice()
            }
        }
    }
    
    deinit {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        
        AudioObjectRemovePropertyListener(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            { (_, _, _, userData) -> OSStatus in
                return noErr
            },
            UnsafeMutableRawPointer(Unmanaged.passUnretained(self).toOpaque())
        )
    }
    
    #endif

    private func getDeviceUID(deviceID: AudioDeviceID) -> String? {
        let uid: CFString? = getDeviceProperty(deviceID: deviceID,
                                             selector: kAudioDevicePropertyDeviceUID)
        return uid as String?
    }

    private func createPropertyAddress(selector: AudioObjectPropertySelector,
                                    scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                                    element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain) -> AudioObjectPropertyAddress {
        return AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: scope,
            mElement: element
        )
    }
    
    private func getDeviceProperty<T>(deviceID: AudioDeviceID,
                                    selector: AudioObjectPropertySelector,
                                    scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> T? {
        guard deviceID != 0 else { return nil }
        
        var address = createPropertyAddress(selector: selector, scope: scope)
        var propertySize = UInt32(MemoryLayout<T>.size)
        var property: T? = nil
        
        let status = AudioObjectGetPropertyData(
            deviceID,
            &address,
            0,
            nil,
            &propertySize,
            &property
        )
        
        if status != noErr {
            logger.error("Failed to get device property \(selector, privacy: .public) for device \(deviceID, privacy: .public): \(status, privacy: .public)")
            return nil
        }
        
        return property
    }
    
    private func notifyDeviceChange() {
        NotificationCenter.default.post(name: NSNotification.Name("AudioDeviceChanged"), object: nil)
    }
} 
