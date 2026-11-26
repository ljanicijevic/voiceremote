import AppKit
import Combine
import ServiceManagement
import Speech
import SwiftUI

// MARK: - Models

/// Live app state shown in Settings › General.
final class AppStatus: ObservableObject {
    @Published var remoteConnected = false
    @Published var captureConnected = false
    @Published var accessibilityOK = false
    @Published var speechStatus = "checking…"
    @Published var configError: String?
}

/// The editable copy of config.json behind the Settings window. Edits are saved (debounced) to the file,
/// which is still the single source of truth, so hand edits and the GUI stay in sync.
final class SettingsModel: ObservableObject {
    @Published var config: Config
    private let store: ConfigStore
    private var saving: AnyCancellable?
    private var fromFile: Config            // last config read from the file; never written back as-is
    private var isSaving = false

    init(store: ConfigStore) {
        self.store = store
        config = store.config
        fromFile = store.config
        saving = $config.dropFirst().removeDuplicates().debounce(for: .milliseconds(400), scheduler: RunLoop.main)
            .sink { [weak self] new in
                guard let self, new != self.fromFile else { return }   // only save real edits
                self.isSaving = true
                self.store.save(new)                                   // reloads synchronously
                self.isSaving = false
                self.fromFile = new
            }
    }

    /// The file changed by hand (or another process). Our own saves are ignored here, so the window
    /// is never overwritten by its own echo while you're still editing.
    func externalUpdate(_ new: Config) {
        guard !isSaving else { return }
        fromFile = new
        guard new != config else { return }
        config = new
    }

    func resetToDefaults() { config = ConfigStore.defaults }

    /// Saves `new` immediately (no debounce) and shows it, e.g. after an import.
    func replaceAll(with new: Config) {
        isSaving = true
        store.save(new)
        isSaving = false
        fromFile = new
        config = new
    }

    // Bindings into the config's dictionaries.

    func button(_ b: ButtonName) -> Binding<ButtonBinding> {
        Binding(get: { self.config.buttons[b.rawValue] ?? ButtonBinding() },
                set: { self.config.buttons[b.rawValue] = $0.isEmpty ? nil : $0 })
    }

    func gesture(_ name: String) -> Binding<Action?> {
        Binding(get: { self.config.gestures[name] }, set: { self.config.gestures[name] = $0 })
    }

    func appButton(_ app: String, _ b: ButtonName) -> Binding<ButtonBinding?> {
        Binding(get: { self.config.apps[app]?.buttons?[b.rawValue] },
                set: { value in
                    var profile = self.config.apps[app] ?? Profile()
                    var buttons = profile.buttons ?? [:]
                    buttons[b.rawValue] = value
                    profile.buttons = buttons.isEmpty ? nil : buttons
                    self.config.apps[app] = profile
                })
    }

    func appGesture(_ app: String, _ name: String) -> Binding<Action?> {
        Binding(get: { self.config.apps[app]?.gestures?[name] },
                set: { value in
                    var profile = self.config.apps[app] ?? Profile()
                    var gestures = profile.gestures ?? [:]
                    gestures[name] = value
                    profile.gestures = gestures.isEmpty ? nil : gestures
                    self.config.apps[app] = profile
                })
    }
}

extension ButtonBinding {
    var isEmpty: Bool { tap == nil && hold == nil && double == nil && !self.repeat }
}

extension ButtonName {
    var title: String {
        switch self {
        case .siri: "Siri"
        case .playPause: "Play/Pause"
        case .menu: "Menu"
        case .tv: "TV / Home"
        case .volumeUp: "Volume Up"
        case .volumeDown: "Volume Down"
        case .click: "Touchpad Click"
        }
    }
    var symbol: String {
        switch self {
        case .siri: "mic"
        case .playPause: "playpause"
        case .menu: "chevron.backward"
        case .tv: "tv"
        case .volumeUp: "plus"
        case .volumeDown: "minus"
        case .click: "hand.point.up.left"
        }
    }
    static let displayOrder: [ButtonName] = [.siri, .playPause, .menu, .tv, .volumeUp, .volumeDown, .click]
}

enum GestureName {
    static let edges: [(String, String)] = [("clickUp", "Click top edge"), ("clickDown", "Click bottom edge"),
                                            ("clickLeft", "Click left edge"), ("clickRight", "Click right edge")]
    static let swipes: [(String, String)] = [("swipeUp", "Swipe up"), ("swipeDown", "Swipe down"),
                                             ("swipeLeft", "Swipe left"), ("swipeRight", "Swipe right")]
}

// MARK: - Window

final class SettingsWindowController {
    private var window: NSWindow?

    func show(model: SettingsModel, status: AppStatus) {
        if window == nil {
            let host = NSHostingController(rootView: SettingsView(model: model, status: status))
            let w = NSWindow(contentViewController: host)
            w.title = "VoiceRemote Settings"
            w.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            w.setContentSize(NSSize(width: 840, height: 680))
            w.isReleasedWhenClosed = false
            w.center()
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

// MARK: - Root

enum SettingsTab: String, CaseIterable { case general, buttons, touchpad, apps, vocabulary }

struct SettingsView: View {
    @ObservedObject var model: SettingsModel
    @ObservedObject var status: AppStatus
    @State var tab: SettingsTab = .general
    var appSelection: String? = nil
    @State private var confirmReset = false

    var body: some View {
        VStack(spacing: 0) {
            TabView(selection: $tab) {
                GeneralTab(model: model, status: status).tabItem { Label("General", systemImage: "gearshape") }.tag(SettingsTab.general)
                ButtonsTab(model: model).tabItem { Label("Buttons", systemImage: "appletvremote.gen1") }.tag(SettingsTab.buttons)
                TouchpadTab(model: model).tabItem { Label("Touchpad", systemImage: "hand.draw") }.tag(SettingsTab.touchpad)
                AppsTab(model: model, selection: appSelection).tabItem { Label("Apps", systemImage: "square.grid.2x2") }.tag(SettingsTab.apps)
                VocabularyTab(model: model).tabItem { Label("Vocabulary", systemImage: "text.book.closed") }.tag(SettingsTab.vocabulary)
            }
            Divider()
            HStack {
                Button("Open Config File") { NSWorkspace.shared.open(ConfigStore.url) }
                Button("Open Log") { NSWorkspace.shared.open(Log.url) }
                Spacer()
                if let error = status.configError {
                    Label("Config file has an error; check the log", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange).help(error)
                }
                Button("Import…") { model.importSettings() }
                    .help("Load settings exported from another Mac")
                Button("Export…") { model.exportSettings() }
                    .help("Save all settings to a file you can move to another Mac")
                Button("Reset to Defaults…") { confirmReset = true }
            }
            .padding(12)
        }
        .frame(minWidth: 780, minHeight: 560)
        .alert("Reset all settings?", isPresented: $confirmReset) {
            Button("Reset", role: .destructive) { model.resetToDefaults() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Buttons, gestures, per-app overrides and vocabulary go back to the defaults.")
        }
    }
}

// MARK: - General

struct GeneralTab: View {
    @ObservedObject var model: SettingsModel
    @ObservedObject var status: AppStatus
    @State private var locales: [String] = []
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        Form {
            Section("Status") {
                StatusRow(ok: status.remoteConnected,
                          text: status.remoteConnected ? "Siri Remote connected" : "Siri Remote not connected",
                          hint: "Asleep? Press any button. Not paired yet? Open System Settings › Bluetooth, hold the remote near the Mac and hold Menu + Volume Up for 5 seconds, then click Connect.") {
                    if !status.remoteConnected {
                        Button("Open Bluetooth Settings") {
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.BluetoothSettings")!)
                        }
                    }
                }
                StatusRow(ok: status.accessibilityOK,
                          text: status.accessibilityOK ? "Accessibility access granted" : "Accessibility access needed",
                          hint: "Lets the remote's buttons type and paste. Turn VoiceRemote on in the list that opens.") {
                    if !status.accessibilityOK {
                        Button("Open Privacy Settings") {
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
                        }
                    }
                }
                StatusRow(ok: status.speechStatus.contains("on-device"), text: "Speech model: \(status.speechStatus)",
                          hint: "Downloaded automatically by macOS the first time; dictation works once it's installed.") { EmptyView() }
                StatusRow(ok: status.captureConnected, optional: true,
                          text: status.captureConnected ? "Remote mic and touchpad: on" : "Remote mic and touchpad: not set up (optional)",
                          hint: "Dictation uses the Mac's mic until then. To talk into the remote and use its touchpad, run ./install.sh again from the VoiceRemote folder and choose the microphone setup.") { EmptyView() }
            }

            Section {
                Picker("Mode", selection: $model.config.dictationMode) {
                    Text("Hold").tag("hold")
                    Text("Tap").tag("tap")
                    Text("Toggle").tag("toggle")
                }
                .pickerStyle(.segmented)
                if model.config.dictationMode == "tap" {
                    LabeledSlider(title: "Stop after a pause of", value: $model.config.tapSilenceSeconds, range: 0.6...3, step: 0.1, format: "%.1f s")
                }
                Picker("Microphone", selection: $model.config.audioSource) {
                    Text("Automatic").tag("auto")
                    Text("Siri Remote").tag("remote")
                    Text("Mac").tag("mac")
                }
                Picker("Language", selection: $model.config.locale) {
                    ForEach(locales.isEmpty ? [model.config.locale] : locales, id: \.self) { id in
                        Text(Locale.current.localizedString(forIdentifier: id) ?? id).tag(id)
                    }
                }
                Picker("Insert text by", selection: $model.config.insert) {
                    Text("Pasting (fast)").tag("paste")
                    Text("Typing (keeps the clipboard)").tag("type")
                }
                Toggle("Show live transcript while speaking", isOn: $model.config.showOverlay)
                Toggle("Play sounds", isOn: $model.config.sounds)
            } header: {
                Text("Dictation")
            } footer: {
                Text(modeHelp).foregroundStyle(.secondary).font(.callout)
            }

            Section("Remote") {
                Toggle("Take exclusive control of the remote's buttons", isOn: $model.config.exclusive)
                LabeledSlider(title: "Hold time", value: $model.config.holdSeconds, range: 0.2...1.0, step: 0.05, format: "%.2f s")
                LabeledSlider(title: "Double-tap window", value: $model.config.doubleTapSeconds, range: 0.15...0.6, step: 0.05, format: "%.2f s")
                Toggle("Launch at login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, on in
                        do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } }
                        catch { Log.info("launch at login: \(error)"); launchAtLogin = SMAppService.mainApp.status == .enabled }
                    }
            }
        }
        .formStyle(.grouped)
        .task {
            let ids = await SpeechTranscriber.supportedLocales.map { $0.identifier(.bcp47) }
            locales = Array(Set(ids + [model.config.locale])).sorted {
                (Locale.current.localizedString(forIdentifier: $0) ?? $0) < (Locale.current.localizedString(forIdentifier: $1) ?? $1)
            }
        }
    }

    private var modeHelp: String {
        switch model.config.dictationMode {
        case "tap": "Tap Siri once and speak; dictation ends when you pause (or tap again). Uses the Mac's microphone, so it works best in a quiet room: other voices nearby can keep it listening."
        case "toggle": "Tap Siri to start, tap again to stop. Uses the Mac's microphone (the remote only streams its mic while Siri is held)."
        default: "Hold Siri while you speak and let go to insert the text. The only mode that can use the Siri Remote's own microphone."
        }
    }
}

/// One checklist row: a green tick when done; otherwise what to do about it, plus an optional button.
struct StatusRow<Accessory: View>: View {
    let ok: Bool
    var optional = false
    let text: String
    var hint: String = ""
    @ViewBuilder var accessory: () -> Accessory

    var body: some View {
        HStack(alignment: .top) {
            Label {
                VStack(alignment: .leading, spacing: 3) {
                    Text(text)
                    if !ok && !hint.isEmpty {
                        Text(hint).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
            } icon: {
                Image(systemName: ok ? "checkmark.circle.fill" : (optional ? "circle.dashed" : "exclamationmark.circle.fill"))
                    .foregroundStyle(ok ? .green : (optional ? .secondary : .orange))
            }
            Spacer()
            accessory()
        }
    }
}

struct LabeledSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let format: String
    var body: some View {
        LabeledContent(title) {
            HStack {
                Slider(value: $value, in: range, step: step).frame(minWidth: 180)
                Text(String(format: format, value)).monospacedDigit().frame(width: 52, alignment: .trailing)
            }
        }
    }
}

// MARK: - Buttons

struct ButtonsTab: View {
    @ObservedObject var model: SettingsModel
    var body: some View {
        Form {
            ForEach(ButtonName.displayOrder, id: \.self) { b in
                Section {
                    ButtonBindingEditor(binding: model.button(b))
                } header: {
                    Label(b.title, systemImage: b.symbol)
                } footer: {
                    if b == .siri { Text("Set Tap to Dictate for push-to-talk. Choose Hold, Tap or Toggle behaviour in General.").font(.callout).foregroundStyle(.secondary) }
                    if b == .click { Text("Edge clicks (top/bottom/left/right) are set in the Touchpad tab.").font(.callout).foregroundStyle(.secondary) }
                }
            }
        }
        .formStyle(.grouped)
    }
}

struct ButtonBindingEditor: View {
    @Binding var binding: ButtonBinding
    var detailWidth: CGFloat = 300
    var body: some View {
        LabeledContent("Tap") { ActionEditor(action: $binding.tap, detailWidth: detailWidth) }
        LabeledContent("Hold") { ActionEditor(action: $binding.hold, detailWidth: detailWidth) }.disabled(binding.repeat)
        LabeledContent("Double tap") { ActionEditor(action: $binding.double, detailWidth: detailWidth) }.disabled(binding.repeat)
        Toggle("Repeat the tap action while held", isOn: $binding.repeat)
    }
}

// MARK: - Action editor

enum ActionKind: String, CaseIterable, Identifiable {
    case none, keys, dictate, dictateSubmit, text, shell, open, media, mouse, menu, menuCycle, sequence
    var id: String { rawValue }

    var title: String {
        switch self {
        case .none: "Nothing"
        case .keys: "Key combo"
        case .dictate: "Dictate"
        case .dictateSubmit: "Dictate, then Return"
        case .text: "Type text"
        case .shell: "Run shell command"
        case .open: "Open app, file or URL"
        case .media: "Media key"
        case .mouse: "Mouse mode"
        case .menu: "Menu item"
        case .menuCycle: "Cycle menu items"
        case .sequence: "Several actions"
        }
    }

    init(_ action: Action?) {
        switch action {
        case nil, .none?: self = .none
        case .keys?: self = .keys
        case .dictate(let submit)?: self = submit ? .dictateSubmit : .dictate
        case .text?: self = .text
        case .shell?: self = .shell
        case .open?: self = .open
        case .media?: self = .media
        case .mouse?: self = .mouse
        case .menu?: self = .menu
        case .menuCycle?: self = .menuCycle
        case .sequence?: self = .sequence
        }
    }

    func newAction(replacing old: Action?) -> Action? {
        switch self {
        case .none: nil
        case .keys: .keys("")
        case .dictate: .dictate(submit: false)
        case .dictateSubmit: .dictate(submit: true)
        case .text: .text("", submit: false)
        case .shell: .shell("")
        case .open: .open("")
        case .media: .media("playpause")
        case .mouse: .mouse("toggle")
        case .menu: .menu(["Go"])
        case .menuCycle: .menuCycle(menu: "Go", items: [], forward: true)
        case .sequence: old
        }
    }
}

struct ActionEditor: View {
    @Binding var action: Action?
    var detailWidth: CGFloat = 300

    var body: some View {
        HStack(spacing: 8) {
            Picker("", selection: kind) {
                ForEach(ActionKind.allCases.filter { $0 != .sequence || ActionKind(action) == .sequence }) { k in
                    Text(k.title).tag(k)
                }
            }
            .labelsHidden()
            .fixedSize()
            .frame(width: 190, alignment: .trailing)
            HStack(spacing: 6) { detail }
                .textFieldStyle(.roundedBorder)
                .multilineTextAlignment(.leading)
                .frame(width: detailWidth, alignment: .leading)
        }
    }

    private var kind: Binding<ActionKind> {
        Binding(get: { ActionKind(action) },
                set: { new in if new != ActionKind(action) { action = new.newAction(replacing: action) } })
    }

    @ViewBuilder private var detail: some View {
        switch action {
        case .keys(let combo)?:
            KeyComboField(combo: Binding(get: { combo }, set: { action = .keys($0) }))
        case let .text(text, submit)?:
            TextField("", text: Binding(get: { text }, set: { action = .text($0, submit: submit) }), prompt: Text("Text to type"))
                .labelsHidden()
            Toggle("then Return", isOn: Binding(get: { submit }, set: { action = .text(text, submit: $0) }))
                .toggleStyle(.checkbox).fixedSize()
        case .shell(let command)?:
            TextField("", text: Binding(get: { command }, set: { action = .shell($0) }), prompt: Text("say hello"))
                .labelsHidden().font(.system(.body, design: .monospaced))
        case .open(let target)?:
            TextField("", text: Binding(get: { target }, set: { action = .open($0) }), prompt: Text("App name, path or URL"))
                .labelsHidden()
            Button("Choose…") {
                let panel = NSOpenPanel()
                panel.canChooseDirectories = true
                panel.directoryURL = URL(fileURLWithPath: "/Applications")
                if panel.runModal() == .OK, let url = panel.url { action = .open(url.path) }
            }
        case .media(let key)?:
            Picker("", selection: Binding(get: { key }, set: { action = .media($0) })) {
                Text("Play/Pause").tag("playpause"); Text("Next").tag("next"); Text("Previous").tag("previous")
                Text("Volume Up").tag("volumeup"); Text("Volume Down").tag("volumedown"); Text("Mute").tag("mute")
            }
            .labelsHidden().fixedSize()
        case .mouse(let how)?:
            Picker("", selection: Binding(get: { how }, set: { action = .mouse($0) })) {
                Text("Toggle").tag("toggle"); Text("On").tag("on"); Text("Off").tag("off")
            }
            .labelsHidden().fixedSize()
        case .menu(let path)?:
            TextField("", text: Binding(get: { path.joined(separator: " > ") },
                                         set: { action = .menu($0.split(separator: ">").map { $0.trimmingCharacters(in: .whitespaces) }) }),
                      prompt: Text("Go > Code"))
                .labelsHidden()
        case let .menuCycle(menu, items, forward)?:
            TextField("", text: Binding(get: { menu }, set: { action = .menuCycle(menu: $0, items: items, forward: forward) }), prompt: Text("Menu"))
                .labelsHidden().frame(width: 56)
            TextField("", text: Binding(get: { items.joined(separator: ", ") },
                                         set: { action = .menuCycle(menu: menu, items: $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }, forward: forward) }),
                      prompt: Text("Items, comma separated"))
                .labelsHidden()
            Picker("", selection: Binding(get: { forward }, set: { action = .menuCycle(menu: menu, items: items, forward: $0) })) {
                Text("Next").tag(true); Text("Previous").tag(false)
            }
            .labelsHidden().fixedSize()
        case .sequence?:
            Text("Edit in the config file").foregroundStyle(.secondary)
        default:
            Spacer()
        }
    }
}

/// Text field plus a recorder that captures the next key combination you press.
struct KeyComboField: View {
    @Binding var combo: String
    @State private var recording = false
    @State private var monitor: Any?

    var body: some View {
        TextField("", text: $combo, prompt: Text("e.g. cmd+shift+p"))
            .labelsHidden()
            .font(.system(.body, design: .monospaced))
        Button(recording ? "Press keys…" : "Record") { recording ? stop() : start() }
            .onDisappear { stop() }
    }

    private func start() {
        recording = true
        let target = $combo
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if let c = KeySender.comboString(for: event) { target.wrappedValue = c }
            stop()
            return nil
        }
    }

    private func stop() {
        if let m = monitor { NSEvent.removeMonitor(m) }
        monitor = nil
        recording = false
    }
}

// MARK: - Touchpad

struct TouchpadTab: View {
    @ObservedObject var model: SettingsModel
    var body: some View {
        Form {
            Section {
                Picker("Dragging a finger", selection: $model.config.touch.swipe) {
                    Text("Scrolls").tag("scroll")
                    Text("Triggers swipe gestures").tag("gestures")
                }
                .pickerStyle(.radioGroup)
                if model.config.touch.swipe == "scroll" {
                    LabeledSlider(title: "Scroll speed", value: $model.config.touch.scrollSpeed, range: 0.3...3, step: 0.1, format: "%.1f×")
                    Toggle("Natural scrolling (content follows your finger)", isOn: $model.config.touch.naturalScrolling)
                    Toggle("Momentum after a flick", isOn: $model.config.touch.momentum)
                }
            } header: {
                Text("Dragging")
            } footer: {
                Text("Touchpad features need the remote capture daemon (see the README).").font(.callout).foregroundStyle(.secondary)
            }
            Section("Mouse mode") {
                LabeledSlider(title: "Pointer speed", value: $model.config.touch.mouseSpeed, range: 0.3...3, step: 0.1, format: "%.1f×")
                Text("Assign “Mouse mode” to a button (Play/Pause hold by default). In mouse mode the pad moves the pointer, clicking it clicks, and two fingers scroll.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Section("Edge clicks") {
                ForEach(GestureName.edges, id: \.0) { name, title in
                    LabeledContent(title) { ActionEditor(action: model.gesture(name)) }
                }
            }
            if model.config.touch.swipe == "gestures" {
                Section("Swipe gestures") {
                    ForEach(GestureName.swipes, id: \.0) { name, title in
                        LabeledContent(title) { ActionEditor(action: model.gesture(name)) }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Apps

struct AppsTab: View {
    @ObservedObject var model: SettingsModel
    @State var selection: String?

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                List(selection: $selection) {
                    ForEach(model.config.apps.keys.sorted { AppInfo.name($0) < AppInfo.name($1) }, id: \.self) { id in
                        HStack {
                            Image(nsImage: AppInfo.icon(id)).resizable().frame(width: 20, height: 20)
                            Text(AppInfo.name(id))
                        }
                        .tag(id)
                    }
                }
                Divider()
                HStack(spacing: 4) {
                    Menu {
                        ForEach(AppInfo.runningApps().filter { model.config.apps[$0] == nil }, id: \.self) { id in
                            Button(AppInfo.name(id)) { add(id) }
                        }
                        Divider()
                        Button("Choose App…") {
                            let panel = NSOpenPanel()
                            panel.allowedContentTypes = [.application]
                            panel.directoryURL = URL(fileURLWithPath: "/Applications")
                            if panel.runModal() == .OK, let url = panel.url, let id = Bundle(url: url)?.bundleIdentifier { add(id) }
                        }
                    } label: { Image(systemName: "plus") }
                        .menuStyle(.borderlessButton).fixedSize()
                    Button {
                        if let id = selection { model.config.apps[id] = nil; selection = nil }
                    } label: { Image(systemName: "minus") }
                        .buttonStyle(.borderless).disabled(selection == nil)
                    Spacer()
                }
                .padding(8)
            }
            .frame(width: 230)
            Divider()
            if let id = selection, model.config.apps[id] != nil {
                AppProfileEditor(model: model, app: id)
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "square.grid.2x2").font(.largeTitle).foregroundStyle(.secondary)
                    Text("Per-app overrides").font(.headline)
                    Text("Add an app with + to give buttons and touchpad gestures different actions while it's in front.")
                        .multilineTextAlignment(.center).foregroundStyle(.secondary).frame(maxWidth: 320)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func add(_ id: String) {
        if model.config.apps[id] == nil { model.config.apps[id] = Profile() }
        selection = id
    }
}

struct AppProfileEditor: View {
    @ObservedObject var model: SettingsModel
    let app: String

    var body: some View {
        Form {
            Section {
                ForEach(ButtonName.displayOrder, id: \.self) { b in
                    OverrideRow(title: b.title, isOn: overrideButton(b)) {
                        ButtonBindingEditor(binding: Binding(get: { model.config.apps[app]?.buttons?[b.rawValue] ?? ButtonBinding() },
                                                             set: { model.appButton(app, b).wrappedValue = $0 }),
                                            detailWidth: 210)
                    }
                }
            } header: {
                HStack {
                    Image(nsImage: AppInfo.icon(app)).resizable().frame(width: 18, height: 18)
                    Text("\(AppInfo.name(app)): buttons")
                }
            }
            Section("Touchpad") {
                ForEach(GestureName.edges + GestureName.swipes, id: \.0) { name, title in
                    OverrideRow(title: title, isOn: overrideGesture(name)) {
                        HStack { Spacer(); ActionEditor(action: model.appGesture(app, name), detailWidth: 210) }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private func overrideButton(_ b: ButtonName) -> Binding<Bool> {
        Binding(get: { model.config.apps[app]?.buttons?[b.rawValue] != nil },
                set: { on in model.appButton(app, b).wrappedValue = on ? (model.config.buttons[b.rawValue] ?? ButtonBinding(tap: Action.none)) : nil })
    }

    private func overrideGesture(_ name: String) -> Binding<Bool> {
        Binding(get: { model.config.apps[app]?.gestures?[name] != nil },
                set: { on in model.appGesture(app, name).wrappedValue = on ? (model.config.gestures[name] ?? Action.none) : nil })
    }
}

struct OverrideRow<Content: View>: View {
    let title: String
    @Binding var isOn: Bool
    @ViewBuilder let content: () -> Content
    var body: some View {
        Toggle(isOn ? title : "\(title) (uses the default)", isOn: $isOn)
        if isOn { content() }
    }
}

enum AppInfo {
    static func url(_ id: String) -> URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) }
    static func name(_ id: String) -> String {
        guard let url = url(id) else { return id }
        return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }
    static func icon(_ id: String) -> NSImage {
        url(id).map { NSWorkspace.shared.icon(forFile: $0.path) } ?? NSImage(systemSymbolName: "app", accessibilityDescription: nil)!
    }
    static func runningApps() -> [String] {
        NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .compactMap(\.bundleIdentifier)
            .filter { $0 != Bundle.main.bundleIdentifier }
            .sorted { name($0) < name($1) }
    }
}

// MARK: - Vocabulary

struct VocabularyTab: View {
    @ObservedObject var model: SettingsModel
    @State private var text = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Words and phrases the recogniser should favour: product names, libraries, jargon. One per line.")
                .foregroundStyle(.secondary)
            TextEditor(text: $text)
                .font(.system(.body, design: .monospaced))
                .scrollContentBackground(.hidden)
                .padding(6)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .textBackgroundColor)))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.25)))
                .onChange(of: text) { _, new in
                    let words = new.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                    if words != model.config.vocabulary { model.config.vocabulary = words }
                }
        }
        .padding(20)
        .onAppear { text = model.config.vocabulary.joined(separator: "\n") }
    }
}

// MARK: - Developer snapshots

/// `VoiceRemote --snapshot-settings <dir>`: renders each tab to PNG (own window only; no screen recording needed).
enum SettingsSnapshot {
    static func run(to dir: String, useDefaults: Bool, fresh: Bool = false) {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let store = ConfigStore()
        let model = SettingsModel(store: store)
        if useDefaults { model.externalUpdate(ConfigStore.defaults) }   // in memory only; never saved
        let status = AppStatus()
        status.remoteConnected = !fresh; status.captureConnected = !fresh; status.accessibilityOK = !fresh
        status.speechStatus = fresh ? "downloading en-US…" : "en-US on-device"   // fresh: what a new install sees
        for tab in SettingsTab.allCases {
            let view = SettingsView(model: model, status: status, tab: tab,
                                    appSelection: tab == .apps ? model.config.apps.keys.sorted().first : nil)
            let window = NSWindow(contentViewController: NSHostingController(rootView: view))
            window.setContentSize(NSSize(width: 840, height: 680))
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)          // active appearance (coloured switches)
            RunLoop.main.run(until: Date().addingTimeInterval(1.2))
            guard let content = window.contentView, let rep = content.bitmapImageRepForCachingDisplay(in: content.bounds) else { continue }
            content.cacheDisplay(in: content.bounds, to: rep)
            let url = URL(fileURLWithPath: dir).appendingPathComponent("settings-\(tab.rawValue).png")
            try? rep.representation(using: .png, properties: [:])?.write(to: url)
            print("wrote \(url.path)")
            window.orderOut(nil)
        }
    }
}
