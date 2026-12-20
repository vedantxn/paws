import SwiftUI
import UniformTypeIdentifiers
import ApplicationServices
import AVFoundation

@main
struct PawsApp: App {
    init() {
        if CommandLine.arguments.contains("--report-permissions") {
            let status = "PAWS_PERMISSIONS accessibility=\(AXIsProcessTrusted()) screenRecording=\(CGPreflightScreenCaptureAccess()) microphone=\(AVCaptureDevice.authorizationStatus(for: .audio).rawValue)"
            FileHandle.standardOutput.write(Data((status + "\n").utf8))
            exit(0)
        }
    }
    var body: some Scene {
        Window("Paws", id: "main") {
            HomeView()
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 708, height: 490)
        .windowResizability(.contentMinSize)
    }
}

struct HomeView: View {
    @ObservedObject private var live = Live.shared
    @State private var model = LocalModel()
    @State private var question = ""
    @State private var attachment: URL?
    @State private var answer = ""
    @State private var issue: String?
    @State private var running = false
    @State private var checkedVisionAtLaunch = false
    @FocusState private var focused: Bool
    @Environment(\.colorScheme) private var scheme

    private let coral = Color(red: 0.95, green: 0.36, blue: 0.39)
    private var clean: String { question.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var ready: Bool { !live.active && (!clean.isEmpty || attachment != nil) }
    private var paper: Color { scheme == .light ? .white : Color(white: 0.11) }
    private var mark: NSImage {
        if let url = Bundle.main.url(forResource: "HighFive", withExtension: "png"),
            let image = NSImage(contentsOf: url)
        {
            return image
        }
        return NSApp.applicationIconImage
    }

    var body: some View {
        VStack(spacing: 22) {
            if answer.isEmpty {
                Spacer(minLength: 0)
                VStack(spacing: 8) {
                    Image(nsImage: mark).resizable().scaledToFit()
                        .frame(width: 110, height: 110).accessibilityHidden(true)
                    Text("Hi, I’m Paws.")
                        .font(.system(size: 34, weight: .bold, design: .rounded))
                        .foregroundStyle(scheme == .light ? Color(red: 0.19, green: 0.15, blue: 0.14) : .primary)
                }
                composer
                HStack(spacing: 12) {
                    Button {
                        live.toggle()
                    } label: {
                        Label(
                            live.active ? "End Live" : "Start Live",
                            systemImage: live.active ? "stop.fill" : "waveform"
                        )
                        .font(.system(size: 14, weight: .semibold, design: .rounded))
                        .padding(.horizontal, 16).padding(.vertical, 9)
                        .foregroundStyle(live.active ? .white : coral)
                        .background(live.active ? coral : coral.opacity(0.11), in: Capsule())
                    }.buttonStyle(.plain).disabled(running)
                    if !live.active, #available(macOS 26, *) {
                        Button("Type Live", systemImage: "keyboard") {
                            live.toggle(textOnly: true)
                            live.expanded = true
                        }.buttonStyle(.borderless).disabled(running)
                        Button("Gmail in Safari", systemImage: "safari") { live.toggle(openGmail: true) }
                            .buttonStyle(.borderless)
                            .disabled(running)
                            .help("Start Live and use Gmail in the existing Safari window")
                    }
                    if live.shortcut { Text("⌥ Space").font(.callout).foregroundStyle(.secondary) }
                    Spacer()
                    Text("Voice by Underdog Woof").font(.caption).foregroundStyle(.secondary)
                }
                if live.active {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(live.status).font(.callout)
                        if !live.transcript.isEmpty {
                            Text(live.transcript).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        }
                        if live.accessibilityNeeded {
                            Button("Open Accessibility Settings") { live.openAccessibilitySettings() }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                if !live.failure.isEmpty {
                    Text(live.failure).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                }
                if let issue {
                    Text(issue).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                }
                Spacer(minLength: 0)
            } else {
                result
            }
        }
        .padding(.horizontal, 38)
        .padding(.vertical, 28)
        .frame(maxWidth: 674)
        .frame(minWidth: 520, maxWidth: .infinity, minHeight: 440, maxHeight: .infinity)
        .background(paper.ignoresSafeArea())
        .tint(coral)
        .onAppear {
            focused = true
            live.install()
            if !checkedVisionAtLaunch, ProcessInfo.processInfo.arguments.contains("--request-screen-access") {
                checkedVisionAtLaunch = true
                live.requestScreenAccess()
            }
        }
        .onChange(of: running) { _, value in live.busy = value }
        .onDisappear { stop() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in stop() }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let attachment {
                HStack {
                    Image(systemName: "photo")
                    Text(attachment.lastPathComponent).lineLimit(1).truncationMode(.middle)
                    Button {
                        self.attachment = nil
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                    }
                    .accessibilityLabel("Remove image")
                }
                .foregroundStyle(.secondary)
                .disabled(running)
            }
            TextField("Ask a question or attach a screenshot…", text: $question, axis: .vertical)
                .font(.system(size: 17, design: .rounded))
                .lineLimit(2...5).textFieldStyle(.plain)
                .focused($focused).disabled(running)
                .onKeyPress(keys: [.return], phases: .down) { key in
                    guard key.modifiers.isEmpty else { return .ignored }
                    send()
                    return .handled
                }
            HStack(spacing: 12) {
                Button(action: chooseImage) {
                    Image(systemName: "paperclip").font(.system(size: 18, weight: .medium))
                        .frame(width: 30, height: 32).contentShape(Rectangle())
                }
                .keyboardShortcut("o").disabled(running)
                .accessibilityLabel("Attach image").help("Attach image (⌘O)")
                Spacer()
                if running {
                    ProgressView().controlSize(.small)
                    Text("Thinking…")
                } else {
                    Label("Poodle 4B · On this Mac", systemImage: "laptopcomputer")
                }
                Button {
                    if running { stop() } else { send() }
                } label: {
                    Image(systemName: running ? "stop.fill" : "arrow.up")
                        .font(.system(size: running ? 13 : 18, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .background(coral.opacity(ready ? 1 : 0.58), in: Circle())
                }
                .disabled(!ready && !running)
                .keyboardShortcut(.return, modifiers: .command)
                .accessibilityLabel(running ? "Stop" : "Ask Paws")
                .help(running ? "Stop" : "Ask Paws (Return)")
            }
            .font(.system(size: 13, weight: .medium, design: .rounded))
            .foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        .padding(.leading, 20).padding(.trailing, 14).padding(.top, 19).padding(.bottom, 13)
        .background(scheme == .light ? .white : Color(white: 0.15), in: RoundedRectangle(cornerRadius: 23))
        .overlay(RoundedRectangle(cornerRadius: 23).stroke(.primary.opacity(0.12)))
        .shadow(color: Color.black.opacity(0.065), radius: 15, y: 5)
    }

    private var result: some View {
        VStack(spacing: 16) {
            HStack {
                Image(nsImage: mark).resizable().scaledToFit().frame(width: 40, height: 40)
                Text("Paws").font(.system(size: 22, weight: .bold, design: .rounded))
                Spacer()
                Button("New question", systemImage: "square.and.pencil") {
                    answer = ""
                    question = ""
                    attachment = nil
                    focused = true
                }.keyboardShortcut("n")
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let attachment {
                        Label(attachment.lastPathComponent, systemImage: "photo").foregroundStyle(.secondary)
                    }
                    Text(clean.isEmpty ? "Describe this image." : clean).fontWeight(.semibold)
                    Divider()
                    Text(answer).lineSpacing(4)
                }
                .font(.system(size: 16, design: .rounded))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Button("Edit question", systemImage: "pencil") {
                    answer = ""
                    focused = true
                }
                Spacer()
                Button("Copy answer", systemImage: "doc.on.doc") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(answer, forType: .string)
                }
            }
        }
    }

    private func chooseImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg]
        panel.prompt = "Attach"
        if panel.runModal() == .OK { attachment = panel.url }
        focused = true
    }

    private func send() {
        guard ready && !running else { return }
        issue = nil
        running = true
        do {
            try model.ask(clean.isEmpty ? "Describe this image." : clean, image: attachment) { response in
                running = false
                switch response {
                case .success(let text): answer = text
                case .failure(let error): issue = error.localizedDescription
                }
            }
        } catch {
            running = false
            issue = error.localizedDescription
        }
    }

    private func stop() {
        model.stop()
        running = false
        focused = true
    }
}
