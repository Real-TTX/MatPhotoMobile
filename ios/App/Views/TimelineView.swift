import SwiftUI

/// Every photo and video of the account (or of the library chosen), day by day, newest first.
struct TimelineView: View {
    let library: PhotoLibrary
    let api: PhotoAPI
    @Environment(AppModel.self) private var model
    @AppStorage("timeline.columns") private var columns = 4

    var body: some View {
        NavigationStack {
            Group {
                if library.index.sections.isEmpty {
                    // the timeline leaves the rejected photos out
                    if library.index.items.isEmpty {
                        empty
                    } else {
                        ContentUnavailableView("No photos", systemImage: "photo.on.rectangle",
                                               description: Text("Every photo here is rejected. They wait under Settings › Rejected."))
                    }
                } else {
                    PhotoBrowser(library: library, api: api, sections: library.index.sections)
                }
            }
            .navigationTitle(library.filterName ?? String(localized: "Photos"))
            .toolbar {
                // only when there is something to show: an empty item still draws its round button
                if LibrarySwitcher.useful(library, model) || library.isSyncing {
                    ToolbarItem(placement: .topBarLeading) {
                        HStack {
                            LibrarySwitcher(library: library)
                            if library.isSyncing {
                                ProgressView()
                            }
                        }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Picker("Size", selection: $columns) {
                            Text("Large").tag(3)
                            Text("Medium").tag(4)
                            Text("Small").tag(6)
                        }
                    } label: {
                        Image(systemName: "square.grid.3x3")
                    }
                    .accessibilityLabel("Size")
                }
            }
            .refreshable { await library.sync() }
        }
    }

    @ViewBuilder
    private var empty: some View {
        if library.isSyncing {
            VStack(spacing: 12) {
                ProgressView()
                Text(library.loadedCount > 0 ? "Loading photos … \(library.loadedCount)" : "Loading photos …")
                    .foregroundStyle(.secondary)
            }
        } else if let error = library.error {
            ContentUnavailableView {
                Label("Not reachable", systemImage: "wifi.exclamationmark")
            } description: {
                Text(error)
            } actions: {
                Button("Try again") { Task { await library.sync() } }
            }
        } else {
            ContentUnavailableView("No photos yet", systemImage: "photo.on.rectangle",
                                   description: Text("The libraries of MatPhoto you may see are empty."))
        }
    }
}

struct DayHeader: View {
    let section: DaySection

    var body: some View {
        HStack {
            Text(title)
                .font(.subheadline.weight(.semibold))
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.bar)
    }

    private var title: String {
        guard let date = section.date else {
            return section.id
        }

        let calendar = Calendar.current
        if calendar.isDateInToday(date) {
            return String(localized: "Today")
        }

        if calendar.isDateInYesterday(date) {
            return String(localized: "Yesterday")
        }

        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: Date())
        return sameYear
            ? date.formatted(.dateTime.weekday(.abbreviated).day().month(.wide))
            : date.formatted(.dateTime.weekday(.abbreviated).day().month(.wide).year())
    }
}

/// The library the app shows: all together or one of them. Only there when the account sees more than one.
struct LibrarySwitcher: View {
    let library: PhotoLibrary
    @Environment(AppModel.self) private var model

    /// Whether there is anything to choose: two or more MatPhotos, or two or more libraries.
    static func useful(_ library: PhotoLibrary, _ model: AppModel) -> Bool {
        library.libraries.count > 1 || model.matphotos.count > 1
    }

    var body: some View {
        if Self.useful(library, model) {
            Menu {
                if model.matphotos.count > 1 {
                    Picker("MatPhoto", selection: Binding(get: { model.current?.id ?? "" }, set: { id in
                        model.show(model.matphotos.first { $0.id == id })
                    })) {
                        ForEach(model.matphotos) { connection in
                            Label(connection.name, systemImage: "photo.stack").tag(connection.id)
                        }
                    }
                }

                if library.libraries.count > 1 {
                    Picker("Library", selection: Binding(get: { library.filter }, set: { library.choose($0) })) {
                        Label("All libraries", systemImage: "books.vertical").tag(String?.none)
                        ForEach(library.libraries) { lib in
                            Text(lib.name).tag(String?.some(lib.id))
                        }
                    }
                }
            } label: {
                Image(systemName: library.filter == nil ? "books.vertical" : "books.vertical.fill")
            }
            .accessibilityLabel("Library")
            .accessibilityIdentifier("librarySwitcher")
        }
    }
}
