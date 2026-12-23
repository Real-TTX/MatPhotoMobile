import MatKit
import SwiftUI

/// The bar above the tab bar of every page (and in the viewer): where the photos went, with "Undo"; how far it is while it runs; what is left and "Try again". A
/// tap on the text opens the album.
struct MoveBar: View {
    let library: PhotoLibrary
    /// Called with the album somebody wants to see, before the page Albums opens it (the viewer closes).
    var leaves: () -> Void = {}

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    var body: some View {
        // (asked once: what is left is counted among thousands of photos)
        let note = library.moveNote
        ZStack(alignment: .bottom) {
            if let note {
                bar(note)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.25), value: note?.id)
        .animation(.easeInOut(duration: 0.25), value: note == nil)
    }

    private func bar(_ note: MoveNote) -> some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            HStack(spacing: 10) {
                if note.isRunning {
                    ProgressView()
                } else if note.isProblem {
                    Image(systemName: "exclamationmark.triangle")
                        .foregroundStyle(MatTheme.errorText)
                        .accessibilityHidden(true)
                }

                Button {
                    guard let album = note.album else { return }
                    leaves()
                    library.moves.opening = album
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(note.text)
                            .font(.subheadline.weight(.medium))
                            .monospacedDigit()
                        if let detail = note.detail {
                            Text(detail)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(note.album == nil ? .isStaticText : [])
                .accessibilityRemoveTraits(note.album == nil ? .isButton : [])
                .accessibilityHint(note.album == nil ? Text(verbatim: "") : Text("Opens the album"))
                .accessibilityIdentifier("moveText")
            }

            HStack(spacing: 4) {
                switch note.button {
                case .undo:
                    button("Undo", "undoMove") { library.undo(note.id) }
                case .tryAgain:
                    button("Try again", "retryMove") { library.tryAgain(note.id) }
                case nil:
                    EmptyView()
                }

                if note.isProblem || (voiceOver && !note.isRunning) {
                    Button {
                        library.moves.dismiss(note.id)
                    } label: {
                        Image(systemName: "xmark")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 36, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Close")
                    .accessibilityIdentifier("closeMove")
                }
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .padding(.vertical, 2)
        .background(alignment: .bottomLeading) {
            if let progress = note.progress {
                GeometryReader { proxy in
                    Rectangle()
                        .fill(MatTheme.orchidText)
                        .frame(width: proxy.size.width * progress, height: 3)
                        .frame(maxHeight: .infinity, alignment: .bottom)
                }
                .accessibilityHidden(true)
            }
        }
        .background(.regularMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.separator, lineWidth: 0.5))
        .shadow(color: .black.opacity(0.18), radius: 8, y: 2)
        .frame(maxWidth: 560)
        .padding(.horizontal, 12)
        .padding(.bottom, library.moves.choosing || library.moves.hasBottomBar ? 64 : 8)
        // (away with a finger, as any such bar)
        .gesture(DragGesture(minimumDistance: 12).onEnded { drag in
            if drag.translation.height > 16 && !note.isRunning { library.moves.dismiss(note.id) }
        })
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("moveBar")
    }

    private func button(_ title: LocalizedStringKey, _ id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(MatTheme.orchidText)
                .padding(.horizontal, 8)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityIdentifier(id)
    }
}

extension View {
    /// The bar over the bottom of a page of the app, above its tab bar.
    @ViewBuilder
    func moveBar(_ library: PhotoLibrary?) -> some View {
        if let library {
            overlay(alignment: .bottom) { MoveBar(library: library) }
        } else {
            self
        }
    }
}
