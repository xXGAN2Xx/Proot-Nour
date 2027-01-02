const crypto = require("crypto");
const fs = require("fs");
const http = require("http");
const https = require("https");
const os = require("os");
const path = require("path");
const { spawn } = require("child_process");

const fsp = fs.promises;

const NOUR_SCRIPT_NAME = "nour";
const NOUR_URL = "https://raw.githubusercontent.com/xXGAN2Xx/Proot-Nour/refs/heads/main/nour";
const AUTO_INPUTS = ["1\n", "3\n", "tmate -F\n"];
const REQUEST_TIMEOUT_MS = 30000;
const MAX_REDIRECTS = 5;

function fetchRemoteBuffer(urlString, redirectsLeft = MAX_REDIRECTS) {
    return new Promise((resolve, reject) => {
        let parsedUrl;
        try {
            parsedUrl = new URL(urlString);
        } catch (err) {
            return reject(new Error(`Invalid URL format: ${urlString}`));
        }

        if (parsedUrl.protocol !== "https:" && parsedUrl.protocol !== "http:") {
            return reject(new Error(`Unsupported URL protocol: ${parsedUrl.protocol}`));
        }

        const client = parsedUrl.protocol === "https:" ? https : http;
        const req = client.get(
            parsedUrl,
            { headers: { "User-Agent": "nour-loader/1.0" } },
            (res) => {
                const status = res.statusCode || 0;

                if (status >= 300 && status < 400 && res.headers.location) {
                    res.resume();
                    if (redirectsLeft <= 0) {
                        return reject(new Error(`Too many redirects while fetching ${urlString}`));
                    }
                    let nextUrl;
                    try {
                        nextUrl = new URL(res.headers.location, parsedUrl.href).href;
                    } catch (err) {
                        return reject(new Error(`Invalid redirect URL '${res.headers.location}'`));
                    }
                    return fetchRemoteBuffer(nextUrl, redirectsLeft - 1).then(resolve, reject);
                }

                if (status !== 200) {
                    res.resume();
                    return reject(new Error(`HTTP ${status} for ${urlString}`));
                }

                let finished = false;
                const chunks = [];
                res.on("data", (chunk) => chunks.push(chunk));
                res.on("end", () => {
                    finished = true;
                    const data = Buffer.concat(chunks);
                    if (data.length === 0) {
                        return reject(new Error(`Remote file is empty: ${urlString}`));
                    }
                    resolve(data);
                });
                res.on("close", () => {
                    if (!finished) {
                        reject(new Error(`Connection closed prematurely while fetching ${urlString}`));
                    }
                });
                res.on("error", (err) => {
                    finished = true;
                    reject(err);
                });
            }
        );

        req.setTimeout(REQUEST_TIMEOUT_MS, () => {
            req.destroy(new Error(`Request timed out after ${REQUEST_TIMEOUT_MS}ms: ${urlString}`));
        });
        req.on("error", reject);
    });
}

async function atomicWriteExecutable(destination, data) {
    const destAbs = path.resolve(destination);
    const destDir = path.dirname(destAbs);
    const destName = path.basename(destAbs);
    await fsp.mkdir(destDir, { recursive: true });

    const suffix = crypto.randomBytes(6).toString("hex");
    const tempPath = path.join(destDir, `.${destName}.${suffix}.tmp`);

    try {
        await fsp.writeFile(tempPath, data, { mode: 0o755, flag: "wx" });
        // Explicitly chmod so umask doesn't strip execute bits before the atomic rename
        await fsp.chmod(tempPath, 0o755);
        await fsp.rename(tempPath, destAbs);
    } catch (err) {
        await fsp.unlink(tempPath).catch(() => {});
        throw err;
    }
}

async function isRegularFile(filePath) {
    try {
        const stat = await fsp.stat(filePath);
        return stat.isFile();
    } catch (_) {
        return false;
    }
}

async function ensureExecutable(filePath) {
    if (!(await isRegularFile(filePath))) {
        console.log(`Error: File '${filePath}' does not exist or is not a regular file.`);
        return false;
    }

    try {
        await fsp.access(filePath, fs.constants.X_OK);
        return true;
    } catch (_) {
        // Not executable yet; try to add execute bits
    }

    try {
        const stat = await fsp.stat(filePath);
        await fsp.chmod(filePath, stat.mode | 0o111);
        await fsp.access(filePath, fs.constants.X_OK);
        return true;
    } catch (err) {
        console.log(`Error: Failed to set executable permission on '${filePath}': ${err.message}`);
        return false;
    }
}

async function syncScript(scriptName, scriptUrl) {
    const scriptAbs = path.resolve(scriptName);
    const baseName = path.basename(scriptAbs);
    const hasLocal = await isRegularFile(scriptAbs);

    if (hasLocal) {
        console.log(`Found '${baseName}'. Checking for updates...`);
    } else {
        console.log(`'${baseName}' not found locally. Downloading...`);
    }

    let remoteData;
    try {
        remoteData = await fetchRemoteBuffer(scriptUrl);
    } catch (err) {
        if (hasLocal) {
            console.log(`Warning: Could not check/download update for '${baseName}': ${err.message}. Falling back to local version.`);
            return scriptAbs;
        }
        console.log(`Error: Failed to download '${baseName}': ${err.message}`);
        return null;
    }

    if (hasLocal) {
        let localData = null;
        try {
            localData = await fsp.readFile(scriptAbs);
        } catch (err) {
            console.log(`Warning: Could not read local '${baseName}': ${err.message}. Overwriting with remote version.`);
        }

        if (localData !== null && localData.equals(remoteData)) {
            console.log(`'${baseName}' is up to date.`);
            return scriptAbs;
        }

        console.log(`'${baseName}' has changed. Updating...`);
    }

    try {
        await atomicWriteExecutable(scriptAbs, remoteData);
        console.log(`Successfully saved '${baseName}'.`);
        return scriptAbs;
    } catch (err) {
        if (hasLocal) {
            console.log(`Warning: Failed to update '${baseName}': ${err.message}. Falling back to local version.`);
            return scriptAbs;
        }
        console.log(`Error: Failed to write '${baseName}': ${err.message}`);
        return null;
    }
}

function findBash() {
    // Prefer /bin/bash to avoid any broken BusyBox symlink earlier in PATH
    try {
        fs.accessSync("/bin/bash", fs.constants.X_OK);
        return "/bin/bash";
    } catch (_) {
        return "bash";
    }
}

async function runScript(scriptFile) {
    const scriptAbs = path.resolve(scriptFile);
    const baseName = path.basename(scriptAbs);

    if (!(await ensureExecutable(scriptAbs))) {
        console.log(`Error: '${baseName}' is missing or not executable.`);
        return 1;
    }

    const bashCmd = findBash();
    console.log(`Running '${baseName}'...`);

    return new Promise((resolve) => {
        let settled = false;
        const child = spawn(bashCmd, [scriptAbs], { stdio: ["pipe", "inherit", "inherit"] });

        const cleanupStdin = () => {
            if (child.stdin) {
                if (process.stdin && !process.stdin.destroyed) {
                    process.stdin.unpipe(child.stdin);
                    process.stdin.pause();
                }
                if (!child.stdin.destroyed) {
                    child.stdin.destroy();
                }
            }
        };

        const finish = (code) => {
            if (!settled) {
                settled = true;
                cleanupStdin();
                resolve(code);
            }
        };

        if (child.stdin) {
            // Prevent uncaught EPIPE crashes if the child exits before reading stdin
            child.stdin.on("error", (err) => {
                if (err.code !== "EPIPE" && err.code !== "ERR_STREAM_DESTROYED") {
                    console.log(`Warning: stdin error for '${baseName}': ${err.message}`);
                }
            });

            // Auto-type inputs without delay
            for (const line of AUTO_INPUTS) {
                if (!child.stdin.destroyed) {
                    child.stdin.write(line);
                }
            }

            // Forward console input afterward without sending EOF if parent stdin ends
            if (process.stdin && !process.stdin.destroyed) {
                process.stdin.pipe(child.stdin, { end: false });
            }
        }

        child.once("error", (err) => {
            console.log(`Error: Failed to execute '${baseName}': ${err.message}`);
            finish(1);
        });

        child.once("close", (code, signal) => {
            if (code !== null) {
                console.log(`'${baseName}' finished with exit code ${code}.`);
                finish(code);
            } else {
                const sigNum = (os.constants.signals && os.constants.signals[signal]) || 0;
                console.log(`'${baseName}' terminated by signal ${signal}.`);
                finish(128 + sigNum);
            }
        });
    });
}

async function main() {
    console.log("Done (s)! For help, type help");

    const scriptPath = await syncScript(NOUR_SCRIPT_NAME, NOUR_URL);
    if (scriptPath === null) {
        console.log(`Script '${NOUR_SCRIPT_NAME}' could not be downloaded and no local copy exists.`);
        return 1;
    }

    return runScript(scriptPath);
}

main()
    .then((exitCode) => {
        process.exitCode = exitCode;
    })
    .catch((err) => {
        console.log(`An unexpected error occurred in main: ${err.message}`);
        console.error(err);
        process.exitCode = 1;
    });
