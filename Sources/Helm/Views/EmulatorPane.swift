import SwiftUI
import HelmCore

struct EmulatorPane: View {
    @Environment(AppState.self) private var app
    let project: Project

    @State private var controller: EmulatorController?
    @State private var selectedAVD: String?
    @State private var availableAVDs: [String] = []
    @State private var typedText = ""

    var body: some View {
        Group {
            if let controller {
                content(controller)
            } else {
                Color.clear
            }
        }
        .onAppear {
            if controller == nil { controller = app.emulator(for: project) }
            refreshAVDs()
        }
        .onDisappear {
            controller?.stopMirroring()
        }
    }

    @ViewBuilder
    private func content(_ controller: EmulatorController) -> some View {
        switch controller.bootState {
        case .notRunning:
            pickerState(controller)
        case .booting:
            bootingState(controller)
        case .ready:
            readyState(controller)
                .onAppear {
                    if let adb = app.adbPath { controller.startMirroring(adbPath: adb) }
                }
        case .failed(let message):
            failedState(controller, message)
        }
    }

    // MARK: - States

    @ViewBuilder
    private func pickerState(_ controller: EmulatorController) -> some View {
        if app.androidSDKPath == nil {
            emptyState(
                title: "Android SDK not found", message: "Set its path in Settings.",
                systemImage: "exclamationmark.triangle.fill")
        } else if availableAVDs.isEmpty {
            VStack(spacing: 14) {
                emptyState(
                    title: "No AVDs found", message: "Create one in Android Studio, then refresh.",
                    systemImage: "candybarphone")
                Button("Refresh") { refreshAVDs() }
                    .buttonStyle(.helmPrimary)
            }
        } else {
            VStack(spacing: 14) {
                Text("Choose a device").font(.headline).foregroundStyle(Theme.textPrimary)
                Picker("AVD", selection: $selectedAVD) {
                    ForEach(availableAVDs, id: \.self) { avd in
                        Text(avd).tag(Optional(avd))
                    }
                }
                .labelsHidden()
                .frame(width: 280)
                Button("Launch") {
                    guard let avd = selectedAVD, let emulatorPath = app.emulatorPath, let adb = app.adbPath else { return }
                    controller.boot(avd: avd, emulatorPath: emulatorPath, adbPath: adb)
                }
                .buttonStyle(.helmPrimary)
                .disabled(selectedAVD == nil || app.emulatorPath == nil || app.adbPath == nil)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func bootingState(_ controller: EmulatorController) -> some View {
        VStack(spacing: 14) {
            ProgressView()
            Text("Booting \(controller.bootedAVD ?? "emulator")…")
                .font(.headline).foregroundStyle(Theme.textPrimary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func failedState(_ controller: EmulatorController, _ message: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 32)).foregroundStyle(Theme.danger)
            Text(message).font(.callout).foregroundStyle(Theme.textSecondary).multilineTextAlignment(.center)
            Button("Try Again") { controller.stop() }
                .buttonStyle(.helmPrimary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
    }

    private func readyState(_ controller: EmulatorController) -> some View {
        VStack(spacing: 0) {
            toolbar(controller)
            Divider().overlay(Theme.stroke)
            GeometryReader { geo in
                if let frame = controller.currentFrame {
                    Image(frame, scale: 1, orientation: .up, label: Text(""))
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .contentShape(Rectangle())
                        .gesture(
                            swipeGesture(controller, displaySize: geo.size, image: frame)
                                .exclusively(before: tapGesture(controller, displaySize: geo.size, image: frame))
                        )
                } else {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
    }

    private func toolbar(_ controller: EmulatorController) -> some View {
        HStack(spacing: 10) {
            Text(controller.bootedAVD ?? "").font(.caption.weight(.medium)).foregroundStyle(Theme.textSecondary)
            TextField("Type text, press Return to send", text: $typedText)
                .textFieldStyle(.roundedBorder)
                .onSubmit {
                    guard !typedText.isEmpty, let adb = app.adbPath else { return }
                    controller.typeText(typedText, adbPath: adb)
                    typedText = ""
                }
            Spacer()
            Button("Stop") { controller.stop() }
                .buttonStyle(.plain).foregroundStyle(Theme.danger)
        }
        .padding(.horizontal, 12).padding(.vertical, 7)
        .background(Theme.sidebar)
    }

    // MARK: - Gestures

    private func tapGesture(_ controller: EmulatorController, displaySize: CGSize, image: CGImage) -> some Gesture {
        SpatialTapGesture().onEnded { value in
            guard let adb = app.adbPath, let device = controller.deviceSize else { return }
            let point = AndroidEmulatorService.devicePoint(
                viewPoint: value.location, displaySize: displaySize,
                imageWidth: image.width, imageHeight: image.height,
                deviceWidth: device.width, deviceHeight: device.height)
            controller.tap(x: point.x, y: point.y, adbPath: adb)
        }
    }

    private func swipeGesture(_ controller: EmulatorController, displaySize: CGSize, image: CGImage) -> some Gesture {
        DragGesture(minimumDistance: 8).onEnded { value in
            guard let adb = app.adbPath, let device = controller.deviceSize else { return }
            let start = AndroidEmulatorService.devicePoint(
                viewPoint: value.startLocation, displaySize: displaySize,
                imageWidth: image.width, imageHeight: image.height,
                deviceWidth: device.width, deviceHeight: device.height)
            let end = AndroidEmulatorService.devicePoint(
                viewPoint: value.location, displaySize: displaySize,
                imageWidth: image.width, imageHeight: image.height,
                deviceWidth: device.width, deviceHeight: device.height)
            controller.swipe(from: start, to: end, adbPath: adb)
        }
    }

    // MARK: - Helpers

    private func refreshAVDs() {
        guard let emulatorPath = app.emulatorPath else { availableAVDs = []; return }
        Task {
            let result = await ProcessRunner.runAsync(executable: emulatorPath, arguments: ["-list-avds"])
            let avds = AndroidEmulatorService.parseAVDList(result.stdout)
            availableAVDs = avds
            if selectedAVD == nil { selectedAVD = avds.first }
        }
    }

    private func emptyState(title: String, message: String, systemImage: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: systemImage).font(.system(size: 32)).foregroundStyle(Theme.textTertiary)
            Text(title).font(.headline).foregroundStyle(Theme.textPrimary)
            Text(message).font(.callout).foregroundStyle(Theme.textSecondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
