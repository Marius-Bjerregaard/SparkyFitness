import AVFoundation
import PhotosUI
import SparkyKit
import SwiftUI

/// Where food is typed, spoken or photographed.
struct Composer: View {
    let isBusy: Bool
    /// False while a message waits for the connection to come back.
    let isReady: Bool
    @Binding var text: String
    @Binding var pictures: [Picture]
    /// Returns whether it was sent.
    let onSend: (String, [Data]) -> Bool
    let onStop: () -> Void

    @State private var dictation = Dictation()
    @State private var textBeforeDictation = ""
    /// What dictation last put in the field.
    @State private var dictated = ""
    /// False just after sending, so a double tap does not stop the answer.
    @State private var canStop = false
    /// Pictures on their way from the library, often from iCloud.
    @State private var loading = 0
    @State private var pictureFailed = false
    @State private var pickedItems: [PhotosPickerItem] = []
    @State private var showsLibrary = false
    @State private var showsCamera = false
    @Environment(\.scenePhase) private var scenePhase
    @FocusState private var isFocused: Bool

    private static let mostPictures = 4

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !pictures.isEmpty || loading > 0 { thumbnails }
            GlassEffectContainer(spacing: 8) {
                HStack(alignment: .bottom, spacing: 8) {
                    pictureMenu
                    field
                    mainButton
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .photosPicker(
            isPresented: $showsLibrary, selection: $pickedItems,
            maxSelectionCount: Self.mostPictures, matching: .images)
        .fullScreenCover(isPresented: $showsCamera) {
            CameraView { data in Task { await add { data } } }
                .ignoresSafeArea()
        }
        .onChange(of: pickedItems) { _, items in
            guard !items.isEmpty else { return }
            pickedItems = []
            for item in items {
                Task { await add { try? await item.loadTransferable(type: Data.self) } }
            }
        }
        .onChange(of: dictation.text) { _, spoken in
            guard !spoken.isEmpty else { return }
            // The person is correcting the text, and their word is the last.
            guard text == dictated else { return dictation.cancel() }
            dictated = [textBeforeDictation, spoken].filter { !$0.isEmpty }
                .joined(separator: " ")
            text = dictated
        }
        .task(id: isBusy) {
            canStop = false
            guard isBusy else { return }
            try? await Task.sleep(for: .milliseconds(600))
            if !Task.isCancelled { canStop = true }
        }
        .onDisappear { dictation.cancel() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { dictation.stop() }
        }
        .onReceive(
            NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)
                .receive(on: RunLoop.main)
        ) { _ in dictation.stop() }
        .onReceive(
            NotificationCenter.default.publisher(for: .AVAudioEngineConfigurationChange)
                .receive(on: RunLoop.main)
        ) { _ in dictation.checkMicrophone() }
        .alert("Billedet kunne ikke hentes", isPresented: $pictureFailed) {
        } message: {
            Text("Prøv igen, eller vælg et andet.")
        }
        .alert(
            "Tale virker ikke lige nu",
            isPresented: Binding(
                get: { dictation.problem != nil }, set: { if !$0 { dictation.problem = nil } })
        ) {
        } message: {
            Text(dictation.problem ?? "")
        }
    }

    private var pictureMenu: some View {
        Menu {
            if CameraView.isAvailable {
                Button("Tag et billede", systemImage: "camera") { showsCamera = true }
            }
            Button("Vælg et billede", systemImage: "photo") { showsLibrary = true }
        } label: {
            Image(systemName: "camera")
                .font(.body.weight(.medium))
                .frame(width: 44, height: 44)
                .contentShape(.circle)
        }
        .glassEffect(.regular.interactive(), in: .circle)
        .disabled(pictures.count + loading >= Self.mostPictures)
        .accessibilityLabel("Tilføj billede")
    }

    private var field: some View {
        TextField(
            dictation.isListening ? "Jeg lytter …" : "Skriv, hvad du har spist", text: $text,
            axis: .vertical
        )
        .lineLimit(1...6)
        .focused($isFocused)
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
        .frame(minHeight: 44)
        .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 22))
        .accessibilityIdentifier("composer")
    }

    private var canSend: Bool {
        !pictures.isEmpty || !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    @ViewBuilder private var mainButton: some View {
        if isBusy {
            round("Stop svaret", icon: "stop.fill", action: onStop)
                .disabled(!canStop)
        } else if dictation.isListening {
            round("Færdig med at tale", icon: "checkmark") { dictation.stop() }
                .symbolEffect(.pulse)
        } else if canSend {
            round("Send", icon: "arrow.up", action: send)
                .disabled(!isReady || loading > 0)
        } else {
            round("Tal i stedet", icon: "mic.fill") {
                textBeforeDictation = text
                dictated = text
                Task { await dictation.start() }
            }
        }
    }

    private func round(
        _ label: LocalizedStringKey, icon: String, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.body.weight(.semibold))
                .frame(width: 32, height: 32)
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(.glassProminent)
        .buttonBorderShape(.circle)
        .accessibilityLabel(label)
    }

    private var thumbnails: some View {
        HStack {
            ForEach(pictures) { picture in
                Button {
                    pictures.removeAll { $0.id == picture.id }
                } label: {
                    Image(uiImage: picture.thumbnail)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 64, height: 64)
                        .clipShape(.rect(cornerRadius: 14))
                        .overlay(alignment: .topTrailing) {
                            Image(systemName: "xmark.circle.fill")
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(.white, .black.opacity(0.6))
                                .padding(4)
                        }
                }
                .accessibilityLabel("Fjern billedet")
            }
            ForEach(0..<loading, id: \.self) { _ in
                ProgressView()
                    .frame(width: 64, height: 64)
                    .background(.fill.tertiary, in: .rect(cornerRadius: 14))
                    .accessibilityLabel("Henter billedet")
            }
        }
    }

    private func add(_ load: () async -> Data?) async {
        guard pictures.count + loading < Self.mostPictures else { return }
        loading += 1
        defer { loading -= 1 }
        guard let data = await load(), let picture = await Picture.make(from: data) else {
            pictureFailed = true
            return
        }
        pictures.append(picture)
    }

    private func send() {
        guard onSend(text, pictures.map(\.jpeg)) else { return }
        dictation.cancel()
        text = ""
        pictures = []
    }
}
