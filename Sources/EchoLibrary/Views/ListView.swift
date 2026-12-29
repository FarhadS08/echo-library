import SwiftUI

struct ListRow: Equatable, Identifiable {
    var id: String
    var cells: [String]
    var cover: CoverSource?
    var showsCover = false
    /// Shows a "›", as Podium does for everything that opens another list.
    var opens = false
    /// How deep a folder is inside other folders.
    var level = 0
    /// Nil when there is nothing to unfold.
    var isUnfolded: Bool?
    /// Locked songs are written in the color of side text and can't be dragged.
    var isQuiet = false
    var mark: String?
    var hasLineAbove = false
}

struct ListColumn: Equatable {
    var id: String
    var title = ""
    /// Columns share the width of the list by weight, except those with a width of their own.
    var weight: CGFloat = 0
    var width: CGFloat = 0
    var isRight = false
    var role = Role.text
}

struct MenuChoice {
    var title: String
    var isEnabled = true
    var action: () -> Void
    @MainActor static let line = MenuChoice(title: "", action: {})
    var isLine: Bool { title.isEmpty }
}

/// What a list does when somebody uses it.
struct ListActions {
    /// Any click on a row, also on the one that is selected already.
    var click: ((String) -> Void)?
    /// Double click or Return.
    var open: ((String) -> Void)?
    var fold: ((String) -> Void)?
    var sort: ((String) -> Void)?
    /// The arrow keys: -1 for left, 1 for right.
    var side: ((Int) -> Void)?
    var space: (() -> Void)?
    var delete: (() -> Void)?
    var menu: ((String) -> [MenuChoice])?
    /// Whether songs can be dropped on this row.
    var accepts: ((String) -> Bool)?
    var drop: ((_ songs: [String], _ row: String) -> Void)?
}

/// Podium's list on a native Mac table: rows over the whole width, one bar for the selection, and a "›" on what opens.
struct ListView: NSViewRepresentable {
    /// Which list this is. A new one starts at the top.
    var id: String
    /// What VoiceOver calls it.
    var name: String
    var rows: [ListRow]
    var columns: [ListColumn]
    var theme: Theme
    @Binding var picked: Set<String>
    var allowsSeveral = true
    /// For a list that shows where the person is: a click below the last row doesn't take the bar away.
    var keepsSelection = false
    var showsTitles = false
    var isDraggable = false
    var rowHeight: CGFloat = 28
    var textSize: CGFloat = 14.5
    var sorting: (column: String, isUp: Bool)?
    var actions = ListActions()

    func makeCoordinator() -> ListController { ListController(self) }

    func makeNSView(context: Context) -> NSScrollView { context.coordinator.makeScrollView() }

    func updateNSView(_ view: NSScrollView, context: Context) { context.coordinator.show(self) }
}

@MainActor
final class ListController: NSObject, NSTableViewDelegate, NSTableViewDataSource {
    private(set) var list: ListView
    private(set) var rows: [ListRow] = []
    private var position: [String: Int] = [:]
    private let table = ListTableView()
    private var isFirstTime = true
    /// True while the selection is changed by the app and not by a person.
    private var isUpdating = false

    init(_ list: ListView) { self.list = list }

    func makeScrollView() -> NSScrollView {
        table.controller = self
        table.delegate = self
        table.dataSource = self
        table.style = .plain
        table.backgroundColor = .clear
        table.intercellSpacing = .zero
        table.focusRingType = .none
        table.gridStyleMask = []
        table.allowsColumnReordering = false
        table.allowsColumnResizing = false
        table.columnAutoresizingStyle = .noColumnAutoresizing
        table.target = self
        table.action = #selector(clicked)
        table.doubleAction = #selector(doubleClicked)
        table.registerForDraggedTypes([.string])
        table.setDraggingSourceOperationMask(.move, forLocal: true)
        table.setDraggingSourceOperationMask([], forLocal: false)

        let view = NSScrollView()
        view.documentView = table
        view.drawsBackground = false
        view.borderType = .noBorder
        view.hasVerticalScroller = true
        view.verticalScroller = ScrollMark()
        view.scrollerStyle = .legacy
        view.autohidesScrollers = true
        view.automaticallyAdjustsContentInsets = false
        return view
    }

    // MARK: showing a list

    func show(_ new: ListView) {
        let old = list
        list = new
        isUpdating = true
        defer {
            isUpdating = false
            isFirstTime = false
        }
        let hasNewTheme = isFirstTime || old.theme != new.theme
        let hasNewColumns = isFirstTime || old.columns != new.columns
        let isOtherList = isFirstTime || old.id != new.id
        table.setAccessibilityLabel(new.name)
        table.rowHeight = new.rowHeight
        table.allowsMultipleSelection = new.allowsSeveral
        table.allowsEmptySelection = true
        if hasNewTheme || hasNewColumns || old.showsTitles != new.showsTitles || old.sorting?.column != new.sorting?.column
            || old.sorting?.isUp != new.sorting?.isUp
        {
            showColumns()
        }
        if hasNewTheme || hasNewColumns || rows != new.rows {
            rows = new.rows
            position = Dictionary(rows.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
            table.reloadData()
        }
        table.fitColumns()
        (table.enclosingScrollView?.verticalScroller as? ScrollMark)?.color = new.theme.color(.scrollMark)
        select(new.picked, isOtherList: isOtherList)
    }

    private func showColumns() {
        if table.tableColumns.map(\.identifier.rawValue) != list.columns.map(\.id) {
            table.tableColumns.forEach(table.removeTableColumn)
            for column in list.columns {
                let new = NSTableColumn(identifier: .init(column.id))
                new.headerCell = ColumnTitle(textCell: column.title)
                table.addTableColumn(new)
            }
        }
        for (tableColumn, column) in zip(table.tableColumns, list.columns) { (tableColumn.headerCell as? ColumnTitle)?.show(column, list) }
        if !list.showsTitles {
            table.headerView = nil
        } else if table.headerView == nil {
            table.headerView = NSTableHeaderView(frame: NSRect(x: 0, y: 0, width: 100, height: 24))
        }
        table.headerView?.needsDisplay = true
    }

    private func select(_ picked: Set<String>, isOtherList: Bool) {
        let wanted = IndexSet(picked.compactMap { position[$0] })
        let first = wanted.first
        if wanted != table.selectedRowIndexes {
            table.selectRowIndexes(wanted, byExtendingSelection: false)
            if !isOtherList, let first, wanted.count == 1 { table.scrollRowToVisible(first) }
        }
        guard isOtherList, !rows.isEmpty else { return }
        if let first, first > 5 {
            table.scrollRowToVisible(min(first + 4, rows.count - 1))
        } else {
            table.scroll(NSPoint(x: 0, y: -(table.headerView?.frame.height ?? 0)))
        }
    }

    var pickedRows: [ListRow] { table.selectedRowIndexes.compactMap { rows.indices.contains($0) ? rows[$0] : nil } }

    // MARK: what the table asks for

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let view = ListRowView()
        view.theme = list.theme
        view.hasLineAbove = rows[row].hasLineAbove
        return view
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let id = tableColumn?.identifier, let column = list.columns.firstIndex(where: { $0.id == id.rawValue }) else { return nil }
        let cell = tableView.makeView(withIdentifier: id, owner: nil) as? ListCell ?? ListCell()
        cell.identifier = id
        cell.show(rows[row], column, in: list) { [weak self] in self?.list.actions.fold?($0) }
        return cell
    }

    func tableView(_ tableView: NSTableView, didAdd rowView: NSTableRowView, forRow row: Int) { (rowView as? ListRowView)?.colorCells() }

    /// Typing the first letters of a name goes to it.
    func tableView(_ tableView: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int) -> String? {
        tableColumn?.identifier.rawValue == list.columns.first?.id ? rows[row].cells.first : nil
    }

    // MARK: what a person does

    func tableView(_ tableView: NSTableView, didClick tableColumn: NSTableColumn) { list.actions.sort?(tableColumn.identifier.rawValue) }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !isUpdating else { return }
        if list.keepsSelection, table.selectedRowIndexes.isEmpty {
            isUpdating = true
            select(list.picked, isOtherList: false)
            isUpdating = false
        } else {
            list.picked = Set(pickedRows.map(\.id))
        }
    }

    private var clickedRow: String? { rows.indices.contains(table.clickedRow) ? rows[table.clickedRow].id : nil }

    @objc private func clicked() { if let row = clickedRow { list.actions.click?(row) } }

    @objc private func doubleClicked() { if let row = clickedRow { list.actions.open?(row) } }

    // MARK: dragging songs to a folder

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        list.isDraggable && !rows[row].isQuiet ? rows[row].id as NSString : nil
    }

    func tableView(
        _ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
        proposedDropOperation operation: NSTableView.DropOperation
    ) -> NSDragOperation {
        let row = operation == .above ? min(row, rows.count - 1) : row
        guard let source = info.draggingSource as? ListTableView, source !== tableView, rows.indices.contains(row),
            list.actions.accepts?(rows[row].id) == true
        else { return [] }
        tableView.setDropRow(row, dropOperation: .on)
        return .move
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
        let songs = info.draggingPasteboard.readObjects(forClasses: [NSString.self]) as? [String] ?? []
        guard rows.indices.contains(row), !songs.isEmpty else { return false }
        let target = rows[row].id
        DispatchQueue.main.async { self.list.actions.drop?(songs, target) }
        return true
    }
}

final class ListTableView: NSTableView {
    weak var controller: ListController?
    private enum Key {
        static let enter: UInt16 = 36, keypadEnter: UInt16 = 76, space: UInt16 = 49, delete: UInt16 = 51, forwardDelete: UInt16 = 117,
            left: UInt16 = 123, right: UInt16 = 124
    }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        fitColumns()
    }

    /// Shares the width of the list between the columns. The last one gets what is left by rounding.
    func fitColumns() {
        guard let columns = controller?.list.columns, let width = enclosingScrollView?.contentSize.width, width > 50,
            tableColumns.count == columns.count
        else { return }
        let fixed = columns.reduce(0) { $0 + $1.width }
        let weights = max(columns.reduce(0) { $0 + $1.weight }, 0.001)
        var left = width
        for (i, column) in columns.enumerated() {
            let share = i == columns.count - 1 ? left : column.width > 0 ? column.width : floor((width - fixed) * column.weight / weights)
            if abs(tableColumns[i].width - share) > 0.5 { tableColumns[i].width = share }
            left -= share
        }
    }

    override func keyDown(with event: NSEvent) {
        guard let controller, event.modifierFlags.intersection([.command, .option, .control]).isEmpty else {
            return super.keyDown(with: event)
        }
        let actions = controller.list.actions
        switch event.keyCode {
        case Key.enter, Key.keypadEnter: if let row = controller.pickedRows.first { actions.open?(row.id) }
        case Key.space: actions.space?()
        case Key.delete, Key.forwardDelete: actions.delete?()
        case Key.left: actions.side?(-1)
        case Key.right: actions.side?(1)
        default: super.keyDown(with: event)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let row = row(at: convert(event.locationInWindow, from: nil))
        guard let controller, controller.rows.indices.contains(row), let choices = controller.list.actions.menu else { return nil }
        if !selectedRowIndexes.contains(row) { selectRowIndexes([row], byExtendingSelection: false) }
        window?.makeFirstResponder(self)
        let menu = NSMenu()
        menu.autoenablesItems = false
        for choice in choices(controller.rows[row].id) { menu.addItem(choice.isLine ? .separator() : MenuItem(choice)) }
        return menu.items.isEmpty ? nil : menu
    }

    private final class MenuItem: NSMenuItem {
        private let choice: MenuChoice
        init(_ choice: MenuChoice) {
            self.choice = choice
            super.init(title: choice.title, action: #selector(choose), keyEquivalent: "")
            target = self
            isEnabled = choice.isEnabled
        }
        required init(coder: NSCoder) { fatalError("only made in code") }
        @objc private func choose() { choice.action() }
    }

    // The bar has another color in the list that has the keyboard.
    override func becomeFirstResponder() -> Bool {
        defer { colorRows() }
        return super.becomeFirstResponder()
    }
    override func resignFirstResponder() -> Bool {
        defer { DispatchQueue.main.async { self.colorRows() } }
        return super.resignFirstResponder()
    }
    private func colorRows() { enumerateAvailableRowViews { view, _ in (view as? ListRowView)?.colorCells() } }

    override func drawBackground(inClipRect clipRect: NSRect) {}
}

private final class ListRowView: NSTableRowView {
    var theme = Theme.plain
    var hasLineAbove = false
    override var isSelected: Bool { didSet { colorCells() } }
    override var isEmphasized: Bool { didSet { colorCells() } }
    /// The full bar belongs to the list that has the keyboard. In the other one a calm bar shows the place.
    var hasFullBar: Bool { isSelected && isEmphasized }

    func colorCells() {
        needsDisplay = true
        for column in 0..<numberOfColumns { (view(atColumn: column) as? ListCell)?.color(onBar: hasFullBar) }
    }

    override func drawBackground(in dirtyRect: NSRect) {
        guard hasLineAbove else { return }
        theme.color(.line).setFill()
        NSRect(x: 12, y: 0, width: bounds.width - 24, height: 1).fill()
    }

    override func drawSelection(in dirtyRect: NSRect) {
        if isEmphasized { return theme.drawBar(in: bounds, isFlipped: isFlipped) }
        theme.color(.line).withAlphaComponent(0.55).setFill()
        bounds.fill()
    }

    override func drawDraggingDestinationFeedback(in dirtyRect: NSRect) {
        theme.color(.text).setStroke()
        let frame = NSBezierPath(rect: bounds.insetBy(dx: 1, dy: 1))
        frame.lineWidth = 2
        frame.stroke()
    }
}

private final class ListCell: NSTableCellView {
    private let label = NSTextField(labelWithString: ""), arrow = NSTextField(labelWithString: "›"), picture = NSImageView(),
        unfold = UnfoldButton()
    private var theme = Theme.plain
    private var role = Role.text
    private var cover: CoverSource?
    private var loading: Operation?
    private var isFirst = false, isLast = false
    private var indent: CGFloat = 0

    init() {
        super.init(frame: .zero)
        label.lineBreakMode = .byTruncatingTail
        label.cell?.usesSingleLineMode = true
        label.allowsDefaultTighteningForTruncation = true
        picture.imageScaling = .scaleAxesIndependently
        picture.wantsLayer = true
        picture.setAccessibilityElement(false)
        arrow.setAccessibilityElement(false)
        [picture, label, arrow, unfold].forEach(addSubview)
        textField = label
    }
    required init?(coder: NSCoder) { fatalError("only made in code") }

    override var isFlipped: Bool { true }

    func show(_ row: ListRow, _ index: Int, in list: ListView, fold: @escaping (String) -> Void) {
        let column = list.columns[index]
        theme = list.theme
        isFirst = index == 0
        isLast = index == list.columns.count - 1
        indent = CGFloat(row.level) * 14
        role = row.isQuiet && isFirst ? .second : column.role

        let text = row.cells.indices.contains(index) ? row.cells[index] : ""
        label.stringValue = isFirst && row.mark != nil ? "\(row.mark!) \(text)" : text
        label.font = Face.font(list.textSize)
        label.alignment = column.isRight ? .right : .left
        arrow.font = Face.font(list.textSize + 2, isBold: true)
        arrow.isHidden = !(row.opens && isLast)
        unfold.isHidden = !isFirst || row.isUnfolded == nil
        unfold.isUnfolded = row.isUnfolded == true
        unfold.action = { fold(row.id) }
        picture.isHidden = !isFirst || !row.showsCover
        picture.layer?.backgroundColor = theme.color(.header).cgColor
        if !picture.isHidden { show(row.cover, pixels: Int(list.rowHeight * 2)) }
        color(onBar: (superview as? ListRowView)?.hasFullBar ?? false)
        needsLayout = true
    }

    private func show(_ new: CoverSource?, pixels: Int) {
        if new == cover, picture.image != nil { return }
        loading?.cancel()
        cover = new
        picture.image = nil
        guard let new else { return }
        if let image = Covers.shared.ready(new, pixels) {
            picture.image = NSImage(cgImage: image, size: .zero)
        } else {
            loading = Covers.shared.load(new, pixels) { [weak self] image in
                if let self, cover == new, let image { picture.image = NSImage(cgImage: image, size: .zero) }
            }
        }
    }

    func color(onBar: Bool) {
        label.textColor = theme.color(onBar ? theme.pickedText : role)
        arrow.textColor = theme.color(onBar ? theme.pickedText : .chevron)
        unfold.color = theme.color(onBar ? theme.pickedText : .chevron)
    }

    override func layout() {
        super.layout()
        var start: CGFloat = isFirst ? 12 + indent : 6
        var end = bounds.width - (isLast ? 14 : 6)
        if !picture.isHidden {
            picture.frame = NSRect(x: 0, y: 0, width: bounds.height, height: bounds.height)
            start = bounds.height + 10
        }
        if !arrow.isHidden {
            let size = arrow.intrinsicContentSize
            let width = ceil(size.width)
            arrow.frame = NSRect(x: end - width + 2, y: (bounds.height - size.height) / 2 - 1, width: width, height: size.height)
            end -= width + 6
        }
        if !unfold.isHidden {
            unfold.frame = NSRect(x: end - 16, y: 0, width: 24, height: bounds.height)
            end -= 22
        }
        // A label keeps two points free on both sides.
        let height = label.intrinsicContentSize.height
        label.frame = NSRect(x: start - 2, y: (bounds.height - height) / 2, width: max(0, end - start) + 4, height: height)
    }
}

/// Shows or hides the folders inside a folder.
private final class UnfoldButton: NSView {
    var isUnfolded = false { didSet { needsDisplay = true } }
    var color = NSColor.gray { didSet { needsDisplay = true } }
    var action: () -> Void = {}

    override func draw(_ dirtyRect: NSRect) {
        let x = bounds.midX
        let y = bounds.midY
        let path = NSBezierPath()
        let points = isUnfolded ? [(-4.0, 2.0), (0, -2), (4, 2)] : [(-2, 4), (2, 0), (-2, -4)]
        path.move(to: NSPoint(x: x + points[0].0, y: y + points[0].1))
        for point in points.dropFirst() { path.line(to: NSPoint(x: x + point.0, y: y + point.1)) }
        path.lineWidth = 1.8
        color.setStroke()
        path.stroke()
    }

    override func mouseDown(with event: NSEvent) { action() }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .disclosureTriangle }
    override func accessibilityLabel() -> String? { isUnfolded ? "Close folder" : "Open folder" }
    override func accessibilityPerformPress() -> Bool {
        action()
        return true
    }
}

/// The title of a column.
///
/// AppKit copies a cell byte by byte whenever it likes (to draw it, or to describe it to VoiceOver) and throws the copy away again. Such
/// a copy does not keep alive what the properties of a Swift class point to, so throwing it away frees their memory under the original.
/// That crashed the app after the theme was changed. So this cell has no properties of its own: what it shows is in `representedObject`,
/// which AppKit copies in the proper way.
private final class ColumnTitle: NSTableHeaderCell {
    private final class Look: NSObject {
        let theme: Theme
        let isRight: Bool
        /// Nil when the list is not sorted by this column.
        let isUp: Bool?

        init(theme: Theme, isRight: Bool, isUp: Bool?) {
            self.theme = theme
            self.isRight = isRight
            self.isUp = isUp
        }
    }

    func show(_ column: ListColumn, _ list: ListView) {
        stringValue = column.title
        representedObject = Look(
            theme: list.theme, isRight: column.isRight, isUp: list.sorting?.column == column.id ? list.sorting?.isUp : nil)
    }

    override func draw(withFrame frame: NSRect, in view: NSView) {
        let look = representedObject as? Look
        let (theme, isRight, isUp) = (look?.theme ?? .plain, look?.isRight ?? false, look?.isUp)
        theme.color(.background).setFill()
        frame.fill()
        theme.color(.line).setFill()
        NSRect(x: frame.minX, y: frame.maxY - 1, width: frame.width, height: 1).fill()

        let isFirst = frame.minX < 1
        let isLast = frame.maxX > view.bounds.maxX - 2
        let sign = isUp.map { $0 ? "  ▴" : "  ▾" } ?? ""
        let text = NSAttributedString(
            string: stringValue + sign, attributes: [.font: Face.font(12), .foregroundColor: theme.color(isUp == nil ? .third : .text)])
        let size = text.size()
        let x = isRight ? frame.maxX - size.width - (isLast ? 14 : 6) : frame.minX + (isFirst ? 12 : 6)
        text.draw(at: NSPoint(x: x, y: frame.midY - size.height / 2 - 0.5))
    }

    override func highlight(_ flag: Bool, withFrame frame: NSRect, in view: NSView) { draw(withFrame: frame, in: view) }
}

/// Podium's scroll mark: a thin block without a track.
final class ScrollMark: NSScroller {
    var color = NSColor.gray { didSet { if color != oldValue { needsDisplay = true } } }
    override class var isCompatibleWithOverlayScrollers: Bool { true }
    override class func scrollerWidth(for controlSize: NSControl.ControlSize, scrollerStyle: NSScroller.Style) -> CGFloat { 9 }
    override func draw(_ dirtyRect: NSRect) { drawKnob() }
    override func drawKnobSlot(in slotRect: NSRect, highlight flag: Bool) {}
    override func drawKnob() {
        let knob = rect(for: .knob)
        color.setFill()
        NSRect(x: bounds.maxX - 6, y: knob.minY + 2, width: 4, height: max(12, knob.height - 4))
            .fill()
    }
}
