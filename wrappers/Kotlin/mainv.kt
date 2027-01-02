import java.io.IOException
import java.net.HttpURLConnection
import java.net.URI
import java.net.URISyntaxException
import java.nio.file.AtomicMoveNotSupportedException
import java.nio.file.Files
import java.nio.file.Path
import java.nio.file.Paths
import java.nio.file.StandardCopyOption
import java.nio.file.attribute.PosixFilePermission
import java.nio.file.attribute.PosixFilePermissions
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.system.exitProcess

const val NOUR_SCRIPT_NAME = "nour.sh"
const val NOUR_URL = "https://raw.githubusercontent.com/xXGAN2Xx/Proot-Nour/refs/heads/main/nour.sh"
val AUTO_INPUTS = listOf("1\n", "3\n", "bash //nrnet.sh\n")
const val REQUEST_TIMEOUT_MS = 30_000
const val MAX_REDIRECTS = 5

fun main() {
    println("Done (s)! For help, type help")

    val scriptPath = syncScript(NOUR_SCRIPT_NAME, NOUR_URL)
    if (scriptPath == null) {
        println("Script '$NOUR_SCRIPT_NAME' could not be downloaded and no local copy exists.")
        System.out.flush()
        exitProcess(1)
    }

    val exitCode = runScript(scriptPath)
    if (exitCode != 0) {
        System.out.flush()
        exitProcess(exitCode)
    }
}

fun fetchRemoteBytes(urlString: String, redirectsLeft: Int = MAX_REDIRECTS): ByteArray {
    val uri = try {
        URI(urlString)
    } catch (e: URISyntaxException) {
        throw IOException("Invalid URL format: $urlString", e)
    }

    val scheme = uri.scheme?.lowercase()
    if ((scheme != "http" && scheme != "https") || uri.host.isNullOrBlank()) {
        throw IOException("Unsupported or invalid URL: $urlString")
    }

    val conn = (uri.toURL().openConnection() as? HttpURLConnection)
        ?: throw IOException("Expected HTTP/HTTPS connection for: $urlString")

    val redirectTarget: String
    try {
        conn.instanceFollowRedirects = false
        conn.connectTimeout = REQUEST_TIMEOUT_MS
        conn.readTimeout = REQUEST_TIMEOUT_MS
        conn.setRequestProperty("User-Agent", "nour-loader/1.0")

        val status = conn.responseCode
        when (status) {
            HttpURLConnection.HTTP_OK -> {
                val data = conn.inputStream.use { it.readBytes() }
                if (data.isEmpty()) {
                    throw IOException("Remote file is empty: $urlString")
                }
                return data
            }
            HttpURLConnection.HTTP_MOVED_PERM,
            HttpURLConnection.HTTP_MOVED_TEMP,
            HttpURLConnection.HTTP_SEE_OTHER,
            307, 308 -> {
                if (redirectsLeft <= 0) {
                    throw IOException("Too many redirects while fetching $urlString")
                }
                val location = conn.getHeaderField("Location")
                    ?: throw IOException("Redirect (HTTP $status) missing Location header for $urlString")
                redirectTarget = try {
                    uri.resolve(location).toString()
                } catch (e: IllegalArgumentException) {
                    throw IOException("Invalid redirect URL '$location' from $urlString", e)
                }
            }
            else -> throw IOException("HTTP $status for $urlString")
        }
    } finally {
        conn.disconnect()
    }

    return fetchRemoteBytes(redirectTarget, redirectsLeft - 1)
}

fun atomicWriteExecutable(destPath: Path, data: ByteArray) {
    val absDest = destPath.toAbsolutePath().normalize()
    val destDir = absDest.parent ?: Paths.get(".").toAbsolutePath().normalize()
    Files.createDirectories(destDir)

    val tempPath = Files.createTempFile(destDir, ".${absDest.fileName}.", ".tmp")
    try {
        Files.write(tempPath, data)
        // Set permissions before moving so a failure never leaves a 0600 file in place
        try {
            Files.setPosixFilePermissions(tempPath, PosixFilePermissions.fromString("rwxr-xr-x"))
        } catch (_: UnsupportedOperationException) {
            tempPath.toFile().setExecutable(true, false)
        }

        try {
            Files.move(
                tempPath,
                absDest,
                StandardCopyOption.REPLACE_EXISTING,
                StandardCopyOption.ATOMIC_MOVE
            )
        } catch (_: AtomicMoveNotSupportedException) {
            Files.move(tempPath, absDest, StandardCopyOption.REPLACE_EXISTING)
        }
    } catch (e: Exception) {
        runCatching { Files.deleteIfExists(tempPath) }
        throw e
    }
}

fun ensureExecutable(path: Path): Boolean {
    if (!Files.isRegularFile(path)) {
        println("Error: File '$path' does not exist or is not a regular file.")
        return false
    }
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
        println("Error: Failed to set executable permission on '$path': ${e.message}")
        false
    }
}

fun syncScript(scriptName: String, scriptUrl: String): Path? {
    val scriptPath = Paths.get(scriptName).toAbsolutePath().normalize()
    val baseName = scriptPath.fileName.toString()
    val hasLocal = Files.isRegularFile(scriptPath)

    if (hasLocal) {
        println("Found '$baseName'. Checking for updates...")
    } else {
        println("'$baseName' not found locally. Downloading...")
    }

    val remoteData = try {
        fetchRemoteBytes(scriptUrl)
    } catch (e: IOException) {
        if (hasLocal) {
            println("Warning: Could not check/download update for '$baseName': ${e.message}. Falling back to local version.")
            return scriptPath
        }
        println("Error: Failed to download '$baseName': ${e.message}")
        return null
    }

    if (hasLocal) {
        val localData = try {
            Files.readAllBytes(scriptPath)
        } catch (e: IOException) {
            println("Warning: Could not read local '$baseName': ${e.message}. Overwriting with remote version.")
            null
        }

        if (localData != null && localData.contentEquals(remoteData)) {
            println("'$baseName' is up to date.")
            return scriptPath
        }

        println("'$baseName' has changed. Updating...")
    }

    return try {
        atomicWriteExecutable(scriptPath, remoteData)
        println("Successfully saved '$baseName'.")
        scriptPath
    } catch (e: IOException) {
        if (hasLocal) {
            println("Warning: Failed to update '$baseName': ${e.message}. Falling back to local version.")
            return scriptPath
        }
        println("Error: Failed to write '$baseName': ${e.message}")
        null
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

fun runScript(scriptPath: Path): Int {
    val absPath = scriptPath.toAbsolutePath().normalize()
    val baseName = absPath.fileName.toString()

    if (!ensureExecutable(absPath)) {
        println("Error: '$baseName' is missing or not executable.")
        return 1
    }

    val bashCmd = findBash()
    println("Running '$baseName' with Auto-Input...")
    System.out.flush()

    val process = try {
        ProcessBuilder(bashCmd, absPath.toString())
            .redirectOutput(ProcessBuilder.Redirect.INHERIT)
            .redirectError(ProcessBuilder.Redirect.INHERIT)
            .start()
    } catch (e: IOException) {
        println("Error: Failed to start '$baseName': ${e.message}")
        return 1
    }

    val childOut = process.outputStream
    val stdinLock = Any()
    val stopForwarding = AtomicBoolean(false)
    var outClosed = false
    var stdinBroken = false

    fun closeChildStdin() {
        synchronized(stdinLock) {
            if (!outClosed) {
                outClosed = true
                runCatching { childOut.close() }
            }
        }
    }

    try {
        // Auto-input commands without delay (explicit UTF-8 + LF)
        try {
            synchronized(stdinLock) {
                for (line in AUTO_INPUTS) {
                    childOut.write(line.toByteArray(Charsets.UTF_8))
                    childOut.flush()
                }
            }
        } catch (e: IOException) {
            stdinBroken = true
            println("Warning: Stopped sending auto-input early for '$baseName': ${e.message}")
        }

        // Forward console stdin afterward on a daemon thread so the JVM can exit cleanly
        if (!stdinBroken && process.isAlive) {
            Thread {
                val buffer = ByteArray(1024)
                try {
                    while (!stopForwarding.get() && process.isAlive) {
                        val bytesRead = System.`in`.read(buffer)
                        if (bytesRead <= 0 || stopForwarding.get()) break
                        val wrote = synchronized(stdinLock) {
                            if (outClosed || !process.isAlive) {
                                false
                            } else {
                                childOut.write(buffer, 0, bytesRead)
                                childOut.flush()
                                true
                            }
                        }
                        if (!wrote) break
                    }
                } catch (_: IOException) {
                    // Pipe closed or child exited
                }
            }.apply {
                isDaemon = true
                name = "nour-stdin-forwarder"
                start()
            }
        }

        val exitCode = process.waitFor()
        println("'$baseName' finished with exit code $exitCode.")
        return exitCode
    } catch (_: InterruptedException) {
        println("Interrupted. Stopping '$baseName'...")
        process.destroy()
        if (!process.waitFor(5, TimeUnit.SECONDS)) {
            process.destroyForcibly()
            process.waitFor()
        }
        Thread.currentThread().interrupt()
        return 130
    } finally {
        stopForwarding.set(true)
        closeChildStdin()
    }
}
