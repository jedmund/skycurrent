import SwiftUI

struct CustomIPSheet: View {
    @Bindable var store: SkyCurrentStore

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Test Custom Akamai Edge IP")
                .font(.headline)

            Text("Enter an IPv4 Akamai edge address to benchmark its warm RTT to AWS Japan.")
                .font(.callout)
                .foregroundStyle(.secondary)

            TextField("23.214.22.228", text: $store.customIPInput)
                .textFieldStyle(.roundedBorder)
                .font(.system(.body, design: .monospaced))
                .onSubmit {
                    store.probeCustomIP()
                }

            if let err = store.customIPError {
                Text(err)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) {
                    store.showCustomIPSheet = false
                }
                .keyboardShortcut(.cancelAction)

                Button {
                    store.probeCustomIP()
                } label: {
                    if store.isProbingCustomIP {
                        ProgressView().controlSize(.small)
                    } else {
                        Text("Probe IP")
                    }
                }
                .buttonStyle(.glassProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(store.isProbingCustomIP || store.customIPInput.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 360)
    }
}
