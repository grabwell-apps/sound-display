import Foundation
import SoundCore

public enum PanelCard: String, Codable, CaseIterable, Identifiable, Sendable {
    case hero, nowPlaying, outputs, apps, input, inputMix, displays, presets
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .hero: return "Overview"
        case .nowPlaying: return "Now Playing"
        case .outputs: return "Output"
        case .apps: return "Apps"
        case .input: return "Input"
        case .inputMix: return "Input Mix"
        case .displays: return "Displays"
        case .presets: return "Presets"
        }
    }
}

public enum PanelTab: String, Codable, CaseIterable, Identifiable, Sendable {
    case favorites, audio, displays, presets
    public var id: String { rawValue }
    public var title: String { rawValue.capitalized }
    public var cards: [PanelCard]? {
        switch self {
        case .favorites: return nil
        case .audio: return [.hero, .nowPlaying, .outputs, .apps, .input, .inputMix]
        case .displays: return [.displays]
        case .presets: return [.presets]
        }
    }
}

public enum PanelSize: String, Codable, CaseIterable, Identifiable, Sendable {
    case compact, comfortable, spacious, custom
    public var id: String { rawValue }
    public var title: String { rawValue.capitalized }
}

public enum RowLayout: String, Codable, CaseIterable, Identifiable, Sendable {
    case follow, oneRow, twoRows
    public var id: String { rawValue }
    public var title: String { self == .follow ? "Follow Panel Size" : self == .oneRow ? "One Row" : "Two Rows" }
}

public enum Readout: String, Codable, CaseIterable, Identifiable, Sendable {
    case off, percent, decibels
    public var id: String { rawValue }
    public var title: String { self == .off ? "Off" : self == .percent ? "Percent" : "Decibels" }
}

public enum AppearanceMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case system, light, dark
    public var id: String { rawValue }
    public var title: String { rawValue.capitalized }
}

public enum AccentStyle: String, Codable, CaseIterable, Identifiable, Sendable {
    case system, custom, gradient
    public var id: String { rawValue }
    public var title: String { self == .gradient ? "Two-tone Gradient" : rawValue.capitalized }
}

public enum HUDPosition: String, Codable, CaseIterable, Identifiable, Sendable {
    case bottom, center, top, topRight
    public var id: String { rawValue }
    public var title: String { self == .topRight ? "Top Right" : rawValue.capitalized }
}

public enum SeasonalEffect: String, Codable, CaseIterable, Identifiable, Sendable {
    case auto, snow, off
    public var id: String { rawValue }
    public var title: String { self == .auto ? "Automatic (Seasonal)" : self == .snow ? "Snow" : "Off" }
}

/// Menu bar icons: our own drawn level icon plus symbol choices. The last eight unlock with listening time (A-27).
public enum MenuIcon: String, Codable, CaseIterable, Identifiable, Sendable {
    case level, classic, piano, guitar, mic, metronome, tuningFork, note, notes, headphones, radio, waveform
    case leaf, drop, flame, sun, moon, mountains, globe, sparkles
    public var id: String { rawValue }
    /// Hours of listening that unlock this icon; nil = always available.
    public var unlockHours: Double? {
        switch self {
        case .leaf: return 1
        case .drop: return 5
        case .flame: return 10
        case .sun: return 25
        case .moon: return 50
        case .mountains: return 100
        case .globe: return 200
        case .sparkles: return 400
        default: return nil
        }
    }
    /// The icons unlocked by listening time, first to last.
    public static var unlockable: [MenuIcon] { allCases.filter { $0.unlockHours != nil } }
    public var title: String {
        switch self {
        case .level: return "Grabwell (fills with volume)"
        case .classic: return "Classic Speaker"
        case .piano: return "Piano"
        case .guitar: return "Guitars"
        case .mic: return "Microphone"
        case .metronome: return "Metronome"
        case .tuningFork: return "Tuning Fork"
        case .note: return "Note"
        case .notes: return "Notes"
        case .headphones: return "Headphones"
        case .radio: return "Radio"
        case .waveform: return "Waveform"
        case .leaf: return "Leaf"
        case .drop: return "Raindrop"
        case .flame: return "Flame"
        case .sun: return "Sun"
        case .moon: return "Moon and Stars"
        case .mountains: return "Mountains"
        case .globe: return "Globe"
        case .sparkles: return "Sparkles"
        }
    }
    public var symbol: String {
        switch self {
        case .level: return "speaker.wave.3.fill"
        case .classic: return "speaker.wave.2"
        case .piano: return "pianokeys"
        case .guitar: return "guitars"
        case .mic: return "music.mic"
        case .metronome: return "metronome"
        case .tuningFork: return "tuningfork"
        case .note: return "music.note"
        case .notes: return "music.quarternote.3"
        case .headphones: return "headphones"
        case .radio: return "radio"
        case .waveform: return "waveform"
        case .leaf: return "leaf"
        case .drop: return "drop"
        case .flame: return "flame"
        case .sun: return "sun.max"
        case .moon: return "moon.stars"
        case .mountains: return "mountain.2"
        case .globe: return "globe"
        case .sparkles: return "sparkles"
        }
    }
}

public struct UISettings: Codable, Equatable, Sendable {
    public var cardOrder: [PanelCard] = PanelCard.allCases
    /// Input Mix starts hidden (turned on in Settings › Panel, E-02).
    public var hiddenCards: Set<PanelCard> = [.inputMix]
    public var favorites: Set<PanelCard> = [.hero, .nowPlaying, .outputs, .apps, .displays]
    public var collapsed: Set<PanelCard> = []
    public var rowLayouts: [PanelCard: RowLayout] = [:]
    public var tab: PanelTab = .favorites
    /// Segmented control instead of tabs (nil = follow the panel size).
    public var segmentedNavigation: Bool?
    public var size: PanelSize = .comfortable
    public var customScale: Double = 1
    public var readouts: Readout = .off
    public var hideOutputList = false
    public var appearance: AppearanceMode = .system
    public var accent: AccentStyle = .system
    public var accentHex = "#3D7BF7"
    public var accentHex2 = "#B05CF2"
    public var menuIcon: MenuIcon = .level
    public var hudEnabled = true
    public var hudDetail = true
    public var hudPosition: HUDPosition = .bottom
    /// Off by default: the HUD shows over full-screen apps too, as Tutti 2.3.2 does (code-findings, not confirmed).
    public var hudHideInFullScreen = false
    /// Show the preset's name in the centre of the screen when it's switched by a shortcut, a controller or the
    /// menu bar menu (H-08).
    public var presetHint = true
    public var scrollToAdjust = true
    public var checkUpdates = true
    public var seasonal: SeasonalEffect = .auto
    public var showIntro = true
    /// A notification when a menu bar icon unlocks (A-27, N-10).
    public var notifyUnlocks = true
    /// The update already announced, so each version is announced once (Q-25).
    public var announcedUpdate: String?
    /// The version that last ran, to tell an update from a first launch (N-11).
    public var lastVersion: String?
    /// Features already announced as needing a permission (N-11).
    public var announcedPermissionFeatures: Set<String> = []
    /// "Tidy up your menu bar" was seen or dismissed (A-26).
    public var menuBarTipDone = false
    public init() {}

    public func layout(_ card: PanelCard) -> RowLayout {
        let l = rowLayouts[card] ?? .follow
        if l != .follow { return l }
        return size == .compact ? .oneRow : .twoRows
    }

    public var scale: Double {
        switch size {
        case .compact: return 0.9
        case .comfortable: return 1
        case .spacious: return 1.12
        case .custom: return min(max(customScale, 0.8), 1.5)
        }
    }

    public func cards(for tab: PanelTab) -> [PanelCard] {
        let visible = cardOrder.filter { !hiddenCards.contains($0) }
        if let only = tab.cards { return visible.filter(only.contains) }
        return visible.filter(favorites.contains)
    }

    public var seasonalActive: Bool {
        switch seasonal {
        case .off: return false
        case .snow: return true
        case .auto:
            let c = Calendar.current.dateComponents([.month, .day], from: Date())
            return (c.month == 12 && (c.day ?? 0) >= 15) || (c.month == 1 && (c.day ?? 0) <= 5)
        }
    }
}

/// Automatic and chosen icons for devices (23 categories).
public enum DeviceIcons {
    public static let categories: [(String, String)] = [
        ("Speaker", "hifispeaker"), ("Two Speakers", "hifispeaker.2"), ("Laptop", "laptopcomputer"), ("Desktop", "desktopcomputer"),
        ("Display", "display"), ("TV", "tv"), ("Headphones", "headphones"), ("Over-ear", "airpodsmax"), ("Earbuds", "airpods"),
        ("Earbuds Pro", "airpodspro"), ("Earphones", "earbuds"), ("HomePod", "homepod"), ("HomePod mini", "homepodmini"),
        ("Apple TV", "appletv"), ("AirPlay", "airplay.audio"), ("Radio", "radio"), ("Car", "car"), ("Game Controller", "gamecontroller"),
        ("Microphone", "mic"), ("Studio Mic", "music.mic"), ("Audio Interface", "slider.vertical.3"), ("Phone", "iphone"),
        ("Waveform", "waveform"),
    ]

    public static func automatic(_ d: AudioDevice, input: Bool = false) -> String {
        let n = d.name.lowercased()
        if input {
            if d.transport == .continuity || n.contains("iphone") { return "iphone" }
            if d.transport == .builtIn { return "laptopcomputer" }
            return "mic"
        }
        if n.contains("airpods max") { return "airpodsmax" }
        if n.contains("airpods pro") { return "airpodspro" }
        if n.contains("airpods") { return "airpods" }
        if n.contains("homepod mini") { return "homepodmini" }
        if n.contains("homepod") { return "homepod" }
        if n.contains("apple tv") { return "appletv" }
        if n.contains("headphone") || n.contains("headset") || n.contains("beats") { return "headphones" }
        switch d.transport {
        case .builtIn: return "laptopcomputer"
        case .hdmi, .displayPort, .thunderbolt: return "display"
        case .airPlay: return "airplay.audio"
        case .bluetooth: return "hifispeaker"
        case .usb: return "hifispeaker"
        default: return "speaker.wave.2"
        }
    }
}

// Missing fields take their defaults (see Store.swift).
extension UISettings {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        cardOrder = c(.cardOrder, cardOrder)
        for card in PanelCard.allCases where !cardOrder.contains(card) { cardOrder.append(card) }
        hiddenCards = c(.hiddenCards, hiddenCards); favorites = c(.favorites, favorites); collapsed = c(.collapsed, collapsed)
        rowLayouts = c(.rowLayouts, rowLayouts); tab = c(.tab, tab); segmentedNavigation = c(.segmentedNavigation, nil)
        size = c(.size, size); customScale = c(.customScale, customScale); readouts = c(.readouts, readouts)
        hideOutputList = c(.hideOutputList, hideOutputList); appearance = c(.appearance, appearance)
        accent = c(.accent, accent); accentHex = c(.accentHex, accentHex); accentHex2 = c(.accentHex2, accentHex2)
        menuIcon = c(.menuIcon, menuIcon); hudEnabled = c(.hudEnabled, hudEnabled); hudDetail = c(.hudDetail, hudDetail)
        hudPosition = c(.hudPosition, hudPosition); hudHideInFullScreen = c(.hudHideInFullScreen, hudHideInFullScreen)
        presetHint = c(.presetHint, presetHint)
        scrollToAdjust = c(.scrollToAdjust, scrollToAdjust); checkUpdates = c(.checkUpdates, checkUpdates)
        seasonal = c(.seasonal, seasonal); showIntro = c(.showIntro, showIntro)
        notifyUnlocks = c(.notifyUnlocks, notifyUnlocks); announcedUpdate = c(.announcedUpdate, nil)
        lastVersion = c(.lastVersion, nil); announcedPermissionFeatures = c(.announcedPermissionFeatures, announcedPermissionFeatures)
        menuBarTipDone = c(.menuBarTipDone, menuBarTipDone)
    }
}
