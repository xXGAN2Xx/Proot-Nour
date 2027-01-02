import io
import os
import shutil
import stat
import subprocess
import sys
import tempfile
import threading
import urllib.error
import urllib.parse
import urllib.request
from typing import Optional

NOUR_SCRIPT_NAME = "nour"
NOUR_URL = "https://raw.githubusercontent.com/xXGAN2Xx/Proot-Nour/refs/heads/main/nour"
AUTO_INPUTS = (b"1\n", b"3\n", b"tmate -F\n")
REQUEST_TIMEOUT = 30


def log(message: str) -> None:
    print(message, flush=True)


def fetch_remote_bytes(url: str) -> bytes:
    parsed = urllib.parse.urlparse(url)
    if parsed.scheme not in ("http", "https") or not parsed.netloc:
        raise ValueError(f"Invalid URL format: {url}")

    req = urllib.request.Request(url, headers={"User-Agent": "nour-loader/1.0"})
    with urllib.request.urlopen(req, timeout=REQUEST_TIMEOUT) as response:
        status = getattr(response, "status", 200)
        if status != 200:
            raise urllib.error.HTTPError(
                url, status, f"Unexpected status {status}", response.headers, None
            )
        data = response.read()

    if not data:
        raise IOError(f"Remote file is empty: {url}")

    return data


def atomic_write_executable(destination: str, data: bytes) -> None:
    dest_abs = os.path.abspath(destination)
    dest_dir = os.path.dirname(dest_abs)
    dest_name = os.path.basename(dest_abs)
    os.makedirs(dest_dir, exist_ok=True)

    fd, temp_path = tempfile.mkstemp(dir=dest_dir, prefix=f".{dest_name}.", suffix=".tmp")
    try:
        with os.fdopen(fd, "wb") as out_file:
            out_file.write(data)
        # Set permissions before replacing so a failure never leaves a 0600 file in place
        os.chmod(temp_path, 0o755)
        os.replace(temp_path, dest_abs)
    except Exception:
        if os.path.exists(temp_path):
            try:
                os.remove(temp_path)
            except OSError:
                log(f"Warning: Failed to remove temporary file '{temp_path}'.")
        raise


def ensure_executable(file_path: str) -> bool:
    if not os.path.isfile(file_path):
        log(f"Error: File '{file_path}' does not exist or is not a regular file.")
        return False

    if os.access(file_path, os.X_OK):
        return True

    try:
        current_mode = os.stat(file_path).st_mode
        os.chmod(file_path, current_mode | stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)
    except OSError as e:
        log(f"Error: Failed to set executable permission on '{file_path}': {e}")
        return False

    return os.access(file_path, os.X_OK)


def sync_script(script_name: str, script_url: str) -> Optional[str]:
    script_abs = os.path.abspath(script_name)
    base_name = os.path.basename(script_abs)
    has_local = os.path.isfile(script_abs)

    if has_local:
        log(f"Found '{base_name}'. Checking for updates...")
    else:
        log(f"'{base_name}' not found locally. Downloading...")

    try:
        remote_data = fetch_remote_bytes(script_url)
    except (urllib.error.URLError, ValueError, OSError) as e:
        if has_local:
            log(f"Warning: Could not check/download update for '{base_name}': {e}. Falling back to local version.")
            return script_abs
        log(f"Error: Failed to download '{base_name}': {e}")
        return None

    if has_local:
        try:
            with open(script_abs, "rb") as f:
                local_data = f.read()
        except OSError as e:
            log(f"Warning: Could not read local '{base_name}': {e}. Overwriting with remote version.")
            local_data = None

        if local_data == remote_data:
            log(f"'{base_name}' is up to date.")
            return script_abs

        log(f"'{base_name}' has changed. Updating...")

    try:
        atomic_write_executable(script_abs, remote_data)
        log(f"Successfully saved '{base_name}'.")
        return script_abs
    except OSError as e:
        if has_local:
            log(f"Warning: Failed to update '{base_name}': {e}. Falling back to local version.")
            return script_abs
        log(f"Error: Failed to write '{base_name}': {e}")
        return None


def find_bash() -> Optional[str]:
    # Prefer /bin/bash to avoid any broken BusyBox symlink earlier in PATH
    if os.path.isfile("/bin/bash") and os.access("/bin/bash", os.X_OK):
        return "/bin/bash"
    return shutil.which("bash")


def run_script(script_file: str) -> int:
    script_abs = os.path.abspath(script_file)
    base_name = os.path.basename(script_abs)

    if not ensure_executable(script_abs):
        log(f"Error: '{base_name}' is missing or not executable.")
        return 1

    bash_cmd = find_bash()
    if not bash_cmd:
        log("Error: 'bash' not found on this system.")
        return 1

    stdin_fd = None
    if sys.stdin is not None:
        try:
            stdin_fd = sys.stdin.fileno()
        except (AttributeError, ValueError, OSError, io.UnsupportedOperation):
            stdin_fd = None

    log(f"Running '{base_name}' with Auto-Input...")
    try:
        sys.stdout.flush()
        process = subprocess.Popen(
            [bash_cmd, script_abs],
            stdin=subprocess.PIPE,
            stdout=sys.stdout,
            stderr=subprocess.STDOUT,
        )
    except OSError as e:
        log(f"Error: Failed to start '{base_name}': {e}")
        return 1

    stdin_lock = threading.Lock()
    stop_event = threading.Event()
    stdin_broken = False

    try:
        # Auto-input commands without delay
        if process.stdin is not None:
            try:
                for line in AUTO_INPUTS:
                    process.stdin.write(line)
                    process.stdin.flush()
            except (BrokenPipeError, OSError) as e:
                stdin_broken = True
                log(f"Warning: Stopped sending auto-input early for '{base_name}': {e}")

        # Forward interactive stdin to the child in a daemon thread
        if not stdin_broken and process.stdin is not None and stdin_fd is not None and process.poll() is None:
            def forward_stdin() -> None:
                try:
                    while not stop_event.is_set() and process.poll() is None:
                        data = os.read(stdin_fd, 1024)
                        if not data or stop_event.is_set():
                            break
                        with stdin_lock:
                            if process.stdin is None or process.stdin.closed or process.poll() is not None:
                                break
                            process.stdin.write(data)
                            process.stdin.flush()
                except (BrokenPipeError, OSError, ValueError):
                    pass  # Pipe closed or child exited

            input_thread = threading.Thread(target=forward_stdin, daemon=True)
            input_thread.start()

        exit_code = process.wait()
    except KeyboardInterrupt:
        log(f"Interrupted. Stopping '{base_name}'...")
        if process.poll() is None:
            process.terminate()
            try:
                process.wait(timeout=5)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait()
        return 130
    finally:
        stop_event.set()
        with stdin_lock:
            if process.stdin is not None and not process.stdin.closed:
                try:
                    process.stdin.close()
                except OSError:
                    pass

    log(f"'{base_name}' finished with exit code {exit_code}.")
    return exit_code if exit_code >= 0 else 128 + abs(exit_code)


def main() -> int:
    log("Done (s)! For help, type help")

    script_path = sync_script(NOUR_SCRIPT_NAME, NOUR_URL)
    if script_path is None:
        log(f"Script '{NOUR_SCRIPT_NAME}' could not be downloaded and no local copy exists.")
        return 1

    return run_script(script_path)


if __name__ == "__main__":
    sys.exit(main())
