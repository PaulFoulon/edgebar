// Under "Display not detected": the way to Corsair's update for an Edge that shows no picture but still answers over USB. After a
// write of the display chip was cut, that chip has no valid image and does not start: macOS sees no display, while the
// microcontroller still gives its version. The update repairs it (MajCorsair.plan), also from a microcontroller on V1.00.20, which
// EdgeBar cannot repair in any other way. Tried on a simulated Edge only.
import Combine
import SwiftUI

struct EcranNoir: View {
    @ObservedObject var m: Model
    private let horloge = Timer.publish(every: 20, on: .main, in: .common).autoconnect()

    /// The display chip gives no version, the microcontroller a known one, and lireVersions has finished its tries: a chip that
    /// is only slow to start answers within that time.
    private var reparable: Bool {
        guard TransportIOKit.activee, !m.lectureVersions, let v = m.versions, v.affichage == nil, v.microcontroleur != nil else { return false }
        return (try? MajCorsair.plan(affichage: nil, mcu: v.microcontroleur)) != nil
    }

    var body: some View {
        VStack(spacing: 6) {
            if TransportIOKit.activee, MilieuApp.interrompue {   // the Edge can stay black until the update is run again
                Button("Resume the Corsair firmware update…") { MajCorsairWindow.reprendre(edge: m) }.controlSize(.small)
            } else if reparable {
                Text("The Edge answers over USB, but its display chip does not. If its screen stays black, unplug it for 10 seconds and plug it back in. "
                     + "Still black: Corsair's firmware update can repair it. You need Corsair's updater.")
                    .font(.system(size: 11)).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                Button("Repair with Corsair's firmware…") { MajCorsairWindow.reprendre(edge: m) }.controlSize(.small)
            }
        }
        .padding(.top, 6)
        .frame(maxWidth: 380)
        .onAppear {
            // the versions kept are those from before the Edge went away
            guard !MisesAJour.puceOccupee else { return }
            m.versions = nil
            m.lireVersions()
        }
        .onReceive(horloge) { _ in
            if m.versions?.microcontroleur == nil, !MisesAJour.puceOccupee { m.lireVersions() }
        }
    }
}
