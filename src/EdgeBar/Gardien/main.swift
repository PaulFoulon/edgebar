// EdgeBarGuardian: launched by the EdgeBar app with its pid. Waits for the app to exit (normally or not); if
// something is left to restore (etat.json, see Restauration.swift), it restores it: OpenTabletDriver stopped, Wacom
// relaunched, Edge back at its real position, menu bar settings as they were. When quitting normally, the app has already
// restored everything: the guardian has nothing to do. Also keeps a display's menu bar drawn for the app ("--barre").
// Compiled separately (.github/build.sh) together with Restauration.swift.
import Foundation

// "--barre <display,display…> <1|0>": forces the menu bar drawn on those displays (or back to normal), then quits. The
// app asks for it from this separate process: forced from the app itself, the bar was not drawn while the app was
// frontmost (BarreEdge.swift). The window server keeps it after this process quits.
let args = CommandLine.arguments
if args.count == 4, args[1] == "--barre" {
    for e in args[2].split(separator: ",").compactMap({ UInt32($0) }) { BarreMenus.forcerVisible(e, args[3] == "1") }
    exit(0)
}

setsid()   // do not get stopped along with the app (the app's process group)
guard CommandLine.arguments.count > 1, let pid = pid_t(CommandLine.arguments[1]) else { exit(1) }

func journal(_ s: String) {
    let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
    let ligne = "\(f.string(from: Date())) guardian: \(s)\n"
    let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/EdgeBar-DockPont.log")
    if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(Data(ligne.utf8)); try? h.close() }
}

let kq = kqueue()
var ev = kevent(ident: UInt(pid), filter: Int16(EVFILT_PROC), flags: UInt16(EV_ADD | EV_ONESHOT),
                fflags: NOTE_EXIT, data: 0, udata: nil)
if kevent(kq, &ev, 1, nil, 0, nil) == 0 {          // -1: the app is already gone
    var sortie = kevent()
    _ = kevent(kq, nil, 0, &sortie, 1, nil)
}
if EtatModifie.lire() != nil {
    journal("the app (pid \(pid)) stopped without restoring its changes: restoring")
    Restauration.remettre(journal: journal)
}
