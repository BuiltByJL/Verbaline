import Cocoa
import SwiftUI
import os

/// Verbaline Lite's only on-screen element: a small dark pill near the bottom of the screen.
/// Listening = one white dot that grows with your voice. Working = a small spinner. A message = short text.
final class LitePillModel: ObservableObject {
    enum Phase: Equatable { case listening, working, message(String) }
    @Published var phase: Phase = .listening
    @Published var level: CGFloat = 0
    @Published var visible = false
}

struct LitePillView: View {
    @ObservedObject var model: LitePillModel
    var body: some View {
        Group {
            switch model.phase {
            case .listening:
                Circle().fill(Color.white)
                    .frame(width: 7 + 9 * model.level, height: 7 + 9 * model.level)
                    .animation(.easeOut(duration: 0.12), value: model.level)
                    .frame(width: 44, height: 22)
            case .working:
                ProgressView().controlSize(.mini).tint(.white).frame(width: 44, height: 22)
            case .message(let text):
                Text(text).font(.system(size: 11, weight: .medium)).foregroundColor(.white)
                    .padding(.horizontal, 10).frame(height: 22)
            }
        }
        .background(Capsule().fill(Color.black.opacity(0.82)))
        // A thin light edge so the pill still stands out on dark windows and dark wallpaper.
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.35), lineWidth: 1))
        .opacity(model.visible ? 1 : 0)
        .animation(.easeInOut(duration: 0.15), value: model.visible)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

final class LitePill {
    static let log = Logger(subsystem: "local.verbaline.lite", category: "pill")
    let model = LitePillModel()
    private let panel: NSPanel
    private var hideWork: DispatchWorkItem?

    init() {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 320, height: 30),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .statusBar
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.contentView = NSHostingView(rootView: LitePillView(model: model))
    }

    func show(_ phase: LitePillModel.Phase) {
        hideWork?.cancel()
        model.phase = phase
        if phase == .listening { model.level = 0 }
        // The screen your mouse is on (with several screens, that's where you're looking); else the main one.
        let mouse = NSEvent.mouseLocation
        if let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main {
            let f = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(x: f.midX - panel.frame.width / 2, y: f.minY + 24))
        }
        panel.orderFrontRegardless()
        model.visible = true
        if phase == .listening {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                guard let self else { return }
                Self.log.notice("pill on \(self.panel.screen?.localizedName ?? "no screen", privacy: .public) at \(NSStringFromRect(self.panel.frame), privacy: .public), macOS says visible: \(self.panel.occlusionState.contains(.visible), privacy: .public), screens: \(NSScreen.screens.count, privacy: .public)")
            }
        }
    }

    /// 0…1 voice level from the recorder.
    func level(_ value: Float) {
        guard model.phase == .listening else { return }
        model.level = CGFloat(min(1, max(0, value)))
    }

    func hide() {
        model.visible = false
        let work = DispatchWorkItem { [weak self] in self?.panel.orderOut(nil) }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: work)
    }

    func flash(_ text: String, seconds: Double = 1.8) {
        show(.message(text))
        let work = DispatchWorkItem { [weak self] in self?.hide() }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }
}
