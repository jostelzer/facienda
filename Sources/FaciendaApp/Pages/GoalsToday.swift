import SwiftUI
import FaciendaCore

/// Today's list, beside the map in Goals. The day is written here: a line on the line at the top, Return, the next.
/// A line lands with no goal, or under the subgoal the writing line names. Every row names its subgoal on a small chip;
/// a click there chooses one, for the row or for all the rows selected with it, and a row can be dragged onto another
/// to join its subgoal. Under a row sit the tasks it holds, started from it or tied to it from the board. A row is one
/// mark and its words, with nothing counted. The mark ticks it by hand; play, the link and ✕ show under the pointer.
struct TodayList: View {
    @Bindable var goals: GoalsModel
    let workspaces: WorkspaceController
    /// The minigoal under the pointer, shared with the map: a row lights its line there, and the other way round.
    @Binding var hovered: String?
    /// Where the keys go, shared with the map's lines to write on, so only one of them is open at a time.
    var writing: FocusState<String?>.Binding
    /// The row whose words are still on their way from the map. It keeps their room and shows them once they land.
    let arriving: String?
    /// A row on its way tells where its words belong.
    let landed: (String, CGRect) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var draft = ""
    /// The subgoal the lines being written go under. It stays for the next line, so a few can be written in a row.
    @State private var target: String?
    /// The row the pointer is on here, which shows its tools.
    @State private var over: String?
    /// The row whose subgoal is being chosen, or the writing line's key.
    @State private var choosing: String?
    /// The row a task is being looked up for.
    @State private var linking: String?
    /// Rows picked out with ⌘ or ⇧, which take a subgoal together.
    @State private var selection: Set<String> = []
    /// The row a dragged one is held over.
    @State private var dropOn: String?

    static let width: CGFloat = 320
    /// The key of the line to write on.
    static let field = "today"
    /// Marks a row of this list among what can be dragged in Goals.
    static let dragMark = "facienda-today-row:"

    var body: some View {
        let sections = goals.todaySections
        VStack(spacing: 0) {
            Text("Today").font(.system(size: 22, weight: .medium, design: .serif))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 20).frame(height: 52)
            writer.padding(.horizontal, 12).padding(.bottom, 6)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if sections.isEmpty { hint }
                    ForEach(sections) { section in
                        heading(section.goal)
                        ForEach(section.rows) { row in self.row(row) }
                    }
                }
                .padding(.horizontal, 8).padding(.bottom, 16)
            }
        }
        .background(Palette.paper)
        // What changes on its own, such as work coming back, moves at the page's pace; a pick keeps the pace it set.
        .transaction(value: sections) { if $0.animation == nil { $0.animation = reduceMotion ? Motion.fade : Motion.move } }
        .onChange(of: sections.flatMap { $0.rows.map(\.id) }) { _, ids in selection.formIntersection(ids) }
        // A subgoal reached or deleted meanwhile is no place to write under.
        .onChange(of: goals.goals) { _, _ in if let target, goals.goal(target)?.reachedAt != nil || goals.goal(target) == nil { self.target = nil } }
    }

    private var hint: some View {
        Text("Write what today is for, or click a minigoal on the map.").font(.system(size: 12)).foregroundStyle(Palette.muted)
            .padding(EdgeInsets(top: 6, leading: 12, bottom: 0, trailing: 12))
            .transition(.opacity)
    }

    // MARK: Writing

    /// The line to write on. Return adds the line and stays, for the next one; several lines pasted are several rows.
    /// Tab, or its chip, chooses the subgoal they go under.
    private var writer: some View {
        HStack(spacing: 6) {
            Image(systemName: "plus").font(.system(size: 10, weight: .medium)).foregroundStyle(Palette.muted).frame(width: 18, height: 22)
            TextField("Add a line…", text: $draft).textFieldStyle(.plain).font(.system(size: 13))
                .focused(writing, equals: Self.field)
                .onSubmit(add)
                .onKeyPress(.tab) { choosing = Self.field; return .handled }
                // Pasted lines come in whole; the last one stays to be finished.
                .onChange(of: draft) { _, text in if text.contains(where: \.isNewline) { add() } }
            Button { choosing = Self.field } label: { chip(target.flatMap(goals.goal)) }
                .buttonStyle(.plain)
                .help(target == nil ? "Choose the subgoal these lines go under (Tab)" : "These lines go under this subgoal. Click to change")
                .accessibilityLabel(target.flatMap(goals.goal).map { "Writing under " + $0.text } ?? "Choose a subgoal to write under")
                .popover(isPresented: choosing(Self.field), arrowEdge: .bottom) {
                    SubgoalPicker(goals: goals, title: "Write under", current: target, none: target == nil ? nil : "No goal") { picked in
                        target = picked; choosing = nil; writing.wrappedValue = Self.field
                    }
                }
        }
        .padding(.leading, 8).padding(.trailing, 6).frame(minHeight: 34)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 17))
        .overlay(RoundedRectangle(cornerRadius: 17).strokeBorder(Palette.line, lineWidth: 1))
    }

    private func add() {
        let lines = draft.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        draft = ""; writing.wrappedValue = Self.field
        guard !lines.isEmpty else { return }
        withAnimation(reduceMotion ? Motion.fade : Motion.move) { goals.writeToday(lines, under: target) }
    }

    private func choosing(_ key: String) -> Binding<Bool> {
        Binding(get: { choosing == key }, set: { if !$0, choosing == key { choosing = nil } })
    }

    /// A subgoal's name on a small pill; with none, a dashed pill that asks for one.
    private func chip(_ subgoal: Goal?) -> some View {
        Text(subgoal?.text ?? "Goal").font(.system(size: 11)).foregroundStyle(Palette.muted).lineLimit(1).truncationMode(.tail)
            .padding(.horizontal, 8).frame(height: 18).frame(maxWidth: 150, alignment: .leading).fixedSize(horizontal: true, vertical: false)
            .background {
                if subgoal != nil { Capsule().fill(Palette.selected.opacity(0.7)) }
                else { Capsule().strokeBorder(Palette.firmLine, style: StrokeStyle(lineWidth: 1, dash: [3, 3])) }
            }
            .contentShape(Capsule())
    }

    // MARK: Rows

    /// A goal's name with its picture, small, as the note's headings were.
    private func heading(_ goal: Goal?) -> some View {
        HStack(spacing: 6) {
            if let goal {
                ZStack {
                    Palette.line
                    if let image = goals.cover(goal) { Image(nsImage: image).resizable().scaledToFill() }
                }
                .frame(width: 10, height: 10).clipShape(Circle())
            }
            Text(goal?.text ?? "No goal yet").font(.system(size: 11, weight: .semibold)).foregroundStyle(Palette.muted).lineLimit(1)
        }
        .padding(EdgeInsets(top: 14, leading: 12, bottom: 4, trailing: 12))
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
        .transition(.opacity)
    }

    /// The rows a choice made on this row is for: all the selected ones when it is among them.
    private func group(of row: GoalsModel.TodayRow) -> [GoalsModel.TodayRow] {
        selection.contains(row.id) ? selection.compactMap(goals.todayRow) : [row]
    }

    private func row(_ row: GoalsModel.TodayRow) -> some View {
        let item = row.entry?.line
        let lit = hovered == row.id || goals.aim?.lineID == row.id
        let tools = over == row.id || goals.aim?.lineID == row.id || linking == row.id
        // A minigoal done by its work has nothing to tick. A line with no goal can always be ticked off.
        let worked = row.entry != nil && row.isDone && !row.isTicked
        return VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .top, spacing: 6) {
                Button { tick(row) } label: { TaskDot(kind: row.mark).frame(width: 22, height: 22).contentShape(Rectangle()) }
                    .buttonStyle(.plain).disabled(worked)
                    .help(worked ? "Its work is done" : row.isTicked ? "Not done after all" : "Done")
                    .accessibilityLabel(row.isTicked ? "Not done after all" : "Done")
                Text(row.text).font(.system(size: 13)).foregroundStyle(row.isDone ? Palette.muted : Palette.ink)
                    .lineLimit(3).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, minHeight: 22, alignment: .leading)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(GoalsView.roomSpace)) } action: { if arriving == row.id { landed(row.id, $0) } }
                    .opacity(arriving == row.id ? 0 : 1)
                HStack(spacing: 0) {
                    if !row.isDone { play(row) }
                    Button { linking = row.id } label: {
                        Image(systemName: "link").font(.system(size: 10, weight: .medium)).foregroundStyle(Palette.muted)
                            .frame(width: 22, height: 22).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).help("Link a task from the board").accessibilityLabel("Link a task")
                    .popover(isPresented: Binding(get: { linking == row.id }, set: { if !$0, linking == row.id { linking = nil } }), arrowEdge: .bottom) {
                        TaskLinker(goals: goals, workspaces: workspaces, held: Set(row.tasks.map(\.id))) { task in
                            linking = nil
                            withAnimation(reduceMotion ? Motion.fade : Motion.move) { goals.hold(task: task.id, under: row) }
                        }
                    }
                    Button { takeOff(row) } label: {
                        Image(systemName: "xmark").font(.system(size: 9, weight: .medium)).foregroundStyle(Palette.muted)
                            .frame(width: 22, height: 22).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).help("Take it off today").accessibilityLabel("Take it off today")
                }
                .opacity(tools ? 1 : 0).allowsHitTesting(tools)
            }
            Group {
                Button { choosing = row.id } label: { chip(row.subgoal) }
                    .buttonStyle(.plain)
                    .help(row.subgoal == nil ? "Choose its subgoal" : "Its subgoal. Click to move it")
                    .accessibilityLabel(row.subgoal.map { "Subgoal " + $0.text } ?? "Choose its subgoal")
                    .popover(isPresented: choosing(row.id), arrowEdge: .bottom) {
                        let rows = group(of: row)
                        SubgoalPicker(goals: goals, title: rows.count > 1 ? "Put \(rows.count) lines under" : "Put it under", current: rows.count > 1 ? nil : row.subgoal?.id, none: nil) { picked in
                            choosing = nil
                            if let picked { place(rows, under: picked) }
                        }
                    }
                ForEach(row.tasks) { held in
                    TodayTask(goals: goals, held: held, subgoal: row.subgoal) {
                        withAnimation(reduceMotion ? Motion.fade : Motion.move) { goals.letGo(task: held.id, from: row) }
                    }
                }
            }
            .padding(.leading, 28)
        }
        .padding(.leading, 10).padding(.trailing, 6).padding(.vertical, 6)
        .background {
            if dropOn == row.id { RoundedRectangle(cornerRadius: 12).fill(Palette.selected.opacity(0.7)).overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.blue.opacity(0.45), lineWidth: 1)) }
            else if selection.contains(row.id) { RoundedRectangle(cornerRadius: 12).fill(Palette.selected) }
            else if lit { RoundedRectangle(cornerRadius: 12).fill(Palette.selected.opacity(0.6)) }
        }
        .overlay(alignment: .topLeading) { if row.isNew { Circle().fill(Palette.blue).frame(width: 6, height: 6).offset(x: 2, y: 14) } }
        .contentShape(Rectangle())
        .onHover { inside in
            if inside { hovered = row.id; over = row.id } else { if hovered == row.id { hovered = nil }; if over == row.id { over = nil } }
        }
        // ⌘ or ⇧ picks rows out, to give them a subgoal together. A plain click lets them go.
        .onTapGesture {
            if NSEvent.modifierFlags.isDisjoint(with: [.command, .shift]) { selection = [] }
            else if selection.contains(row.id) { selection.remove(row.id) } else { selection.insert(row.id) }
        }
        .draggable(Self.dragMark + row.id) {
            Text(group(of: row).count > 1 ? "\(group(of: row).count) lines" : row.text).font(.system(size: 13)).foregroundStyle(Palette.ink).lineLimit(1)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(Palette.card, in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.line, lineWidth: 1))
        }
        .dropDestination(for: String.self) { payloads, _ in drop(payloads, on: row) } isTargeted: { inside in
            if inside, row.subgoal != nil { dropOn = row.id } else if dropOn == row.id { dropOn = nil }
        }
        .contextMenu {
            if let item, !row.isDone { Button("Add detail…", systemImage: "text.badge.plus") { goals.detail(item) }.disabled(goals.place(of: item) == nil) }
            Button(row.isTicked ? "Not done after all" : "Done", systemImage: row.isTicked ? "circle" : "checkmark") { tick(row) }.disabled(worked)
            Button(group(of: row).count > 1 ? "Choose a subgoal for \(group(of: row).count) lines…" : "Choose its subgoal…", systemImage: "scope") { choosing = row.id }
            Button("Link a task…", systemImage: "link") { linking = row.id }
            Button("Take off today", systemImage: "xmark") { takeOff(row) }
        }
        .transition(.opacity)
    }

    /// A row dropped on one that has a subgoal joins it there, with the rows selected along with it.
    private func drop(_ payloads: [String], on row: GoalsModel.TodayRow) -> Bool {
        dropOn = nil
        guard let subgoal = row.subgoal, let id = payloads.lazy.compactMap({ $0.hasPrefix(Self.dragMark) ? String($0.dropFirst(Self.dragMark.count)) : nil }).first,
              id != row.id, let dragged = goals.todayRow(id) else { return false }
        place(group(of: dragged), under: subgoal.id)
        return true
    }

    private func place(_ rows: [GoalsModel.TodayRow], under subgoalID: String) {
        withAnimation(reduceMotion ? Motion.fade : Motion.move) { goals.place(rows, under: subgoalID) }
        selection = []
    }

    /// Play puts the row in the bar, as on the map. One with no place yet asks where first.
    @ViewBuilder private func play(_ row: GoalsModel.TodayRow) -> some View {
        let glyph = Image(systemName: "play.fill").font(.system(size: 9)).foregroundStyle(Palette.blue).frame(width: 22, height: 22).contentShape(Rectangle())
        if goals.launching.contains(row.id) {
            ProgressView().controlSize(.small).scaleEffect(0.7).frame(width: 22, height: 22)
        } else if let item = row.entry?.line {
            if let place = goals.place(of: item) {
                Button { goals.detail(item) } label: { glyph }.buttonStyle(.plain)
                    .help("Start it in " + place.place.label).accessibilityLabel("Start it")
            } else {
                Menu { PlaceChoices(goals: goals, workspaces: workspaces, item: item) { goals.detail(item, at: $0) } } label: { glyph }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                    .help("Start it: choose where").accessibilityLabel("Start it")
            }
        } else {
            // With no goal it has no place of its own, so it asks where each time.
            Menu {
                ForEach(workspaces.ordered) { workspace in
                    Menu(workspace.name) {
                        Button("No group") { goals.detail(loose: row, at: BarPlace(workspaceID: workspace.id, workspaceName: workspace.name)) }
                        let groups = goals.groups.filter { $0.workspaceId == workspace.id }
                        if !groups.isEmpty { Divider() }
                        ForEach(groups) { group in
                            Button(group.name) { goals.detail(loose: row, at: BarPlace(workspaceID: workspace.id, workspaceName: workspace.name, groupID: group.id, groupName: group.name)) }
                        }
                    }
                }
            } label: { glyph }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .help("Start it: choose where").accessibilityLabel("Start it")
        }
    }

    private func tick(_ row: GoalsModel.TodayRow) { withAnimation(reduceMotion ? Motion.fade : Motion.move) { goals.tick(row) } }
    private func takeOff(_ row: GoalsModel.TodayRow) { withAnimation(reduceMotion ? Motion.fade : Motion.move) { goals.takeOff(row) } }
}

/// A task a row of today's list holds: its glyph and its name, small. A click turns to the board on it.
private struct TodayTask: View {
    let goals: GoalsModel
    let held: GoalsModel.HeldTask
    let subgoal: Goal?
    let letGo: () -> Void
    @State private var frame: CGRect = .zero
    @State private var hovering = false

    var body: some View {
        let task = held.task
        Button { goals.land(task, from: frame, subgoal: subgoal) } label: {
            HStack(spacing: 5) {
                TaskDot(kind: TaskDot.Kind(state: task.state) ?? .notStarted).frame(width: 16, height: 16).scaleEffect(0.8)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(WorkspaceWindow.space)) } action: { frame = $0 }
                Text(task.displayName).font(.system(size: 12)).foregroundStyle(task.state.isOpen ? Palette.ink.opacity(0.85) : Palette.muted).lineLimit(1)
                if held.isNew { Circle().fill(Palette.blue).frame(width: 6, height: 6) }
            }
            .padding(.leading, 3).padding(.trailing, 8).frame(height: 22)
            .background { if hovering { Capsule().fill(Palette.selected) } }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Show on the board").accessibilityLabel("Show on the board, " + task.displayName)
        .contextMenu { Button("Let go from this line", systemImage: "minus.circle", action: letGo) }
        .transition(.opacity)
    }
}

/// Choosing a subgoal: every open goal with its subgoals, narrowed by what is typed. Return takes the first one left.
private struct SubgoalPicker: View {
    let goals: GoalsModel
    let title: String
    let current: String?
    /// The name of the choice for no subgoal, where that can be chosen.
    let none: String?
    let choose: (String?) -> Void
    @State private var query = ""
    @State private var over: String?
    @FocusState private var focused: Bool

    private var found: [(goal: Goal, subs: [Goal])] {
        let words = query.lowercased().split(whereSeparator: \.isWhitespace)
        return goals.openGoals.compactMap { goal in
            let subs = goals.subgoals(of: goal.id).filter { sub in
                let text = (goal.text + " " + sub.text).lowercased()
                return words.allSatisfy { text.contains($0) }
            }
            return subs.isEmpty ? nil : (goal, subs)
        }
    }

    var body: some View {
        let found = found
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.muted).padding(.horizontal, 6)
            TextField("Find a subgoal", text: $query).textFieldStyle(.plain).font(.system(size: 13))
                .focused($focused)
                .onSubmit { if let first = found.first?.subs.first { choose(first.id) } }
                .padding(.horizontal, 10).frame(height: 28)
                .background(Palette.card, in: Capsule())
                .overlay(Capsule().strokeBorder(Palette.line, lineWidth: 1))
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if found.isEmpty {
                        Text(goals.openGoals.isEmpty ? "No goals yet. Add them on the map." : "No subgoal like that.")
                            .font(.system(size: 12)).foregroundStyle(Palette.muted).padding(6)
                    }
                    ForEach(found, id: \.goal.id) { entry in
                        HStack(spacing: 6) {
                            ZStack {
                                Palette.line
                                if let image = goals.cover(entry.goal) { Image(nsImage: image).resizable().scaledToFill() }
                            }
                            .frame(width: 10, height: 10).clipShape(Circle())
                            Text(entry.goal.text).font(.system(size: 11, weight: .semibold)).foregroundStyle(Palette.muted).lineLimit(1)
                        }
                        .padding(EdgeInsets(top: 8, leading: 6, bottom: 3, trailing: 6))
                        ForEach(entry.subs) { sub in option(sub.text, key: sub.id, on: sub.id == current) { choose(sub.id) } }
                    }
                    if let none, query.isEmpty {
                        Divider().padding(.vertical, 6)
                        option(none, key: "none", on: false) { choose(nil) }
                    }
                }
            }
            .frame(maxHeight: 280)
        }
        .padding(10).frame(width: 260)
        .onAppear { focused = true }
    }

    private func option(_ text: String, key: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(text).font(.system(size: 13)).foregroundStyle(Palette.ink).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                if on { Image(systemName: "checkmark").font(.system(size: 10, weight: .semibold)).foregroundStyle(Palette.muted) }
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background { if over == key { RoundedRectangle(cornerRadius: 10).fill(Palette.selected) } }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in if inside { over = key } else if over == key { over = nil } }
    }
}

/// Looking up open board work for a row to hold: the newest, or what matches the words typed. Return takes the first.
private struct TaskLinker: View {
    let goals: GoalsModel
    let workspaces: WorkspaceController
    /// What the row holds already, which is not offered again.
    let held: Set<String>
    let choose: (FaciendaTask) -> Void
    @State private var query = ""
    @State private var found: [FaciendaTask] = []
    @State private var over: String?
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Link a task").font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.muted).padding(.horizontal, 6)
            TextField("Find a task", text: $query).textFieldStyle(.plain).font(.system(size: 13))
                .focused($focused)
                .onSubmit { if let first = found.first { choose(first) } }
                .padding(.horizontal, 10).frame(height: 28)
                .background(Palette.card, in: Capsule())
                .overlay(Capsule().strokeBorder(Palette.line, lineWidth: 1))
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if found.isEmpty { Text("No open task like that.").font(.system(size: 12)).foregroundStyle(Palette.muted).padding(6) }
                    ForEach(found) { task in
                        Button { choose(task) } label: {
                            HStack(alignment: .top, spacing: 6) {
                                TaskDot(kind: TaskDot.Kind(state: task.state) ?? .notStarted).frame(width: 18, height: 18)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(task.displayName).font(.system(size: 13)).foregroundStyle(Palette.ink).lineLimit(2)
                                    Text(workspaces.workspaces.first { $0.id == task.workspaceId }?.name ?? "").font(.system(size: 11)).foregroundStyle(Palette.muted).lineLimit(1)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .padding(.horizontal, 8).padding(.vertical, 6)
                            .background { if over == task.id { RoundedRectangle(cornerRadius: 10).fill(Palette.selected) } }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .onHover { inside in if inside { over = task.id } else if over == task.id { over = nil } }
                    }
                }
            }
            .frame(maxHeight: 300)
        }
        .padding(10).frame(width: 300)
        .onAppear { focused = true; look() }
        .onChange(of: query) { _, _ in look() }
    }

    private func look() { found = goals.openWork(matching: query).filter { !held.contains($0.id) } }
}

extension GoalsModel.TodayRow {
    /// How it stands, as one glyph: done, else what its work most needs from the user, else planned.
    var mark: TaskDot.Kind {
        if isDone { return .done }
        let states = Set(tasks.map(\.task.state))
        return [TaskState.needsMe, .running, .waiting, .scheduled].first(where: states.contains).flatMap(TaskDot.Kind.init(state:)) ?? .notStarted
    }
}
