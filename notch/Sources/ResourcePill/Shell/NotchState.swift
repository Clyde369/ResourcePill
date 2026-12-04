import Observation
import SwiftUI

/// What the notch is doing right now. The shell decides, the views follow.
@MainActor @Observable final class NotchState {
    enum Phase { case closed, alert, open }

    let model: AppModel
    private(set) var phase = Phase.closed
    /// The drop-down being shown; kept while it slides away.
    private(set) var alert: NotchAlert?
    /// The hardware notch, or one as tall as the menu bar.
    var notch = CGSize(width: 179, height: 32)
    /// The pointer rests on the closed notch: it grows a touch.
    var peek = false
    var pinned = false
    /// Fingers on the trackpad: the page follows them, the sheet lifts.
    var swipe: CGFloat = 0
    var lift: CGFloat = 0
    /// Tabs with news since they were last looked at.
    private(set) var badges: Set<NotchTab> = []
    var systemReduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

    init(model: AppModel) { self.model = model }

    var plain: Bool { systemReduceMotion || model.settings.reducePizzazz || model.settings.performance == .low }
    /// Blur and moving backgrounds.
    var rich: Bool { !plain && model.settings.performance == .high }
    var ear: EarKind { model.earKind }
    /// Width of each ear.
    /// The Minecraft chip sits by the clock and Kuumba's on the other side, so both ears grow by the
    /// larger of the two, not their sum: the notch stays centred without pushing into the menu bar.
    /// Never over another app's menu bar icon or menu: chips go first, then the ears narrow.
    var earWidth: CGFloat {
        let left: CGFloat = showsMinecraft ? MinecraftChip.width + 8 : 0
        let right: CGFloat = showsKuumba ? KuumbaChip.width + 6 : 0
        return model.menuBar.cap(baseEar + max(left, right))
    }
    private var baseEar: CGFloat { model.settings.clock ? ear.besideClock : ear.width }
    private var room: CGFloat { model.menuBar.cap(.infinity) }
    /// Beside the clock once the server has ever answered, and only if it fits.
    var showsMinecraft: Bool { model.settings.has(.minecraft) && model.settings.clock && model.settings.minecraft && model.minecraft.known && baseEar + MinecraftChip.width + 8 <= room }
    var showsKuumba: Bool { model.settings.has(.kuumba) && model.kuumba.hasToken && baseEar + KuumbaChip.width + 6 <= room }
    /// Not in use and not pointed at: only the notch, with its strip (and the music's glow underneath).
    var tucked: Bool { model.settings.tuck && phase == .closed && !peek && !(model.settings.has(.meetings) && model.isRecording) }
    /// Resting, the time sits under the notch (the notch itself has no pixels to show it).
    var tuckedTime: Bool { tucked && model.settings.clock }
    var metrics: NotchMetrics { metrics(for: phase) }
    func metrics(for p: Phase) -> NotchMetrics {
        switch p {
        case .closed: .closed(notch: notch, ear: tucked ? 0 : earWidth, strip: model.settings.loadStrip, time: tuckedTime, peek: peek)
        case .alert: .alert(notch: notch, ear: earWidth)
        case .open: .open(notch: notch, lift: lift)
        }
    }

    var openAnimation: Animation { plain ? .easeOut(duration: 0.18) : .spring(model.settings.openSpring()) }
    var closeAnimation: Animation { plain ? .easeOut(duration: 0.16) : .spring(model.settings.closeSpring()) }

    func set(_ p: Phase) {
        guard p != phase else { return }
        withAnimation(p == .closed ? closeAnimation : openAnimation) {
            phase = p
            peek = false
            lift = 0
            swipe = 0
        }
        seen()
    }

    func setPeek(_ on: Bool) {
        guard peek != on else { return }
        withAnimation(openAnimation) { peek = on }
    }

    func show(_ a: NotchAlert) {
        // a newer alert flows into the one on screen; nothing jumps
        withAnimation(openAnimation) { alert = a }
        set(.alert)
    }

    func badge(_ t: NotchTab) { if model.tab != t { withAnimation(openAnimation) { _ = badges.insert(t) } } }

    func select(_ t: NotchTab) {
        guard t != model.tab else { return }
        withAnimation(openAnimation) {
            model.tab = t
            swipe = 0
        }
    }

    /// The open page's news has been seen.
    func seen() { if phase == .open, badges.contains(model.tab) { withAnimation(openAnimation) { _ = badges.remove(model.tab) } } }

    /// Left or right; false at the end of the row.
    @discardableResult func step(_ by: Int) -> Bool {
        guard let t = model.settings.tab(after: model.tab, by: by) else { return false }
        select(t)
        return true
    }
}

/// Rubber band: follows at first, then gives less and less.
func rubber(_ x: CGFloat, limit: CGFloat) -> CGFloat { limit * x / (abs(x) + limit) }
