import Foundation
import Combine
import SoundCore

/// Everything the app's windows, keys, presets, command line and controllers share.
@MainActor
public final class AppState: ObservableObject {
    public let sound: SoundModel
    public let display: DisplayModel
    public let presets: PresetModel
    public let playback: PlaybackModel
    public let inputMix: InputMixModel
    public let battery = BatteryMonitor()
    private let uiStore: SettingsStore<UISettings>
    private let automationStore: SettingsStore<AutomationPrefs>
    /// Shortcuts, local control and MIDI settings.
    @Published public var automation: AutomationPrefs { didSet { if automation != oldValue { automationStore.save(automation) } } }
    @Published public var ui: UISettings { didSet { if ui != oldValue { uiStore.save(ui) } } }
    private var bag: Set<AnyCancellable> = []

    /// Sound settings as a bindable property (for Settings controls).
    public var soundSettings: SoundSettings {
        get { sound.settings }
        set { sound.settings = newValue }
    }

    /// Display settings as a bindable property.
    public var displayPrefs: DisplayPrefs {
        get { display.prefs }
        set { display.prefs = newValue }
    }

    public var playbackPrefs: PlaybackPrefs {
        get { playback.prefs }
        set { playback.prefs = newValue }
    }

    public init(sound: SoundModel, display: DisplayModel, media: MediaController, inputMix mixEngine: InputMixEngine = FakeInputMix(),
                defaults: UserDefaults = .standard) {
        self.sound = sound
        self.display = display
        presets = PresetModel(sound: sound, display: display, defaults: defaults)
        playback = PlaybackModel(sound: sound, media: media, defaults: defaults)
        inputMix = InputMixModel(sound: sound, engine: mixEngine, defaults: defaults)
        uiStore = SettingsStore(defaults: defaults, key: "Interface")
        ui = uiStore.load(UISettings())
        automationStore = SettingsStore(defaults: defaults, key: "Automation")
        automation = automationStore.load(AutomationPrefs())
        // Re-publish the sound model's changes so views watching AppState redraw.
        sound.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &bag)
        display.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &bag)
        presets.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &bag)
        inputMix.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &bag)
        playback.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &bag)
        battery.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &bag)
    }
}
