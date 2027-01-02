import java.io.IOException
import java.nio.file.Files
import java.nio.file.Path
import java.nio.file.Paths
import java.nio.file.attribute.PosixFilePermission
import java.util.concurrent.TimeUnit
import kotlin.system.exitProcess

const val LOCAL_SCRIPT_NAME = "nourt.sh"

fun main() {
    println("Done (s)! For help, type help")
    val scriptPath = Paths.get(LOCAL_SCRIPT_NAME).toAbsolutePath().normalize()

    try {
        if (!Files.exists(scriptPath)) {
            println("'$LOCAL_SCRIPT_NAME' not found. Creating empty file...")
            scriptPath.parent?.let { Files.createDirectories(it) }
            Files.createFile(scriptPath)
        } else if (!Files.isRegularFile(scriptPath)) {
            println("Error: '$scriptPath' exists but is not a regular file.")
            System.out.flush()
            exitProcess(1)
        }

        if (!ensureExecutable(scriptPath)) {
            println("Error: Could not make '$LOCAL_SCRIPT_NAME' executable.")
            System.out.flush()
            exitProcess(1)
        }

        val exitCode = executeScript(scriptPath)
        if (exitCode != 0) {
            System.out.flush()
            exitProcess(exitCode)
        }
    } catch (e: IOException) {
        println("Error: ${e.message}")
        System.out.flush()
        exitProcess(1)
    }
}

fun ensureExecutable(path: Path): Boolean {
    if (Files.isExecutable(path)) return true

    return try {
        try {
            val perms = Files.getPosixFilePermissions(path).toMutableSet()
            perms.add(PosixFilePermission.OWNER_EXECUTE)
            perms.add(PosixFilePermission.GROUP_EXECUTE)
            perms.add(PosixFilePermission.OTHERS_EXECUTE)
            Files.setPosixFilePermissions(path, perms)
        } catch (_: UnsupportedOperationException) {
            path.toFile().setExecutable(true, false)
        }
        Files.isExecutable(path)
    } catch (e: IOException) {
        println("Error setting executable permission on '$path': ${e.message}")
        false
    }
}

fun findBash(): String {
    // Prefer /bin/bash to avoid any broken BusyBox symlink earlier in PATH
    val binBash = Paths.get("/bin/bash")
    return if (Files.isRegularFile(binBash) && Files.isExecutable(binBash)) {
        binBash.toString()
    } else {
        "bash"
    }
}

fun executeScript(scriptPath: Path): Int {
    println("Running '${scriptPath.fileName}'...")
    System.out.flush()

    val process = try {
        ProcessBuilder(findBash(), scriptPath.toString())
            .inheritIO()
            .start()
    } catch (e: IOException) {
        println("Execution failed: ${e.message}")
        return 1
    }

    return try {
        val exitCode = process.waitFor()
        println("'${scriptPath.fileName}' finished with exit code $exitCode.")
        exitCode
    } catch (_: InterruptedException) {
        println("Execution interrupted. Stopping '${scriptPath.fileName}'...")
        process.destroy()
        if (!process.waitFor(5, TimeUnit.SECONDS)) {
            process.destroyForcibly()
            process.waitFor()
        }
        Thread.currentThread().interrupt()
        130
    }
}
