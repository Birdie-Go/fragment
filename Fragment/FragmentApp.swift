import SwiftUI
import UIKit

@main
struct FragmentApp: App {
    var body: some Scene {
        WindowGroup { LibraryWindow() }
    }
}

private struct LibraryWindow: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var store: JournalStore?
    @State private var failure: String?

    var body: some View {
        Group {
            if let store { MainTabs(store: store).environment(store) }
            else if let failure {
                ContentUnavailableView {
                    Label("无法打开资料库", systemImage: "lock.circle")
                } description: {
                    Text(failure)
                } actions: {
                    Button("重新打开", action: load)
                }
            } else { ProgressView("正在打开资料库").task { load() } }
        }
        .tint(.fragmentAccent)
        .overlay {
            if scenePhase != .active {
                Color.fragmentPaper.ignoresSafeArea()
                    .overlay { Label("碎片", systemImage: "book.closed").font(.title2) }
                    .allowsHitTesting(false)
            }
        }
    }

    private func load() {
        do { store = try JournalStore(); ExportFiles.prune(); failure = nil }
        catch { failure = error.localizedDescription }
    }
}

enum MainTab: Hashable { case capture, browse, review }

struct MainTabs: View {
    @Environment(JournalStore.self) private var store
    @State private var tab: MainTab = .capture
    @State private var capture: JournalEntry
    @State private var browsePath: [BrowseDestination] = []
    @State private var lastSaved: UUID?
    @State private var drafts = false
    @State private var failure: String?

    init(store: JournalStore) { _capture = State(initialValue: store.capture ?? JournalEntry()) }

    var body: some View {
        TabView(selection: $tab) {
            Tab("记一条", systemImage: "square.and.pencil", value: .capture) {
                NavigationStack {
                    EntryEditor(entry: $capture, purpose: .capture) { id in
                        lastSaved = id
                        capture = JournalEntry()
                    } onDiscard: {
                        capture = JournalEntry()
                    } header: {
                        if let id = lastSaved {
                            Section {
                                Button {
                                    tab = .browse
                                    browsePath = [.entry(id)]
                                } label: {
                                    Label("已保存 · 查看这条", systemImage: "checkmark.circle")
                                }
                            }
                        }
                    }
                    .toolbar { ToolbarItem(placement: .topBarLeading) { Button("草稿", action: openDrafts) } }
                    .sheet(isPresented: $drafts) {
                        DraftsScreen { entry in capture = entry; drafts = false }
                    }
                    .errorNotice($failure)
                }
            }
            Tab("查看", systemImage: "rectangle.stack", value: .browse) {
                BrowseScreen(path: $browsePath)
            }
            Tab("回顾", systemImage: "book", value: .review) {
                NavigationStack { ReviewHome() }
            }
        }
    }

    private func openDrafts() {
        do {
            if capture.hasContent || !capture.tags.isEmpty || !capture.categoryIDs.isEmpty {
                try store.saveDraft(capture, isCapture: true)
            }
            drafts = true
        } catch { failure = error.localizedDescription }
    }
}

extension Color {
    static let fragmentAccent = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(red: 0.70, green: 0.79, blue: 0.66, alpha: 1)
            : UIColor(red: 0.21, green: 0.35, blue: 0.25, alpha: 1)
    })
    static let fragmentPaper = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(red: 0.09, green: 0.11, blue: 0.09, alpha: 1)
            : UIColor(red: 0.97, green: 0.96, blue: 0.94, alpha: 1)
    })
}

extension View {
    func fragmentBackground() -> some View {
        scrollContentBackground(.hidden).background(Color.fragmentPaper.ignoresSafeArea())
    }

    func errorNotice(_ message: Binding<String?>) -> some View {
        alert("操作未完成", isPresented: Binding(get: { message.wrappedValue != nil },
                                                  set: { if !$0 { message.wrappedValue = nil } })) {
            Button("好", role: .cancel) { message.wrappedValue = nil }
        } message: {
            Text(message.wrappedValue ?? "")
        }
    }
}
