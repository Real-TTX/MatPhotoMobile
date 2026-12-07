import SwiftUI

/// Every photo and video of the account, day by day, newest first.
struct TimelineView: View {
    let library: PhotoLibrary
    let api: PhotoAPI
    @AppStorage("timeline.columns") private var columns = 4
    @State private var opened: PhotoItem?

    var body: some View {
        NavigationStack {
            Group {
                if library.index.items.isEmpty {
                    empty
                } else {
                    PhotoGrid(sections: library.index.sections, columns: columns, api: api) { opened = $0 }
                }
            }
            .navigationTitle("Photos")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if library.isSyncing {
                        ProgressView()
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
            .fullScreenCover(item: $opened) { item in
                ViewerView(items: library.index.items, start: item, api: api)
            }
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

/// A grid of square tiles in sections of days with a sticky date.
struct PhotoGrid: View {
    let sections: [DaySection]
    let columns: Int
    let api: PhotoAPI
    let open: (PhotoItem) -> Void

    var body: some View {
        ScrollView {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: columns), spacing: 2, pinnedViews: [.sectionHeaders]) {
                ForEach(sections) { section in
                    Section {
                        ForEach(section.items) { item in
                            ThumbnailTile(item: item, api: api)
                                .onTapGesture { open(item) }
                                .accessibilityIdentifier("tile")
                        }
                    } header: {
                        DayHeader(section: section)
                    }
                }
            }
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
