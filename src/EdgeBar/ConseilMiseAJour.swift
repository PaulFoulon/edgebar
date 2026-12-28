// Warning shown before each write to the display chip of an Edge whose microcontroller is on V1.00.20 (VoieEcriture.cableSeul),
// with the advice to install Corsair's update first and a button that opens the Firmware page on that chip.
// Advice only: the write stays possible.
import SwiftUI

struct ConseilMiseAJour: View {
    var taille: CGFloat = 11
    /// Called before the page opens (a sheet closes itself).
    var avant: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(LocalizedStringKey(VoieEcriture.avertissement), systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text(LocalizedStringKey(VoieEcriture.conseil))
            Button("Open the Firmware page") {
                avant()
                FirmwareModel.shared.ouvrir(.microcontroleur)
            }
            .controlSize(.small)
        }
        .font(.system(size: taille))
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
