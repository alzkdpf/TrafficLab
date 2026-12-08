import AppKit
import SwiftUI

/// Keeps native table scrolling and row appearance in sync with the displayed requests.
struct FlowTableFollow: NSViewRepresentable {
    struct Target: Equatable {
        let flowID: String
        let rowCount: Int
        let newestAtBottom: Bool
    }

    let target: Target?
    let overriddenRows: Set<Int>
    let rowCount: Int

    func makeNSView(context: Context) -> Anchor { Anchor() }

    func updateNSView(_ view: Anchor, context: Context) {
        view.setTarget(target)
        view.setOverrides(overriddenRows, rowCount: rowCount)
    }

    final class Anchor: NSView {
        private var target: Target?
        private var applied: Target?
        private var pending: DispatchWorkItem?
        private var overriddenRows: Set<Int> = []
        private var expectedRowCount = 0
        private weak var observedTable: NSTableView?
        private var rowObservers: [NSObjectProtocol] = []
        private let originalBackgrounds = NSMapTable<NSTableRowView, NSColor>.weakToStrongObjects()
        private var pendingAppearance: DispatchWorkItem?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            applied = nil
            scheduleScroll()
            if window == nil { stopObservingRows() }
            else { scheduleAppearance() }
        }

        func setOverrides(_ rows: Set<Int>, rowCount: Int) {
            guard overriddenRows != rows || expectedRowCount != rowCount else { return }
            overriddenRows = rows
            expectedRowCount = rowCount
            scheduleAppearance()
        }

        private func scheduleAppearance(retries: Int = 3) {
            pendingAppearance?.cancel()
            guard window != nil else { return }
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                guard let table = self.findTable(), table.numberOfRows == self.expectedRowCount else {
                    if retries > 0 { self.scheduleAppearance(retries: retries - 1) }
                    return
                }
                self.observeRows(in: table)
                self.applyRowAppearance()
            }
            pendingAppearance = work
            DispatchQueue.main.asyncAfter(deadline: .now() + (retries == 3 ? 0 : 0.025), execute: work)
        }

        private func observeRows(in table: NSTableView) {
            guard observedTable !== table else { return }
            stopObservingRows()
            observedTable = table
            let center = NotificationCenter.default
            if let clip = table.enclosingScrollView?.contentView {
                clip.postsBoundsChangedNotifications = true
                rowObservers.append(center.addObserver(forName: NSView.boundsDidChangeNotification, object: clip, queue: .main) { [weak self] _ in
                    DispatchQueue.main.async { self?.applyRowAppearance() }
                })
            }
            rowObservers.append(center.addObserver(forName: NSTableView.selectionDidChangeNotification, object: table, queue: .main) { [weak self] _ in
                DispatchQueue.main.async { self?.applyRowAppearance() }
            })
        }

        private func stopObservingRows() {
            for token in rowObservers { NotificationCenter.default.removeObserver(token) }
            rowObservers.removeAll()
            for row in originalBackgrounds.keyEnumerator().allObjects.compactMap({ $0 as? NSTableRowView }) {
                if let color = originalBackgrounds.object(forKey: row) { row.backgroundColor = color }
            }
            originalBackgrounds.removeAllObjects()
            observedTable = nil
        }

        private func applyRowAppearance() {
            guard let table = observedTable, table.numberOfRows == expectedRowCount else { return }
            table.enumerateAvailableRowViews { rowView, row in
                if self.overriddenRows.contains(row), !table.selectedRowIndexes.contains(row) {
                    if self.originalBackgrounds.object(forKey: rowView) == nil {
                        self.originalBackgrounds.setObject(rowView.backgroundColor, forKey: rowView)
                    }
                    rowView.backgroundColor = NSColor.systemPurple.withAlphaComponent(0.12)
                } else if let color = self.originalBackgrounds.object(forKey: rowView) {
                    rowView.backgroundColor = color
                    self.originalBackgrounds.removeObject(forKey: rowView)
                }
            }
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
