// What prevents a write to the Edge right now (mains power, closed MacBook, Corsair's program: MilieuApp.empechementEcriture),
// shown in every confirmation and checked again every 2 s. The write itself checks it too: this only says it beforehand.
import Combine
import SwiftUI

struct AvisConditions: View {
    @Binding var empechement: String?
    private let horloge = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: 0)
            if let empechement {
                Label(empechement, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11)).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .onAppear { empechement = MilieuApp.empechementEcriture }
        .onReceive(horloge) { _ in empechement = MilieuApp.empechementEcriture }
    }
}
