import SwiftUI

struct AddPaper: View {
    @Environment(\.dismiss) private var dismiss
    @State private var input = ""
    @Binding var start: Bool
    var choose: () -> Void
    var add: (PaperLink) -> Void
    private var link: PaperLink? { try? PaperLink(input) }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 17) {
                HStack {
                    Text("Add a paper").font(.system(.title, design: .serif, weight: .medium))
                    Spacer()
                    Button { dismiss() } label: { Image(systemName: "xmark.circle.fill").font(.title2).foregroundStyle(.secondary) }
                        .buttonStyle(.plain).accessibilityLabel("Cancel")
                }
                TextField("arXiv ID or PDF link", text: $input)
                    .textFieldStyle(.plain)
                    #if os(iOS)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                    #endif
                    .padding(14).background(.quaternary, in: .rect(cornerRadius: 14))
                    .onSubmit { if let link { add(link) } }
                if link == nil && !input.isEmpty {
                    Text(ImportIssue.invalidLink.localizedDescription).font(.caption).foregroundStyle(.secondary)
                }
                Toggle("Open after saving", isOn: $start).toggleStyle(.switch)
                Button { if let link { add(link) } } label: {
                    Label("Save link", systemImage: "arrow.down.circle").frame(maxWidth: .infinity, minHeight: 34)
                }.buttonStyle(.borderedProminent).disabled(link == nil)
                Button(action: choose) {
                    Label("Choose PDF from Files", systemImage: "folder").frame(maxWidth: .infinity, minHeight: 34)
                }.buttonStyle(.bordered)
            }.padding(24)
        }
    }
}

struct PaperInfo: View {
    @EnvironmentObject var library: Library
    @Environment(\.dismiss) private var dismiss
    let paper: Paper
    @State private var deleting = false
    @State private var editing = false
    @State private var title = ""
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Kicker("\(paper.count) pages · PDF")
                    Spacer()
                    Button("Done") { dismiss() }
                }
                if editing {
                    TextField("Title", text: $title, axis: .vertical).textFieldStyle(.roundedBorder)
                    Button("Save title") {
                        library.update(paper.id) { $0.title = title.trimmingCharacters(in: .whitespacesAndNewlines) }
                        dismiss()
                    }.disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                } else {
                    Text(paper.title).font(.system(.title, design: .serif, weight: .medium)).textSelection(.enabled)
                    Text(paper.byline).foregroundStyle(.secondary)
                }
                if let summary = paper.abstract {
                    Text(summary).lineSpacing(5).textSelection(.enabled)
                }
                if let id = paper.arxiv, let url = URL(string: "https://arxiv.org/abs/" + id) {
                    Link("View on arXiv ↗", destination: url)
                }
                Divider()
                if !editing {
                    Button { title = paper.title; editing = true } label: { Label("Rename", systemImage: "pencil") }
                }
                Button {
                    library.update(paper.id) { p in
                        if p.status == .finished { p.status = .queue; p.position = Position() }
                        else { p.status = .finished }
                    }
                    dismiss()
                } label: {
                    Label(paper.status == .finished ? "Read again from the start" : "Mark as finished", systemImage: "checkmark.circle")
                }
                ShareLink(item: library.pdf(paper.id)) { Label("Share original PDF", systemImage: "square.and.arrow.up") }
                Button(role: .destructive) { deleting = true } label: { Label("Remove from Folio", systemImage: "trash") }
            }.padding(24)
        }.confirmationDialog("Remove this paper and its highlights from Folio?", isPresented: $deleting, titleVisibility: .visible) {
            Button("Remove paper", role: .destructive) { library.remove(paper.id); dismiss() }
            Button("Cancel", role: .cancel) {}
        }
    }
}
