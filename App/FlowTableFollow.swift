import AppKit
import SwiftUI

/// Scrolls the native table without changing the selected request or horizontal offset.
struct FlowTableFollow: NSViewRepresentable {
    struct Target: Equatable {
        let flowID: String
        let rowCount: Int
        let newestAtBottom: Bool
    }

    let target: Target?

    func makeNSView(context: Context) -> Anchor { Anchor() }

    func updateNSView(_ view: Anchor, context: Context) {
        view.setTarget(target)
    }

    final class Anchor: NSView {
        private var target: Target?
        private var applied: Target?
        private var pending: DispatchWorkItem?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            applied = nil
            scheduleScroll()
        }

        func setTarget(_ target: Target?) {
            guard self.target != target else { return }
            self.target = target
            if target == nil { applied = nil }
            scheduleScroll()
        }

        private func scheduleScroll(retries: Int = 3) {
            pending?.cancel()
            guard window != nil, let target, applied != target else { return }
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.target == target else { return }
                if let table = self.findTable(), table.numberOfRows == target.rowCount {
                    table.scrollRowToVisible(target.newestAtBottom ? target.rowCount - 1 : 0)
                    self.applied = target
                } else if retries > 0 {
                    self.scheduleScroll(retries: retries - 1)
                }
            }
            pending = work
            DispatchQueue.main.asyncAfter(deadline: .now() + (retries == 3 ? 0 : 0.025), execute: work)
        }

        private func findTable() -> NSTableView? {
            var ancestor = superview
            while let container = ancestor {
                if let table = findTable(in: container) { return table }
                ancestor = container.superview
            }
            return nil
        }

        private func findTable(in view: NSView) -> NSTableView? {
            if let table = view as? NSTableView, table.tableColumns.count > 1 { return table }
            for subview in view.subviews {
                if let table = findTable(in: subview) { return table }
            }
            return nil
        }
    }
}
