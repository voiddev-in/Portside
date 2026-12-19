import AppKit
import SwiftUI

struct ServiceEditor: View {
    let service: Service
    let isNew: Bool
    let projects: [String]
    let onSave: (Service) throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var draft: Service
    @State private var port: String
    @State private var errorMessage: String?
    @FocusState private var focus: Field?

    private enum Field { case name, command, port }
    private let accent = Color(red: 0, green: 0.52, blue: 0.50)

    init(service: Service, isNew: Bool, projects: [String], onSave: @escaping (Service) throws -> Void) {
        self.service = service
        self.isNew = isNew
        self.projects = projects
        self.onSave = onSave
        _draft = State(initialValue: service)
        _port = State(initialValue: service.port > 0 ? String(service.port) : "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 13) {
                Image(systemName: "server.rack")
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(accent)
                    .frame(width: 44, height: 44)
                    .background(accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(isNew ? "Add service" : "Edit service")
                        .font(.title2.bold())
                    Text("The command runs when you start the service.")
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.bottom, 23)

            VStack(alignment: .leading, spacing: 20) {
                HStack(spacing: 14) {
                    field("Service name") {
                        TextField("Service name", text: $draft.name, prompt: Text("Frontend"))
                            .focused($focus, equals: .name)
                    }
                    field("Project") {
                        HStack(spacing: 5) {
                            TextField("Project", text: $draft.project, prompt: Text("Dashboard"))
                            if !projects.isEmpty {
                                Menu {
                                    ForEach(projects, id: \.self) { name in
                                        Button(name) { draft.project = name }
                                    }
                                } label: { Image(systemName: "folder") }
                                .fixedSize().help("Choose an existing project")
                            }
                        }
                    }
                }
                field("Working folder") {
                    HStack(spacing: 9) {
                        TextField("Working folder", text: $draft.folder, prompt: Text("~/Developer/dashboard"))
                        Button("Choose…", action: chooseFolder)
                            .fixedSize()
                            .help("Choose the folder to run the command in")
                    }
                }
                field("Start command") {
                    TextField("Start command", text: $draft.command,
                              prompt: Text("npm run dev -- --port 5173"), axis: .vertical)
                        .font(.system(.body, design: .monospaced))
                        .lineLimit(2...3)
                        .focused($focus, equals: .command)
                    Text("Use a trusted foreground command. Keep secrets out of this field.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(alignment: .bottom, spacing: 14) {
                    field("TCP port") {
                        TextField("TCP port", text: $port, prompt: Text("5173"))
                            .monospacedDigit()
                            .focused($focus, equals: .port)
                    }
                    .frame(width: 108)
                    Text("Enter the port your command listens on. Portside checks this port to see if the service is running.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.bottom, 2)
                }
            }
            .labelsHidden()
            .textFieldStyle(.roundedBorder)
            .autocorrectionDisabled()
            .controlSize(.large)
            .padding(.bottom, 14)

            Group {
                if let errorMessage {
                    Label(errorMessage, systemImage: "exclamationmark.circle.fill")
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Color.clear.frame(height: 16)
                }
            }
            .padding(.bottom, 14)

            Divider()
            HStack(spacing: 10) {
                Button("Permission guide") { GuidePanel.shared.show(.folders) }
                    .buttonStyle(.link)
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(isNew ? "Add service" : "Save changes", action: save)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .tint(accent)
            }
            .controlSize(.large)
            .padding(.top, 18)
        }
        .padding(24)
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { focus = isNew && !service.name.isEmpty && service.command.isEmpty ? .command : .name }
        .onChange(of: draft) { errorMessage = nil }
        .onChange(of: port) { errorMessage = nil }
    }

    private func field<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.body.weight(.medium))
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        let path = (draft.folder as NSString).expandingTildeInPath
        if path.hasPrefix("/") {
            panel.directoryURL = URL(fileURLWithPath: path, isDirectory: true)
        }
        guard let window = NSApp.keyWindow else { return }
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url else { return }
            draft.folder = (url.path as NSString).abbreviatingWithTildeInPath
        }
    }

    private func save() {
        let number = port.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value = Int(number), (1...65535).contains(value) else {
            errorMessage = "Enter a TCP port between 1 and 65535."
            focus = .port
            return
        }
        var edited = draft
        edited.port = value
        do {
            try onSave(edited)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
