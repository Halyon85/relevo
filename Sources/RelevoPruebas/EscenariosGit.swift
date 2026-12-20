import Foundation
@testable import RelevoNucleo

/// git de verdad para las pruebas (en la app lo hace `Git.contiene`). Sin la configuración de esta Mac.
enum GitDePrueba {
    static let ruta = ["/opt/homebrew/bin/git", "/usr/local/bin/git", "/Library/Developer/CommandLineTools/usr/bin/git", "/usr/bin/git"]
        .first { FileManager.default.isExecutableFile(atPath: $0) }!

    @discardableResult
    static func git(_ carpeta: String, _ args: [String]) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: ruta)
        p.arguments = ["-C", carpeta, "-c", "user.name=Prueba", "-c", "user.email=prueba@relevo.test", "-c", "gc.auto=0"] + args
        p.environment = ["PATH": "/usr/bin:/bin", "HOME": "/var/empty", "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null"]
        let salida = Pipe()
        p.standardOutput = salida; p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let datos = salida.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return p.terminationStatus == 0 ? String(decoding: datos, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) : nil
    }

    static func contiene(_ repo: String, _ commit: String, _ en: String?) -> Bool {
        git(repo, ["rev-list", "--max-count=1", commit, "--not"] + (en.map { [$0] } ?? ["--branches", "--tags"])) == ""
    }
}

extension Banco {
    @discardableResult
    func git(_ lado: Lado, _ args: String...) -> String? { GitDePrueba.git(ruta(lado, ""), args) }

    /// Cambia un archivo y hace commit en ese disco. Devuelve el commit.
    @discardableResult
    func commit(_ lado: Lado, _ archivo: String, _ texto: String) -> String {
        escribir(lado, archivo, texto)
        git(lado, "add", "-A"); git(lado, "commit", "-m", texto)
        return git(lado, "rev-parse", "HEAD")!
    }

    /// Repo con un commit, igual en los dos discos.
    func repoEnLosDos() throws {
        git(.hub, "init", "-b", "main")
        commit(.hub, "a.txt", "uno")
        try sincronizar()
        espero(git(.portatil, "rev-parse", "main") == git(.hub, "rev-parse", "main"))
    }

    /// Los dos repos enteros: mismas ramas, mismo HEAD y sin objetos perdidos.
    func reposSanosEIguales() -> Bool {
        let refs = Lado.allCases.map { git($0, "for-each-ref", "--format=%(refname) %(objectname)") }
        let cabezas = Lado.allCases.map { git($0, "rev-parse", "HEAD") }
        let sanos = Lado.allCases.allSatisfy { git($0, "fsck", "--connectivity-only") != nil }
        return refs[0] != nil && refs[0] == refs[1] && cabezas[0] != nil && cabezas[0] == cabezas[1] && sanos
    }

    /// Pone el portátil igual que el hub sin que Relevo lo anote. Si después el hub sigue, lo que Relevo recuerda queda
    /// viejo respecto de los DOS discos: así estaba un repo real que quedó trabado el 16/12/2026.
    func atrasarPortatil() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/rsync")
        // -I: si no, rsync da por igual lo que tiene el mismo tamaño y segundo (una rama recién movida).
        p.arguments = ["-aI", ruta(.hub, ""), ruta(.portatil, "")]
        try! p.run(); p.waitUntilExit()
    }
}

extension Escenarios {
    /// Repos de verdad con las ramas cambiadas en los dos discos: cuándo se destraban solos y cuándo no se tocan.
    static let deGit: [(String, () throws -> Void)] = [
        ("Git: el portátil solo está atrasado y se pone al día", { try Escenarios().gitPortatilAtrasado() }),
        ("Git: el atrasado es el disco de casa", { try Escenarios().gitHubAtrasado() }),
        ("Git: commits propios en los dos discos, no se toca", { try Escenarios().gitCommitsPropiosEnLosDos() }),
        ("Git: cada disco avanzó una rama distinta, no se toca", { try Escenarios().gitCadaUnoSuRama() }),
        ("Git: sin respuesta de git, no se toca", { try Escenarios().gitSinRespuesta() }),
        ("Git: ramas empaquetadas en un disco y atrasadas en el otro", { try Escenarios().gitEmpaquetadas() }),
        ("Git: empaquetadas en los dos, sin perder una rama suelta", { try Escenarios().gitEmpaquetadasEnLosDos() }),
        ("Git: una referencia temporal borrada no traba el repo", { try Escenarios().gitReferenciaTemporal() }),
        ("Git: una rama con commits propios no se pierde aunque el otro la borre", { try Escenarios().gitRamaBorradaConCommits() }),
        ("Git: ramas que no pueden convivir (x y x/y), no se toca", { try Escenarios().gitRamasIncompatibles() }),
        ("Git: cambios guardados (stash) distintos, no se toca", { try Escenarios().gitStash() }),
        ("Git: al destrabarse llegan también los objetos de antes", { try Escenarios().gitDestrabarTraeTodo() }),
        ("Git: el repo trabado queda anotado con su fecha hasta que se unen", { try Escenarios().gitTrabadoAnotado() }),
    ]

    func gitPortatilAtrasado() throws {
        let b = Banco()
        try b.repoEnLosDos()
        b.commit(.hub, "a.txt", "dos"); b.atrasarPortatil()
        for i in 3..<8 { b.commit(.hub, "b.txt", "commit \(i)") }
        let ultimo = b.git(.hub, "rev-parse", "main")
        let (a, r) = try b.sincronizar()
        espero(a.plan.resumen.reposDistintos.isEmpty && r.completo)
        espero(b.git(.portatil, "rev-parse", "main") == ultimo)
        espero(b.reposSanosEIguales())
        espero(b.git(.portatil, "status", "--porcelain") == "")
        let (a2, _) = try b.sincronizar()
        espero(a2.plan.resumen.reposDistintos.isEmpty && a2.plan.copias.allSatisfy { $0.ruta == ".git/index" })
        // Y de ahí en más vuelve a andar como siempre.
        b.commit(.hub, "a.txt", "uno más")
        try b.sincronizar()
        espero(b.reposSanosEIguales())
    }

    func gitHubAtrasado() throws {
        let b = Banco()
        try b.repoEnLosDos()
        b.commit(.hub, "a.txt", "dos"); b.atrasarPortatil()
        let ultimo = b.commit(.portatil, "p.txt", "hecho afuera")
        let (a, _) = try b.sincronizar()
        espero(a.plan.resumen.reposDistintos.isEmpty)
        espero(b.git(.hub, "rev-parse", "main") == ultimo && b.reposSanosEIguales())
        espero(b.leer(.hub, "p.txt") == "hecho afuera")
    }

    func gitCommitsPropiosEnLosDos() throws {
        let b = Banco()
        try b.repoEnLosDos()
        let h = b.commit(.hub, "h.txt", "en casa"), p = b.commit(.portatil, "p.txt", "afuera")
        for _ in 0..<2 {
            let (a, _) = try b.sincronizar()
            espero(a.plan.resumen.reposDistintos == [""])
            espero(b.git(.hub, "rev-parse", "main") == h && b.git(.portatil, "rev-parse", "main") == p)
        }
        espero(b.leer(.portatil, "h.txt") == "en casa" && b.leer(.hub, "p.txt") == "afuera")
    }

    /// En main el portátil está atrasado, pero además tiene commits propios en otra rama: no gana siempre el mismo lado.
    func gitCadaUnoSuRama() throws {
        let b = Banco()
        try b.repoEnLosDos()
        b.git(.hub, "branch", "otra")
        b.commit(.hub, "a.txt", "dos"); b.atrasarPortatil()
        let h = b.commit(.hub, "a.txt", "tres")
        b.git(.portatil, "checkout", "otra")
        let p = b.commit(.portatil, "p.txt", "en otra")
        let (a, _) = try b.sincronizar()
        espero(a.plan.resumen.reposDistintos == [""])
        espero(b.git(.hub, "rev-parse", "main") == h && b.git(.portatil, "rev-parse", "otra") == p)
        espero(b.git(.hub, "rev-parse", "otra") != p)
    }

    func gitSinRespuesta() throws {
        let b = Banco()
        try b.repoEnLosDos()
        b.commit(.hub, "a.txt", "dos"); b.atrasarPortatil()
        let viejo = b.git(.portatil, "rev-parse", "main")
        b.commit(.hub, "a.txt", "tres")
        let s = b.sinc
        s.contieneCommit = nil
        let a = try s.analizar(b.carpeta)
        espero(a.plan.resumen.reposDistintos == [""])
        _ = s.ejecutar(a)
        espero(b.git(.portatil, "rev-parse", "main") == viejo)
    }

    func gitEmpaquetadas() throws {
        let b = Banco()
        try b.repoEnLosDos()
        b.commit(.hub, "a.txt", "dos"); b.atrasarPortatil()
        let ultimo = b.commit(.hub, "a.txt", "tres")
        b.git(.hub, "gc", "--quiet")   // main pasa a packed-refs y su archivo suelto desaparece
        espero(!b.existe(.hub, ".git/refs/heads/main"))
        let (a, _) = try b.sincronizar()
        espero(a.plan.resumen.reposDistintos.isEmpty)
        espero(b.git(.portatil, "rev-parse", "main") == ultimo && b.reposSanosEIguales())
    }

    /// El portátil empaquetó sus ramas (y borró los archivos sueltos) y el hub también, con una rama suelta que el
    /// portátil solo tiene empaquetada: si su borrado se llevara al hub, la rama desaparecería de los dos.
    func gitEmpaquetadasEnLosDos() throws {
        let b = Banco()
        try b.repoEnLosDos()
        b.git(.hub, "branch", "aparte")
        try b.sincronizar()
        b.commit(.hub, "a.txt", "dos"); b.atrasarPortatil()
        b.git(.portatil, "pack-refs", "--all")
        b.git(.hub, "tag", "v1"); b.git(.hub, "pack-refs")   // solo etiquetas: "aparte" sigue suelta
        let ultimo = b.commit(.hub, "a.txt", "tres"), aparte = b.git(.hub, "rev-parse", "aparte")
        espero(b.existe(.hub, ".git/refs/heads/aparte") && !b.existe(.portatil, ".git/refs/heads/aparte"))
        let (a, _) = try b.sincronizar()
        espero(a.plan.resumen.reposDistintos.isEmpty)
        espero(aparte != nil && b.git(.hub, "rev-parse", "aparte") == aparte && b.git(.portatil, "rev-parse", "aparte") == aparte)
        espero(b.git(.portatil, "rev-parse", "main") == ultimo && b.reposSanosEIguales())
    }

    /// Las que crean y borran solas las herramientas (Codex: refs/codex/…) no son ramas tuyas.
    func gitReferenciaTemporal() throws {
        let b = Banco()
        try b.repoEnLosDos()
        let temporal = "refs/codex/turn-diffs/checkpoints/x"
        b.git(.hub, "update-ref", temporal, "HEAD")
        try b.sincronizar()
        b.escribir(.portatil, "suelto.txt", "x"); b.git(.portatil, "add", "-A")
        let arbol = b.git(.portatil, "write-tree")!
        let punto = b.git(.portatil, "commit-tree", arbol, "-m", "punto")!
        b.git(.portatil, "update-ref", temporal, punto)
        b.git(.hub, "update-ref", "-d", temporal)
        let ultimo = b.commit(.hub, "a.txt", "dos")
        let (a, _) = try b.sincronizar()
        espero(a.plan.resumen.reposDistintos.isEmpty)
        espero(b.git(.portatil, "rev-parse", "main") == ultimo)
        // Borrada de un lado y cambiada del otro: se conserva la cambiada, en los dos.
        espero(b.git(.hub, "rev-parse", temporal) == punto && b.reposSanosEIguales())
    }

    func gitRamaBorradaConCommits() throws {
        let b = Banco()
        try b.repoEnLosDos()
        b.git(.hub, "branch", "idea")
        try b.sincronizar()
        b.git(.portatil, "checkout", "idea")
        let propio = b.commit(.portatil, "idea.txt", "solo afuera")
        b.git(.portatil, "checkout", "main")
        b.git(.hub, "branch", "-D", "idea")
        var (a, _) = try b.sincronizar()
        // En casa solo la borraste: la de afuera, con su commit, vuelve a los dos.
        espero(a.plan.resumen.reposDistintos.isEmpty)
        espero(b.git(.hub, "rev-parse", "idea") == propio && b.reposSanosEIguales())
        // Pero si en casa además hubo commits, no gana nadie.
        b.git(.portatil, "checkout", "idea")
        let otro = b.commit(.portatil, "idea.txt", "más afuera")
        b.git(.portatil, "checkout", "main")
        b.git(.hub, "branch", "-D", "idea")
        let enCasa = b.commit(.hub, "a.txt", "en casa")
        a = try b.sincronizar().0
        espero(a.plan.resumen.reposDistintos == [""])
        espero(b.git(.portatil, "rev-parse", "idea") == otro && b.git(.hub, "rev-parse", "main") == enCasa)
    }

    func gitRamasIncompatibles() throws {
        let b = Banco()
        try b.repoEnLosDos()
        b.git(.hub, "branch", "x"); b.git(.portatil, "branch", "x/y")
        let (a, _) = try b.sincronizar()
        espero(a.plan.resumen.reposDistintos == [""])
        espero(b.git(.hub, "rev-parse", "x") != nil && b.git(.portatil, "rev-parse", "x/y") != nil)
    }

    func gitStash() throws {
        let b = Banco()
        try b.repoEnLosDos()
        for (lado, texto) in [(Lado.hub, "en casa"), (.portatil, "afuera")] {
            b.escribir(lado, "a.txt", texto)
            b.git(lado, "stash")
        }
        let guardados = Lado.allCases.map { b.git($0, "rev-parse", "refs/stash") }
        let (a, _) = try b.sincronizar()
        espero(a.plan.resumen.reposDistintos == [""])
        espero(guardados[0] != guardados[1] && Lado.allCases.map { b.git($0, "rev-parse", "refs/stash") } == guardados)
    }

    /// Mientras estuvo trabado quedaron objetos sin copiar que macOS ya no vuelve a avisar. Al destrabarse, una revisión
    /// "solo lo que cambió" no alcanza: las ramas llegarían sin sus commits. Se mira la carpeta entera.
    func gitDestrabarTraeTodo() throws {
        let b = Banco()
        try b.repoEnLosDos()
        b.commit(.hub, "a.txt", "dos"); b.atrasarPortatil()
        b.commit(.hub, "a.txt", "tres")
        let trabada = b.sinc
        trabada.contieneCommit = nil
        let a = try trabada.analizar(b.carpeta)
        espero(a.plan.resumen.reposDistintos == [""])
        _ = trabada.ejecutar(a)
        let ultimo = b.commit(.hub, "a.txt", "cuatro")
        // Solo avisan las ramas: de los objetos no hay aviso.
        let zonas = Zonas(planas: [".git"], enteras: [".git/refs"])
        let destrabada = try b.sinc.analizar(b.carpeta, zonas: zonas)
        espero(destrabada.plan.resumen.reposDistintos.isEmpty && !destrabada.porZonas)
        espero(b.sinc.ejecutar(destrabada).completo)
        espero(b.git(.portatil, "rev-parse", "main") == ultimo && b.reposSanosEIguales())
        // Lo mismo si se unieron a mano con git y no hubo nada que decidir.
        b.commit(.hub, "a.txt", "cinco")
        espero(try b.sinc.analizar(b.carpeta, zonas: zonas).porZonas)
    }

    /// Lo que muestra Inicio: aparece al trabarse, conserva la primera fecha y se va solo cuando las historias se unen.
    func gitTrabadoAnotado() throws {
        let b = Banco()
        try b.repoEnLosDos()
        espero(b.sinc.trabados(b.carpeta).isEmpty)
        b.commit(.hub, "h.txt", "en casa"); b.commit(.portatil, "p.txt", "afuera")
        try b.sincronizar()
        let primera = b.sinc.trabados(b.carpeta)
        espero(primera.map(\.ruta) == [b.carpeta])
        try b.sincronizar()
        espero(b.sinc.trabados(b.carpeta) == primera)
        // Se unen con git, trabajando en el portátil (los archivos ya estaban en los dos: hay que dejarlos como dice git).
        b.git(.portatil, "fetch", b.ruta(.hub, ""), "main")
        b.git(.portatil, "reset", "--hard"); b.git(.portatil, "clean", "-fd")
        espero(b.git(.portatil, "merge", "--no-edit", "FETCH_HEAD") != nil)
        let (a, r) = try b.sincronizar()
        espero(a.plan.resumen.reposDistintos.isEmpty && r.completo)
        espero(b.sinc.trabados(b.carpeta).isEmpty && b.reposSanosEIguales())
    }
}
