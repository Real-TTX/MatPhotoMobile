import MatKit
import SwiftUI

/// Every photo and video of the account (or of the library chosen), day by day, newest first.
struct TimelineView: View {
    let library: PhotoLibrary
    let api: PhotoAPI
    @Environment(AppModel.self) private var model
    @AppStorage("timeline.columns") private var columns = 4
    @State private var search = ""
    @State private var filter = PhotoFilter()
    /// (its own buttons are away while photos are chosen)
    private var choosing: Bool { library.moves.choosing }

    var body: some View {
        NavigationStack {
            Group {
                if library.index.sections.isEmpty {
                    // the timeline leaves the rejected photos out
                    if library.index.items.isEmpty {
                        empty
                    } else {
                        ContentUnavailableView("No photos", systemImage: "photo.on.rectangle",
                                               description: Text("Every photo here is rejected. They wait under Albums › Rejected."))
                    }
                } else if filter.isEmpty && AlbumChoices.words(search).isEmpty {
                    PhotoBrowser(library: library, api: api, sections: library.index.sections)
                } else {
                    PhotoSearchView(library: library, api: api, text: search, filter: filter)
                }
            }
            .photoSearch($search)
            .waitingLine()
            .libraryBanner(library)
            .navigationTitle(library.filterName ?? String(localized: "Photos"))
            .pageBar(Color(.systemBackground), title: choosing ? .inline : .automatic)
            .toolbar {
                // only when there is something to show: an empty item still draws its round button
                if !choosing && (LibrarySwitcher.useful(library, model) || library.isSyncing) {
                    ToolbarItem(placement: .topBarLeading) {
                        HStack {
                            LibrarySwitcher(library: library)
                            if library.isSyncing {
                                ProgressView()
                            }
                        }
                    }
                }
                if !choosing {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            Section("Show") {
                                // (only from a MatPhoto that has favorites in its API)
                                if library.hasFavorites {
                                    Toggle("Favorites", systemImage: "heart", isOn: $filter.favorites)
                                }
                                Toggle("Videos", systemImage: "video", isOn: $filter.videos)
                                Toggle("★★★ or more", systemImage: "star", isOn: $filter.stars)
                            }
                            Picker("Size", selection: $columns) {
                                Text("Large").tag(3)
                                Text("Medium").tag(4)
                                Text("Small").tag(6)
                            }
                        } label: {
                            Image(systemName: filter.isEmpty ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                        }
                        .accessibilityLabel("Filter")
                        .accessibilityValue(filter.isEmpty ? Text(verbatim: "") : Text("On"))
                        .accessibilityIdentifier("photoFilter")
                    }
                }
            }
            .refreshable { await library.sync() }
        }
    }

    private var empty: some View {
        NothingToShow(library: library) {
            ContentUnavailableView("No photos yet", systemImage: "photo.on.rectangle",
                                   description: Text("The libraries of MatPhoto you may see are empty."))
        }
    }
}

/// The round mark of a day while photos are chosen: all of its photos are, or a tap chooses them.
struct DayMark {
    let on: Bool
    let tap: () -> Void

    init(on: Bool, tap: @escaping () -> Void) {
        self.on = on
        self.tap = tap
    }
}

struct DayHeader: View {
    let section: DaySection
    var mark: DayMark?

    var body: some View {
        HStack(spacing: 0) {
            if let mark {
                // (as wide as its words: with the ground of the line it reached below the sidebar)
                Button(action: mark.tap) { title(mark) }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(verbatim: Self.title(of: section)))
                    .accessibilityHint(Text("Select this day"))
                    .accessibilityAddTraits(mark.on ? .isSelected : [])
                    .accessibilityIdentifier("dayMark")
            } else {
                title(nil)
            }
            Spacer(minLength: 0)
        }
        .background(.bar)
    }

    private func title(_ mark: DayMark?) -> some View {
        HStack(spacing: 8) {
            if let mark {
                Image(systemName: mark.on ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(mark.on ? AnyShapeStyle(MatTheme.orchidText) : AnyShapeStyle(.secondary))
            }
            Text(Self.title(of: section))
                .font(.subheadline.weight(.semibold))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .contentShape(Rectangle())
    }

    /// "Today", "Yesterday", "Thu 24 December", with the year when it is another one. Today is the day it is here; which day the photos are of has no zone.
    static func title(of section: DaySection, now: Date = Date()) -> String {
        guard let date = section.date else {
            return section.id
        }

        let today = WidgetDays.day(now)
        if section.id == today {
            return String(localized: "Today")
        }

        if let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: now), section.id == WidgetDays.day(yesterday) {
            return String(localized: "Yesterday")
        }

        let style = CameraTime.style().weekday(.abbreviated).day().month(.wide)
        return date.formatted(section.id.prefix(4) == today.prefix(4) ? style : style.year())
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
                    Picker("Server", selection: Binding(get: { model.current?.id ?? "" }, set: { id in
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
