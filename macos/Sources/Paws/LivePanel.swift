import SwiftUI

@MainActor func makeLiveView(_ live: Live) -> NSView {
    NSHostingView(rootView: LivePanel(live: live))
}
struct LivePanel: View {
    @ObservedObject var live: Live
    @State private var command = ""
    private let coral = Color(red: 0.95, green: 0.36, blue: 0.39)
    private var replayLabel: String? {
        #if LIVE_TRIAL
        live.trialInputLabel
        #else
        nil
        #endif
    }
    private var inputLabel: String {
        replayLabel ?? (live.listening ? "Microphone on" : "Microphone off")
    }
    private var transcriptLine: String {
        live.transcript.isEmpty ? (replayLabel ?? "Try “Open WhatsApp”") : live.transcript
    }
    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 11) {
                if let mark = Bundle.main.url(forResource: "HighFive", withExtension: "png").flatMap(
                    NSImage.init(contentsOf:))
                {
                    Image(nsImage: mark).resizable().scaledToFit().frame(width: 40, height: 40)
                }
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        HStack(alignment: .center, spacing: 2) {
                            ForEach(0..<5) { i in
                                Capsule().fill(live.listening ? coral : .secondary).frame(
                                    width: 2.5, height: 4 + CGFloat(live.amplitude) * CGFloat([7, 13, 18, 11, 6][i]))
                            }
                        }.frame(height: 19).accessibilityLabel(inputLabel)
                        let ready = live.listening ? "Listening" : live.microphoneStarting ? "Starting microphone…" : "Ready"
                        Text(live.status == "Listening" ? (live.completed.isEmpty ? ready : "\(live.completed) · \(ready)") : live.status)
                            .font(.system(size: 14, weight: .semibold, design: .rounded)).lineLimit(1)
                            .minimumScaleFactor(0.85)
                            .help(live.status)
                    }
                    Text(transcriptLine)
                        .font(.system(size: 13, design: .rounded)).foregroundStyle(.secondary).lineLimit(1)
                        .truncationMode(.head)
                }.frame(maxWidth: .infinity, alignment: .leading)
                Button {
                    live.toggleMicrophone()
                } label: {
                    Image(systemName: live.listening ? "mic.fill" : "mic.slash").frame(width: 24, height: 32)
                }.disabled(live.microphoneStarting).help(live.listening ? "Mute microphone" : "Start microphone")
                Button {
                    live.expanded.toggle()
                } label: {
                    Image(systemName: live.expanded ? "chevron.up" : "chevron.down").frame(width: 24, height: 32)
                }.help("Session details")
                Button {
                    live.pauseOrResume()
                } label: {
                    Image(systemName: live.paused ? "play.fill" : "pause.fill").frame(width: 28, height: 32)
                }.help(live.paused ? "Resume" : "Pause actions")
                Button {
                    live.stop()
                } label: {
                    Image(systemName: "stop.fill").foregroundStyle(.white).frame(width: 34, height: 34).background(
                        coral, in: Circle())
                }.help("End Live · Esc twice")
            }.frame(height: 52)
            if let review = live.sendReview {
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    Text("Send in \(review.app)").font(.headline)
                    Text("From \(review.account)").font(.callout).foregroundStyle(.secondary)
                    Text("To \(review.recipient)").font(.callout.weight(.semibold))
                    ScrollView { Text(verbatim: review.text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                    HStack {
                        Spacer()
                        Button("Cancel") { live.cancelSend() }.buttonStyle(.bordered)
                        Button("Send message") { live.confirmSend(review.id) }.buttonStyle(.borderedProminent).tint(coral)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            } else if live.expanded {
                Divider()
                HStack {
                    TextField("Type a Live command", text: $command).onSubmit(submit)
                    Button("Run", action: submit).disabled(command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .buttonStyle(.bordered)
                }
                if !live.activeApp.isEmpty {
                    Text(live.activeApp).font(.callout.weight(.semibold)).frame(maxWidth: .infinity, alignment: .leading)
                }
                if live.accessibilityNeeded {
                    Button("Open Accessibility Settings") { live.openAccessibilitySettings() }
                        .font(.callout)
                        .foregroundStyle(coral)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if !live.screenAccess {
                    Button("Enable screen capture for vision") { live.requestScreenAccess() }
                        .font(.callout)
                        .foregroundStyle(coral)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        if !live.answer.isEmpty {
                            Text(live.answer).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                            Divider()
                        }
                        ForEach(live.events.indices, id: \.self) { i in
                            Text(live.events[i]).font(.system(size: 11, design: .monospaced)).frame(
                                maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                Text("On this Mac   ·   Voice by Underdog Woof").font(.caption).foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.plain).padding(.horizontal, 17).padding(.vertical, 14)
        .frame(width: 458, height: live.sendReview != nil ? 340 : live.expanded ? 330 : 88)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 29))
        .overlay(RoundedRectangle(cornerRadius: 29).stroke(.primary.opacity(0.08)))
    }

    private func submit() {
        live.submit(command)
        command = ""
    }
}
