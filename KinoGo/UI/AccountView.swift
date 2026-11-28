import SwiftUI

struct AccountRoute: Hashable {}

struct AccountView: View {
    @ObservedObject private var account = Account.shared
    @State private var email = ""
    @State private var password = ""
    @State private var busy = false
    @State private var confirmSignOut = false

    var body: some View {
        List {
            if let session = account.session {
                Section {
                    HStack(spacing: 14) {
                        Image(systemName: "person.crop.circle.fill").font(.system(size: 44)).foregroundStyle(Theme.accent)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(session.email).font(.headline)
                            Text(syncLine).font(.caption).foregroundStyle(Theme.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }
                .listRowBackground(Theme.card)

                Section {
                    Button {
                        Task { await account.syncNow() }
                    } label: {
                        HStack {
                            Label("Синхронизировать сейчас", systemImage: "arrow.triangle.2.circlepath")
                            Spacer()
                            if account.syncing { ProgressView() }
                        }
                    }
                    .disabled(account.syncing)
                    if let summary = account.cloudSummary {
                        Text(summary).font(.footnote).foregroundStyle(.green)
                    }
                    Text("История, места остановки, отметки серий и вкладка «Моё» сохраняются в аккаунте сами. Войди с этой почтой на другом телефоне, и всё подтянется.")
                        .font(.footnote).foregroundStyle(Theme.secondary)
                }
                .listRowBackground(Theme.card)

                Section {
                    Button("Выйти из аккаунта", role: .destructive) { confirmSignOut = true }
                }
                .listRowBackground(Theme.card)
            } else {
                Section {
                    TextField("Почта", text: $email)
                        .textContentType(.username)
                        .keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("Пароль, минимум 6 символов", text: $password)
                        .textContentType(.password)
                } header: {
                    Text("Аккаунт KinoGo")
                } footer: {
                    Text("С аккаунтом история просмотров, места остановки и «Моё» не потеряются и будут одинаковыми на всех устройствах.")
                }
                .listRowBackground(Theme.card)

                Section {
                    Button { run { await account.signIn(email: trimmedEmail, password: password) } } label: {
                        HStack {
                            Text("Войти").font(.headline)
                            Spacer()
                            if busy { ProgressView() }
                        }
                    }
                    Button("Создать аккаунт") { run { await account.signUp(email: trimmedEmail, password: password) } }
                }
                .disabled(busy || !trimmedEmail.contains("@") || password.count < 6)
                .listRowBackground(Theme.card)
            }

            if let info = account.info {
                Section { Text(info).foregroundStyle(.green) }.listRowBackground(Theme.card)
            }
            if let error = account.error {
                Section { Text(error).foregroundStyle(.red) }.listRowBackground(Theme.card)
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.bg)
        .navigationTitle("Аккаунт")
        .confirmationDialog("Выйти из аккаунта? Данные на этом телефоне останутся.", isPresented: $confirmSignOut,
                            titleVisibility: .visible) {
            Button("Выйти", role: .destructive) { account.signOut() }
        }
    }

    private var trimmedEmail: String { email.trimmingCharacters(in: .whitespaces).lowercased() }

    private var syncLine: String {
        if account.syncing { return "Синхронизация…" }
        guard let d = account.lastSync else { return "Ещё не синхронизировано" }
        return "Синхронизировано " + d.formatted(.relative(presentation: .named))
    }

    private func run(_ action: @escaping () async -> Bool) {
        busy = true
        Task {
            if await action() { password = "" }
            busy = false
        }
    }
}
