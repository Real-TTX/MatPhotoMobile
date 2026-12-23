import SwiftUI

extension View {
    /// 44 points to hit in a row that stays as high as it was: what is above and below its content belongs to the button too.
    func touchArea() -> some View {
        // (a little narrower on the narrowest iPhone, before the word beside them breaks)
        frame(minWidth: 34, maxWidth: 44, minHeight: 44, maxHeight: 44)
            .contentShape(Rectangle())
            .padding(.vertical, -10)
    }
}

/// The stars, the flag and the colour label of a photo – as Lightroom, MatPhoto and MatPhoto Desktop have them (in its XMP sidecar). Read only for a Viewer of the library.
/// A tap on the star or colour set already takes it away again.
struct MarksSection: View {
    let marks: Marks
    let editable: Bool
    /// Gets the change, not the marks after it: MatPhoto may have others by now, and what is not changed here stays as it is there.
    let change: (@escaping (inout Marks) -> Void) -> Void

    private var rating: Int { marks.rating ?? 0 }
    private var label: String { marks.label ?? "none" }

    var body: some View {
        Section("Rating") {
            HStack(spacing: 0) {
                Text("Stars")
                Spacer(minLength: 8)
                ForEach(1...5, id: \.self) { star in
                    Button {
                        let chosen = rating == star ? 0 : star
                        change { $0.rating = chosen }
                    } label: {
                        Image(systemName: star <= rating ? "star.fill" : "star")
                            .foregroundStyle(star <= rating ? Color.yellow : Color.secondary)
                            .touchArea()
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(String(localized: "\(star) stars"))
                    .accessibilityAddTraits(star == rating ? .isSelected : [])
                    .accessibilityIdentifier("star\(star)")
                }
            }
            .disabled(!editable)

            Picker("Flag", selection: Binding(get: { marks.flag ?? "none" }, set: { flag in change { $0.flag = flag } })) {
                Text("None").tag("none")
                Text("Picked").tag("pick")
                Text("Rejected").tag("reject")
            }
            .pickerStyle(.segmented)
            .disabled(!editable)
            .accessibilityIdentifier("flag")

            HStack(spacing: 0) {
                Text("Colour")
                Spacer(minLength: 8)
                ForEach(Marks.labels, id: \.self) { name in
                    Button {
                        let chosen = label == name ? "none" : name
                        change { $0.label = chosen }
                    } label: {
                        Circle()
                            .fill(Self.color(name))
                            .frame(width: 24, height: 24)
                            .overlay {
                                if label == name {
                                    Image(systemName: "checkmark")
                                        .font(.caption.weight(.bold))
                                        .foregroundStyle(.white)
                                }
                            }
                            .touchArea()
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Self.name(name))
                    .accessibilityAddTraits(label == name ? .isSelected : [])
                }
            }
            .disabled(!editable)
        }
    }

    static func color(_ label: String) -> Color {
        switch label {
        case "red": .red
        case "yellow": .yellow
        case "green": .green
        case "blue": .blue
        case "purple": .purple
        default: .clear
        }
    }

    static func name(_ label: String) -> String {
        switch label {
        case "red": String(localized: "Red")
        case "yellow": String(localized: "Yellow")
        case "green": String(localized: "Green")
        case "blue": String(localized: "Blue")
        case "purple": String(localized: "Purple")
        default: String(localized: "None")
        }
    }
}

/// The faces MatPhoto found on a photo: who it is, or "who is this?" to name; "nobody" takes a face away (someone in the background).
struct FacesSection: View {
    let item: PhotoItem
    let library: PhotoLibrary

    @State private var faces: [PhotoFace] = []
    @State private var naming: PhotoFace?
    @State private var name = ""
    @State private var failure: String?

    var body: some View {
        Group {
            if !faces.isEmpty {
                Section("People") {
                    ForEach(faces) { face in
                        HStack(spacing: 12) {
                            FaceImage(faceId: face.faceId, api: library.api, size: 40)
                            if let name = face.name {
                                Text(name)
                            } else {
                                Button("Who is this?") {
                                    name = ""
                                    naming = face
                                }
                            }
                        }
                        .swipeActions {
                            if face.name == nil {
                                Button("Nobody", systemImage: "person.slash") { ignore(face) }
                            }
                        }
                    }
                }
            }
        }
        .task(id: item.id) {
            faces = (try? await library.api.faces(item.library, item.media.id)) ?? []
        }
        .alert("Who is this?", isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })) {
            TextField("Name", text: $name)
            Button("Save") {
                guard let face = naming else { return }
                naming = nil
                let clean = name.trimmingCharacters(in: .whitespaces)
                guard !clean.isEmpty else { return }
                Task {
                    do {
                        faces = try await library.api.nameFace(face.faceId, name: clean)
                    } catch {
                        failure = ErrorText.of(error)
                    }
                }
            }
            Button("Cancel", role: .cancel) { naming = nil }
        } message: {
            Text("A name another person has already puts the face there.")
        }
        .alert("That did not work", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(failure ?? "")
        }
    }

    private func ignore(_ face: PhotoFace) {
        Task {
            do {
                try await library.api.ignoreFace(face.faceId)
                faces.removeAll { $0.faceId == face.faceId }
            } catch {
                failure = ErrorText.of(error)
            }
        }
    }
}
