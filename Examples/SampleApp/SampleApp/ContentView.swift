import SwiftUI
import AmazoflowSDK

struct ContentView: View {
    @State private var status = "Ready"
    @State private var installationId = "pending"
    @State private var lastOpen = "none"
    @State private var openSubscription: AFSubscription?

    var body: some View {
        NavigationView {
            List {
                Section(header: Text("Identity")) {
                    Text("Installation id: \(installationId)")
                        .font(.footnote)
                    Text("Last notification open: \(lastOpen)")
                        .font(.footnote)
                }

                Section(header: Text("Calls")) {
                    Button("Identify") {
                        Amazoflow.identify("sample-user-1", traits: ["plan": "trial"])
                        status = "Identified"
                    }
                    Button("Track event") {
                        Amazoflow.track("sample_button_tapped", properties: ["source": "sample"])
                        status = "Tracked sample_button_tapped"
                    }
                    Button("Set user properties") {
                        Amazoflow.setUserProperties(["locale": "en-US", "beta": true])
                        status = "User properties set"
                    }
                    NavigationLink(destination: DetailView()) {
                        Text("Screen view")
                    }
                    Button("Flush") {
                        Task {
                            await Amazoflow.flush()
                            await MainActor.run { status = "Flushed" }
                        }
                    }
                }

                Section(header: Text("Status")) {
                    Text(status)
                }
            }
            .navigationBarTitle("AmazoFlow")
        }
        .onAppear(perform: start)
    }

    private func start() {
        installationId = Amazoflow.installationId ?? "pending"
        guard openSubscription == nil else { return }
        // Handlers run on the main queue.
        openSubscription = Amazoflow.notifications.onOpened { open in
            lastOpen = open.deepLink ?? open.nid
        }
        Task {
            // The open that launched the app, if any. Returned once.
            if let open = await Amazoflow.notifications.getInitialOpen() {
                await MainActor.run { lastOpen = open.deepLink ?? open.nid }
            }
        }
    }
}

/// Target of the "Screen view" row. The modifier records the screen when it appears.
struct DetailView: View {
    var body: some View {
        Text("Detail screen")
            .padding()
            .amazoflowScreen("sample/detail")
            .navigationBarTitle("Detail")
    }
}
