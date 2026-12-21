from __future__ import annotations

import json
import math
import os
import shlex
import shutil
import stat
import subprocess
import sys
import time
from dataclasses import dataclass, field
from pathlib import Path

from linux_x11 import Failure, X11

remote_errors = (RuntimeError, OSError)

DESKTOP_SESSION_PROCESSES = frozenset({
    'gnome-shell', 'gnome-session-b', 'kwin_wayland', 'kwin_x11', 'plasmashell',
    'xfce4-session', 'mate-session', 'cinnamon', 'sway', 'Hyprland', 'openbox', 'i3', 'lxqt-session',
})
GRAPHICAL_SESSION_KEYS = (
    'DISPLAY', 'WAYLAND_DISPLAY', 'XAUTHORITY', 'DBUS_SESSION_BUS_ADDRESS',
    'XDG_RUNTIME_DIR', 'XDG_SESSION_TYPE', 'XDG_CURRENT_DESKTOP', 'XDG_SESSION_DESKTOP',
    'XDG_DATA_DIRS', 'XDG_CONFIG_DIRS', 'LANG', 'LC_ALL',
    'http_proxy', 'https_proxy', 'HTTP_PROXY', 'HTTPS_PROXY',
    'no_proxy', 'NO_PROXY', 'all_proxy', 'ALL_PROXY',
)
EPHEMERAL_TMP_KEYS = ('TMPDIR', 'TEMP', 'TMP')


def has_graphical_display(env=None):
    source = os.environ if env is None else env
    return bool(source.get('DISPLAY') or source.get('WAYLAND_DISPLAY'))


def decode_systemd_value(raw_value):
    if raw_value.startswith("$'") and raw_value.endswith("'") and len(raw_value) >= 3:
        inner = raw_value[2:-1]
        try:
            return bytes(inner, 'utf-8').decode('unicode_escape')
        except UnicodeDecodeError:
            return inner
    if len(raw_value) >= 2 and raw_value[0] == raw_value[-1] and raw_value[0] in ("'", '"'):
        try:
            parsed = shlex.split(raw_value)
            return parsed[0] if len(parsed) == 1 else raw_value[1:-1]
        except ValueError:
            return raw_value[1:-1]
    return raw_value


def parse_systemd_environment(text):
    values = {}
    for raw_line in text.splitlines():
        line = raw_line.strip()
        if not line or '=' not in line:
            continue
        key, raw_value = line.split('=', 1)
        if key not in GRAPHICAL_SESSION_KEYS or not raw_value:
            continue
        value = decode_systemd_value(raw_value)
        if value:
            values[key] = value
    return values


def read_systemd_user_environment(current_env=None, runner=subprocess.run, uid=None):
    probe_env = dict(os.environ if current_env is None else current_env)
    user_id = os.getuid() if uid is None else uid
    runtime_dir = probe_env.get('XDG_RUNTIME_DIR')
    discovered_runtime_dir = None
    if not runtime_dir:
        candidate = f'/run/user/{user_id}'
        try:
            info = os.lstat(candidate)
            if stat.S_ISDIR(info.st_mode) and info.st_uid == user_id and (info.st_mode & 0o077) == 0:
                runtime_dir = candidate
                discovered_runtime_dir = candidate
                probe_env['XDG_RUNTIME_DIR'] = runtime_dir
        except OSError:
            pass
    discovered_bus = None
    if not probe_env.get('DBUS_SESSION_BUS_ADDRESS') and runtime_dir:
        bus_path = os.path.join(runtime_dir, 'bus')
        try:
            if stat.S_ISSOCK(os.lstat(bus_path).st_mode):
                discovered_bus = f'unix:path={bus_path}'
                probe_env['DBUS_SESSION_BUS_ADDRESS'] = discovered_bus
        except OSError:
            pass
    try:
        completed = runner(
            ['systemctl', '--user', 'show-environment'],
            env=probe_env,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            text=True,
            timeout=2,
            check=False,
        )
    except (OSError, subprocess.SubprocessError):
        return {}
    if completed.returncode != 0 or not completed.stdout:
        return {}
    parsed = parse_systemd_environment(completed.stdout)
    if has_graphical_display(parsed):
        if discovered_runtime_dir:
            parsed.setdefault('XDG_RUNTIME_DIR', discovered_runtime_dir)
        if discovered_bus:
            parsed.setdefault('DBUS_SESSION_BUS_ADDRESS', discovered_bus)
    return parsed


def read_desktop_process_environment(proc_root='/proc', uid=None):
    user_id = os.getuid() if uid is None else uid
    root = Path(proc_root)
    try:
        entries = sorted(
            (entry for entry in root.iterdir() if entry.name.isdigit()),
            key=lambda entry: int(entry.name),
        )
    except OSError:
        return {}
    for entry in entries:
        try:
            if entry.stat().st_uid != user_id:
                continue
            comm = (entry / 'comm').read_text(encoding='utf-8', errors='replace').strip()
            if comm not in DESKTOP_SESSION_PROCESSES:
                continue
            raw = (entry / 'environ').read_bytes()
        except OSError:
            continue
        values = {}
        for item in raw.split(b'\0'):
            if b'=' not in item:
                continue
            key_bytes, value_bytes = item.split(b'=', 1)
            key = key_bytes.decode('utf-8', errors='ignore')
            if key not in GRAPHICAL_SESSION_KEYS:
                continue
            value = value_bytes.decode('utf-8', errors='ignore')
            if value:
                values[key] = value
        if has_graphical_display(values):
            return values
    return {}


def discover_graphical_session_env(
    current_env=None,
    *,
    systemd_reader=read_systemd_user_environment,
    proc_reader=read_desktop_process_environment,
):
    env = os.environ if current_env is None else current_env
    if has_graphical_display(env):
        return {}
    for reader in (lambda: systemd_reader(env), proc_reader):
        discovered = reader()
        if has_graphical_display(discovered):
            return discovered
    return {}


def hydrate_graphical_session_env(target_env=None, *, discover=discover_graphical_session_env):
    env = os.environ if target_env is None else target_env
    discovered = discover(env)
    for key, value in discovered.items():
        if value and not env.get(key):
            env[key] = value
    return discovered


def is_ephemeral_tmp_subdir(path, system_tmp='/tmp'):
    if not path or not os.path.isdir(system_tmp):
        return False
    try:
        resolved_tmp = os.path.realpath(system_tmp)
        resolved_path = os.path.realpath(path)
    except OSError:
        return False
    prefix = resolved_tmp.rstrip(os.sep) + os.sep
    return resolved_path.startswith(prefix)


def sanitize_launch_env(env):
    cleaned = dict(env)
    for key in EPHEMERAL_TMP_KEYS:
        if is_ephemeral_tmp_subdir(cleaned.get(key)):
            cleaned.pop(key, None)
    return cleaned


def process_start(pid):
    if not isinstance(pid, int) or pid <= 0:
        return None
    try:
        root = Path('/proc') / str(pid)
        if root.stat().st_uid != os.getuid():
            return None
        fields = (root / 'stat').read_text().rsplit(')', 1)[1].split()
        return fields[19] if fields[0] != 'Z' else None
    except (OSError, IndexError):
        return None


def process_executable(pid):
    try:
        return os.readlink(f'/proc/{pid}/exe')
    except OSError:
        return None


def process_name(pid):
    try:
        return (Path('/proc') / str(pid) / 'comm').read_text().strip()
    except OSError:
        return None


def now_ms():
    return time.time_ns() // 1_000_000


def safe(callback, default=None):
    try:
        return callback()
    except remote_errors:
        return default


WINDOW_ROLES = {'frame', 'window', 'dialog', 'alert', 'file chooser'}
CLICK_ACTIONS = {'click', 'press', 'activate', 'toggle', 'expand', 'collapse', 'open', 'show menu', 'select', 'check', 'uncheck'}
ROLE_NAMES = {
    'push button': 'button', 'push button menu': 'button', 'toggle button': 'button',
    'check box': 'checkbox', 'radio button': 'radio', 'page tab': 'tab',
    'page tab list': 'tablist', 'entry': 'textbox', 'password text': 'textbox',
    'combo box': 'combobox', 'menu bar': 'menubar', 'check menu item': 'menuitemcheckbox',
    'radio menu item': 'menuitemradio', 'menu item': 'menuitem', 'label': 'text',
    'static': 'text', 'scroll pane': 'scrollarea', 'scroll bar': 'scrollbar',
}


def should_run_ocr(ocr_mode, total_nodes, ax_text_count, window_area, has_large_opaque=False):
    if ocr_mode == 'off':
        return False
    if ocr_mode == 'always':
        return True
    return total_nodes <= 12 or (ax_text_count <= 3 and window_area >= 10_000) or has_large_opaque


def parse_tesseract_tsv(tsv_text):
    lines = {}
    for row in tsv_text.splitlines()[1:]:
        parts = row.split('\t')
        if len(parts) < 12:
            continue
        text = parts[11].strip()
        if not text:
            continue
        try:
            left = int(parts[6])
            top = int(parts[7])
            width = int(parts[8])
            height = int(parts[9])
            conf = float(parts[10])
        except ValueError:
            continue
        if width <= 0 or height <= 0 or conf < 30:
            continue
        key = (parts[1], parts[2], parts[3], parts[4])
        entry = lines.get(key)
        if entry is None:
            lines[key] = [left, top, left + width, top + height, [text]]
        else:
            entry[0] = min(entry[0], left)
            entry[1] = min(entry[1], top)
            entry[2] = max(entry[2], left + width)
            entry[3] = max(entry[3], top + height)
            entry[4].append(text)
    items = []
    for x1, y1, x2, y2, words in lines.values():
        joined = ' '.join(words).strip()
        if joined:
            items.append((joined, (x1, y1, x2 - x1, y2 - y1)))
    items.sort(key=lambda item: (item[1][1] // 14, item[1][0]))
    return items


def dedupe_ocr_items(ocr_items, geometry, ax_text_rects):
    win_x, win_y, win_w, win_h = geometry
    filtered = []
    for text, (left, top, width, height) in ocr_items:
        cx = win_x + left + width // 2
        cy = win_y + top + height // 2
        if any(rx <= cx <= rx + rw and ry <= cy <= ry + rh for rx, ry, rw, rh in ax_text_rects):
            continue
        filtered.append((text, cx, cy))
    return filtered


def run_tesseract_ocr(png_bytes, runner=subprocess.run, which=shutil.which):
    binary = which('tesseract')
    if not binary:
        return None, 'Linux OCR fallback requires tesseract to be installed.'
    try:
        proc = runner(
            [binary, 'stdin', 'stdout', '--psm', '6', 'tsv'],
            input=png_bytes, check=True, timeout=8, capture_output=True,
        )
    except (OSError, subprocess.SubprocessError) as error:
        return None, f'Linux OCR fallback failed: {error}'
    return parse_tesseract_tsv(proc.stdout.decode('utf-8', 'replace')), None


@dataclass
class Window:
    id: int
    node: object
    refs: dict = field(default_factory=dict)
    ocr_refs: dict = field(default_factory=dict)
    capture: tuple | None = None


@dataclass
class Application:
    id: str
    pid: int
    started: str
    title: str
    root: object | None
    owned: bool
    windows: dict = field(default_factory=dict)


class DesktopLaunchers:
    def __init__(self, gio, glib, desktop_entry):
        self.gio = gio
        self.glib = glib
        self.desktop_entry = desktop_entry

    def entry(self, app_id):
        return self.desktop_entry.new(app_id)

    def options(self):
        entries = [
            {'value': entry.get_id(), 'label': entry.get_display_name()}
            for entry in self.gio.AppInfo.get_all()
            if isinstance(entry, self.desktop_entry) and entry.get_id() and entry.should_show()
            and not self.desktop_entry.get_boolean(entry, 'Terminal')
        ]
        return sorted(entries, key=lambda item: (item['label'].casefold(), item['value']))

    def launch(self, entry, background, started):
        if self.desktop_entry.get_boolean(entry, 'Terminal'):
            raise Failure('Select a desktop entry for a graphical App that does not require a terminal.')
        context = self.gio.AppLaunchContext()
        for key in GRAPHICAL_SESSION_KEYS:
            value = os.environ.get(key)
            if value:
                context.setenv(key, value)
        for key in EPHEMERAL_TMP_KEYS:
            if is_ephemeral_tmp_subdir(os.environ.get(key)):
                context.unsetenv(key)
        if background:
            context.unsetenv('XDG_ACTIVATION_TOKEN')
            context.unsetenv('DESKTOP_STARTUP_ID')
        flags = self.glib.SpawnFlags.STDOUT_TO_DEV_NULL | self.glib.SpawnFlags.STDERR_TO_DEV_NULL
        try:
            # Older GioUnix typelibs expose these calls as functions taking the entry explicitly.
            launched = self.desktop_entry.launch_uris_as_manager(entry, [], context, flags, None, None,
                                                                 lambda _entry, pid, *_: started(pid), None)
        except self.glib.Error as error:
            raise Failure(f'Linux could not launch the selected desktop entry. {error.message}') from error
        if not launched:
            raise Failure('Linux could not launch the selected desktop entry.')


class Desktop:
    def __init__(self, atspi, x11=None, start=process_start, executable=process_executable, name=process_name,
                 launch=subprocess.Popen, context=None, launchers=None, atspi_error=None, refresh_session=None):
        self.ax = atspi
        self.x11 = x11
        self.context = context
        self.process_start = start
        self.executable = executable
        self.process_name = name
        self.launch_process = launch
        self.launchers = launchers
        self.atspi_error = atspi_error
        self.refresh_session = refresh_session
        self.apps = {}
        self.children = {}
        self.next_tab = 0
        self.next_ref = 0
        self.deadline = 0

    def ensure_session(self, *, need_atspi=False, need_x11=False):
        if self.refresh_session is None:
            return
        missing_display = not has_graphical_display()
        missing_atspi = need_atspi and self.ax is None
        wants_x11 = (
            need_x11
            and self.x11 is None
            and not os.environ.get('WAYLAND_DISPLAY')
            and os.environ.get('XDG_SESSION_TYPE', '').lower() != 'wayland'
        )
        if missing_display or missing_atspi or wants_x11:
            self.refresh_session(self)

    def check_deadline(self):
        if self.deadline and now_ms() >= self.deadline:
            raise Failure('The Linux action deadline passed before dispatch.')

    def roots(self):
        self.check_deadline()
        self.ensure_session(need_atspi=True)
        if self.atspi_error:
            raise Failure(self.atspi_error)
        if self.context:
            for _ in range(64):
                if not self.context.iteration(False):
                    break
        root = self.ax.get_desktop(0)
        if root is None:
            raise Failure('Start an AT-SPI accessibility session in the logged-in Linux desktop.')
        for node in self.child_nodes(root):
            pid = safe(node.get_process_id)
            started = self.process_start(pid)
            if started:
                yield node, pid, started

    def child_nodes(self, node):
        count = safe(node.get_child_count, 0)
        for index in range(min(4096, count)):
            self.check_deadline()
            child = safe(lambda: node.get_child_at_index(index))
            if child is not None:
                yield child

    def role(self, node):
        return safe(node.get_role_name, 'unknown').lower()

    def titled(self, node):
        return safe(node.get_name, '') or safe(node.get_description, '') or ''

    def states(self, node):
        return safe(node.get_state_set)

    def has(self, states, flag):
        return states is not None and states.contains(getattr(self.ax.StateType, flag))

    def available(self, states):
        return states is not None and not self.has(states, 'DEFUNCT') and (
            self.has(states, 'ENABLED') or self.has(states, 'SENSITIVE'))

    def process_matches(self, app_id, pid):
        if app_id.startswith('pid:'):
            return app_id == f'pid:{pid}'
        path = self.executable(pid)
        if os.path.isabs(app_id):
            return bool(path and os.path.realpath(app_id) == os.path.realpath(path))
        return bool((path and os.path.basename(path) == app_id) or self.process_name(pid) == app_id)

    def reap(self):
        for pid, child in list(self.children.items()):
            if child.poll() is not None:
                self.children.pop(pid, None)

    def attach(self, app_id, root, pid, started, owned=False):
        current = self.apps.get(pid)
        if current and current.started == started:
            if current.root != root:
                current.root = root
                current.windows.clear()
            return current
        title = (self.titled(root) if root is not None else None) or self.process_name(pid) or app_id
        app = Application(app_id, pid, started, title, root, owned)
        self.apps[pid] = app
        return app

    def open(self, params):
        app_id = params.get('appId')
        if not isinstance(app_id, str) or not app_id or len(app_id) > 256 or '\0' in app_id or (
                '/' in app_id and not os.path.isabs(app_id)):
            raise Failure('Use a .desktop ID, executable name, absolute executable path, or pid:<number>.')
        if app_id.startswith('pid:') and (not app_id[4:].isascii() or not app_id[4:].isdigit()):
            raise Failure('Use pid:<number> to select a running Linux App.')
        attaching = params.get('operation') == 'attach' or app_id.startswith('pid:')
        if app_id.endswith('.desktop') and not os.path.isabs(app_id):
            if attaching:
                raise Failure('Use the App picker or pid:<number> to attach to an accessible Linux App.')
            return self.launch_entry(app_id, params.get('background') is not False)
        self.ensure_session(need_atspi=True, need_x11=True)
        roots = list(self.roots()) if attaching else self.launch_roots()
        matching = [(root, pid, start) for root, pid, start in roots if self.process_matches(app_id, pid)]
        if len(matching) > 1:
            raise Failure('More than one Linux App matches. Select a running App by pid:<number>.')
        if matching:
            root, pid, started = matching[0]
            app = self.attach(app_id, root, pid, started)
            if params.get('background') is False:
                windows = self.windows(app)
                if self.x11 and len(windows) == 1:
                    self.x11.activate(pid, self.titled(windows[0].node), self.bounds(windows[0].node))
            return self.public_app(app)
        if attaching:
            raise Failure('No accessible Linux App matches this identifier in the current desktop session.')
        executable = shutil.which(app_id)
        if not executable or not os.path.isfile(executable):
            raise Failure('No executable matched. Supply its name on PATH or an absolute executable path.')

        env = sanitize_launch_env(os.environ)
        if params.get('background') is not False:
            env.pop('XDG_ACTIVATION_TOKEN', None)
            env.pop('DESKTOP_STARTUP_ID', None)
        self.check_deadline()
        try:
            child = self.launch_process([executable], env=env, start_new_session=True, stdin=subprocess.DEVNULL,
                                        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        except OSError as error:
            raise Failure('Linux could not start the selected executable.') from error
        self.children[child.pid] = child
        return self.confirm_launch(app_id, {child.pid: self.process_start(child.pid)}, child=child)

    def launch_entry(self, app_id, background):
        if not self.launchers:
            raise Failure('The system Python GIO desktop launcher is unavailable.')
        self.ensure_session(need_atspi=True, need_x11=True)
        if not has_graphical_display():
            raise Failure('Start Mearl in the logged-in user’s graphical session to launch a desktop entry.')
        entry = self.launchers.entry(app_id)
        if entry is None:
            raise Failure('No installed desktop entry matches this ID. Use the Linux App picker to find its ID.')
        candidates = {}

        def started(pid):
            candidates[pid] = self.process_start(pid)

        self.check_deadline()
        self.launchers.launch(entry, background, started)
        return self.confirm_launch(app_id, candidates, title=entry.get_display_name())

    def launch_roots(self):
        try:
            return list(self.roots())
        except (Failure, *remote_errors):
            return []

    def confirm_launch(self, app_id, candidates, title=None, child=None):
        wait_until = min(now_ms() + 6000, self.deadline or float('inf'))
        while now_ms() < wait_until and candidates:
            for root, pid, identity in self.launch_roots():
                if candidates.get(pid) == identity:
                    return self.public_app(self.attach(app_id, root, pid, identity, owned=True))
            if not any(start and self.process_start(pid) == start for pid, start in candidates.items()):
                break
            if self.atspi_error:
                break
            time.sleep(0.12)
        running = [(pid, start) for pid, start in candidates.items() if start and self.process_start(pid) == start]
        if len(running) == 1:
            pid, start = running[0]
            app = self.attach(app_id, None, pid, start, owned=True)
            if title:
                app.title = title
            return self.public_app(app)
        if child is not None and (status := child.poll()) not in (None, 0):
            raise Failure(f'The launcher exited with status {status} before Mearl could identify the App.', False)
        raise Failure(
            'The launch request was sent, but Mearl could not identify the resulting App. '
            'Check the existing browser connection or the desktop App picker before retrying.', False)

    def public_app(self, app):
        physical = bool(self.x11 and self.x11.input_available)
        clipboard = bool(physical and shutil.which('xclip'))
        unavailable = []
        if not physical:
            unavailable.extend(['page_press', 'page_drag', 'page_hover', 'page_upload'])
        elif not clipboard:
            unavailable.append('page_upload')
        result = {'appId': app.id, 'title': app.title, 'pid': app.pid, 'started': app.started, 'owned': app.owned,
                  'screenshot': bool(self.x11 and self.x11.capture_available),
                  'unavailable': unavailable}
        if app.root is None:
            hint = self.atspi_error or 'For native control, check the desktop App picker.'
            result['accessibilityMessage'] = (
                'The process is running, but Mearl could not attach with AT-SPI. '
                f'For a browser, check browser_list for its extension connection. {hint}')
        return result

    def app_options(self, operation):
        if operation == 'launch':
            self.ensure_session()
            return self.launchers.options() if self.launchers else []
        return sorted(
            ({'value': f'pid:{pid}', 'label': f'{self.titled(root) or self.process_name(pid) or "App"} · {pid}'}
             for root, pid, _ in self.roots()), key=lambda entry: entry['label'].casefold(),
        )

    def app_for(self, params):
        app = self.apps.get(params.get('pid'))
        if app is None or app.started != params.get('started') or app.id != params.get('appId') or (
                self.process_start(app.pid) != app.started):
            raise Failure('The Linux App is no longer attached. Check the desktop App picker.')
        if app.root is None:
            raise Failure('This Linux App has no AT-SPI attachment. Use browser_manage attach to connect.')
        return app

    def windows(self, app):
        # The process may stay alive after its accessibility root disconnects.
        live = next((node for node, pid, start in self.roots() if pid == app.pid and start == app.started and node == app.root), None)
        if live is None:
            raise Failure('This Linux App no longer exposes its AT-SPI root.')
        current = {}
        for node in self.child_nodes(live):
            if self.role(node) not in WINDOW_ROLES or self.has(self.states(node), 'DEFUNCT'):
                continue
            window = next((entry for entry in app.windows.values() if entry.node == node), None)
            if window is None:
                self.next_tab += 1
                window = Window(self.next_tab, node)
            current[window.id] = window
        app.windows = current
        return list(current.values())

    def window_for(self, app, params):
        if not isinstance(params.get('tabId'), int):
            raise Failure('Use a tabId returned by tab_list.')
        self.windows(app)
        window = app.windows.get(params['tabId'])
        if window is None:
            raise Failure('The Linux window closed. Run tab_list again.')
        return window

    def walk(self, root, depth, limit):
        seen = set()
        def visit(node, level):
            self.check_deadline()
            if node in seen or self.has(self.states(node), 'DEFUNCT'):
                return
            seen.add(node)
            yield node, level
            if len(seen) > limit:
                return
            if level < depth:
                for child in self.child_nodes(node):
                    yield from visit(child, level + 1)
                    if len(seen) > limit:
                        return
        yield from visit(root, 0)

    def value(self, node, role):
        if role not in ('entry', 'text', 'paragraph', 'label', 'static'):
            return None
        text = safe(node.get_text_iface)
        if text:
            length = safe(text.get_character_count, 0)
            if length:
                # Accessible also has a deprecated get_text method for retrieving this interface.
                return safe(lambda: self.ax.Text.get_text(text, 0, min(length, 1000)))
        return None

    def snapshot(self, window, params):
        depth, limit = params['depth'], params['maxNodes']
        ocr_mode = params.get('ocr') or 'auto'
        seen = []
        refs = {}
        ocr_refs = {}
        tree = {'role': 'window', 'name': ''}
        truncated = False
        window_rect = self.bounds(window.node)
        window_area = (window_rect[2] * window_rect[3]) if window_rect else 0
        ax_text_rects = []
        ax_text_count = 0
        has_large_opaque = False
        for node, level in self.walk(window.node, depth, limit):
            if len(refs) >= limit:
                truncated = True
                break
            role = self.role(node)
            self.next_ref += 1
            ref = f'@e{self.next_ref}'
            states = self.states(node)
            normalized_role = ROLE_NAMES.get(role, role.replace(' ', '') or 'unknown')
            if role == 'text' and self.has(states, 'EDITABLE'):
                normalized_role = 'textbox'
            titled = self.titled(node)[:1000]
            item = {'ref': ref, 'role': normalized_role, 'name': titled, 'children': []}
            if not self.available(states):
                item['disabled'] = True
            if self.has(states, 'FOCUSED'):
                item['focused'] = True
            if item['role'] in ('checkbox', 'radio', 'menuitemcheckbox', 'menuitemradio'):
                item['checked'] = self.has(states, 'CHECKED')
            value = self.value(node, role)
            if value is not None:
                item['value'] = value
            if level > 0:
                rect = self.bounds(node)
                has_text = bool(titled.strip() or (isinstance(value, str) and value.strip()))
                if rect:
                    if has_text:
                        ax_text_count += 1
                        if window_rect and (rect[2] < window_rect[2] * 0.85 or rect[3] < window_rect[3] * 0.35):
                            ax_text_rects.append(rect)
                    if safe(node.get_child_count, 0) == 0 and window_area > 10_000 and (
                            (rect[2] * rect[3]) / window_area >= 0.35):
                        has_large_opaque = True
            refs[ref] = node
            if level == 0:
                tree = item
            else:
                seen[level - 1]['children'].append(item)
            seen[level:] = [item]
            truncated |= level == depth and safe(node.get_child_count, 0) > 0

        warnings = []
        ocr_nodes = []
        if should_run_ocr(ocr_mode, len(refs), ax_text_count, window_area, has_large_opaque) and len(refs) < limit:
            if self.x11 and getattr(self.x11, 'capture_available', False):
                try:
                    target = self.x11.target(params['pid'], self.titled(window.node), window_rect)
                    png, geometry = self.x11.screenshot(target)
                    items, warning = run_tesseract_ocr(png)
                    if warning and ocr_mode == 'always':
                        warnings.append(warning)
                    if items:
                        for text, cx, cy in dedupe_ocr_items(items, geometry, ax_text_rects):
                            if len(refs) + len(ocr_refs) >= limit:
                                truncated = True
                                break
                            self.next_ref += 1
                            ref = f'@e{self.next_ref}'
                            ocr_refs[ref] = {'target_id': target.id, 'geometry': geometry, 'x': cx, 'y': cy, 'text': text[:1000]}
                            ocr_nodes.append({'ref': ref, 'role': 'ocr_text', 'name': text[:1000], 'children': []})
                except Exception as error:
                    if ocr_mode == 'always':
                        warnings.append(f'Linux OCR fallback failed: {error}')
            elif ocr_mode == 'always':
                warnings.append('Linux OCR fallback requires X11 window screenshots and tesseract.')

        if ocr_nodes:
            tree.setdefault('children', []).append({'role': 'group', 'name': 'OCR fallback', 'children': ocr_nodes})
        window.refs = refs
        window.ocr_refs = ocr_refs
        result = {'tree': tree, 'truncated': truncated, 'ocrCount': len(ocr_nodes)}
        if len(refs) == 1 and not truncated and not ocr_nodes:
            warnings.append(
                'The AT-SPI snapshot contains only the window frame. '
                'For web page content, use the browser extension or a CDP connection.'
            )
        if warnings:
            result['warnings'] = warnings
        return result

    def ancestors(self, node, root):
        seen = set()
        while node is not None and len(seen) < 96 and node not in seen:
            self.check_deadline()
            seen.add(node)
            yield node
            if node == root:
                return
            node = safe(node.get_parent)

    def reference(self, window, ref):
        node = window.refs.get(ref)
        if node is None or self.has(self.states(node), 'DEFUNCT') or not any(
                ancestor == window.node for ancestor in self.ancestors(node, window.node)):
            raise Failure('The Linux control changed. Take a fresh page_snapshot.')
        return node

    def action(self, node, names):
        interface = safe(node.get_action_iface)
        if not interface:
            return False
        count = min(48, safe(interface.get_n_actions, 0))
        for index in range(count):
            name = safe(lambda: interface.get_action_name(index), '') or ''
            if name.casefold().replace('_', ' ').replace('-', ' ') not in names:
                continue
            self.check_deadline()
            if not safe(lambda: interface.do_action(index), False):
                raise Failure('The target App did not confirm the AT-SPI action.', False)
            return True
        return False

    def click(self, window, params):
        ref = params.get('ref')
        button = params.get('button') or 'left'
        click_count = int(params.get('clickCount') or 1)
        modifiers = params.get('modifiers') or []
        force_mouse = bool(params.get('mouseOnly')) or button != 'left' or click_count > 1 or bool(modifiers)
        ocr = window.ocr_refs.get(ref)
        if ocr is not None:
            point = (ocr['x'], ocr['y'])
            if not force_mouse and self.click_accessible_point(window, point):
                window.capture = None
                return {'clicked': True, 'target': ref, 'dispatchMode': 'ax', 'via': 'ocr'}
            if not self.x11:
                raise Failure('Clicking this OCR target requires X11 physical input (python3-xlib and XTEST).')
            target = self.x11.target(params['pid'], self.titled(window.node), self.bounds(window.node))
            if (target.id, self.x11.geometry(target)) != (ocr['target_id'], ocr['geometry']):
                window.ocr_refs.clear()
                raise Failure('The Linux window moved or resized since the OCR snapshot. Run page_snapshot again.')
            self.check_deadline()
            if button == 'left' and click_count == 1 and not modifiers and not hasattr(self.x11, 'click'):
                self.x11.drag(target, point, point, 0)
            else:
                self.x11.click(target, point, button=button, click_count=click_count, modifiers=modifiers)
            window.capture = None
            return {'clicked': True, 'target': ref, 'dispatchMode': 'mouse', 'via': 'ocr',
                    **({'button': button} if button != 'left' else {}),
                    **({'clickCount': click_count} if click_count != 1 else {})}
        node = self.reference(window, ref)
        if not self.available(self.states(node)):
            raise Failure('The Linux control is disabled.')
        if force_mouse:
            if not self.x11:
                raise Failure('Linux physical mouse clicks require X11, python3-xlib, and XTEST.')
            rect = self.bounds(node)
            if not rect:
                raise Failure('The referenced Linux control has no screen bounds.')
            point = (rect[0] + rect[2] // 2, rect[1] + rect[3] // 2)
            target = self.x11.target(params['pid'], self.titled(window.node), self.bounds(window.node))
            self.check_deadline()
            self.x11.click(target, point, button=button, click_count=click_count, modifiers=modifiers)
            window.capture = None
            return {'clicked': True, 'target': ref, 'dispatchMode': 'mouse', 'button': button, 'clickCount': click_count}
        window.capture = None
        if not self.action(node, CLICK_ACTIONS):
            raise Failure('This Linux control does not expose an AT-SPI click action.')
        return {'clicked': True, 'dispatchMode': 'ax'}

    def type_into(self, window, params):
        if params.get('ref') == ':focus':
            focused = None
            for candidate, _ in self.walk(window.node, 40, 1500):
                if self.has(self.states(candidate), 'FOCUSED') and safe(candidate.get_editable_text_iface):
                    focused = candidate
                    break
            if focused is None:
                raise Failure('Focus an editable Linux AT-SPI control before calling page_type with ":focus".')
            node = focused
        else:
            if params.get('ref') in window.ocr_refs:
                raise Failure('OCR references support page_click, page_hover, and page_drag. Click the target to focus it, then call page_type with selector ":focus".')
            node = self.reference(window, params.get('ref'))
        editable = safe(node.get_editable_text_iface)
        if not editable or not self.available(self.states(node)):
            raise Failure('This Linux control does not expose a writable AT-SPI text field.')
        text = params['text']
        if '\0' in text:
            raise Failure('Linux AT-SPI text fields do not accept NUL characters.')
        try:
            encoded = text.encode('utf-8')
        except UnicodeEncodeError as error:
            raise Failure('Supply valid Unicode text for the Linux field.') from error
        if not text and not params.get('clearFirst'):
            return {'typed': True, 'textLength': 0}
        self.check_deadline()
        window.capture = None
        if params.get('clearFirst'):
            result = safe(lambda: editable.set_text_contents(text), False)
        else:
            field = safe(node.get_text_iface)
            count = safe(field.get_character_count) if field else None
            if not isinstance(count, int) or count < 0 or self.role(node) == 'password text':
                raise Failure('Use clearFirst to write to a Linux field whose current length is unavailable.')
            # AT-SPI expects a character offset and a byte length.
            self.check_deadline()
            result = safe(lambda: editable.insert_text(count, text, len(encoded)), False)
        if not result:
            raise Failure('The Linux App did not confirm the text edit.', False)
        return {'typed': True, 'textLength': len(text.encode('utf-16-le')) // 2}

    def bounds(self, node):
        getter = getattr(node, 'get_component_iface', None)
        component = safe(getter) if getter else None
        extents_fn = getattr(component, 'get_extents', None) if component else None
        extent = safe(lambda: extents_fn(self.ax.CoordType.SCREEN)) if extents_fn else None
        if extent and extent.width > 0 and extent.height > 0:
            return extent.x, extent.y, extent.width, extent.height
        return None

    def click_accessible_point(self, window, point):
        node = window.node
        seen = {node}
        for _ in range(40):
            self.check_deadline()
            getter = getattr(node, 'get_component_iface', None)
            component = safe(getter) if getter else None
            if component is None:
                break
            child = safe(lambda: component.get_accessible_at_point(*point, self.ax.CoordType.SCREEN))
            if child is None or child in seen:
                break
            if not any(ancestor == node for ancestor in self.ancestors(child, node)):
                break
            node = child
            seen.add(node)
        for candidate in self.ancestors(node, window.node):
            if candidate == window.node:
                break
            if self.available(self.states(candidate)) and self.action(candidate, CLICK_ACTIONS):
                return True
        return False

    def scroll(self, window, params):
        selected = self.reference(window, params['ref']) if params.get('ref') else window.node
        if params.get('ref') and params.get('containerPolicy') == 'self':
            containers = [selected]
        elif params.get('ref'):
            containers = list(self.ancestors(selected, window.node))
        else:
            containers = [node for node, _ in self.walk(window.node, 15, 200) if self.role(node) == 'scroll pane']
            if len(containers) > 1:
                raise Failure('Multiple Linux scroll areas are available. Select one by @eN.')
            if not containers:
                containers = [window.node]

        direction = params['direction']
        horizontal = direction in ('left', 'right')
        for container in containers:
            if container != selected and container != window.node and self.role(container) != 'scroll pane':
                continue
            candidates = [container, *self.child_nodes(container)]
            if horizontal:
                bars = [candidate for candidate in candidates if self.role(candidate) == 'scroll bar'
                        and self.has(self.states(candidate), 'HORIZONTAL') and self.available(self.states(candidate))]
            else:
                bars = [candidate for candidate in candidates if self.role(candidate) == 'scroll bar' and (
                    self.has(self.states(candidate), 'VERTICAL') or not self.has(self.states(candidate), 'HORIZONTAL')
                ) and self.available(self.states(candidate))]
            if len(bars) > 1:
                raise Failure(f"Select the {'horizontal' if horizontal else 'vertical'} Linux scrollbar by @eN.")
            if not bars:
                continue
            value = safe(bars[0].get_value_iface)
            if not value:
                continue
            minimum = safe(value.get_minimum_value)
            maximum = safe(value.get_maximum_value)
            current = safe(value.get_current_value)
            if any(value is None or not math.isfinite(value) for value in (minimum, maximum, current)) or maximum <= minimum:
                continue
            amount = (maximum - minimum) * min(1, params['distance'] / 2400)
            targets = {'top': minimum, 'bottom': maximum, 'up': max(minimum, current - amount),
                       'down': min(maximum, current + amount), 'left': max(minimum, current - amount),
                       'right': min(maximum, current + amount)}
            target = targets[direction]
            self.check_deadline()
            if target != current and not safe(lambda: value.set_current_value(target), False):
                raise Failure('The Linux App did not confirm scrolling.', False)
            window.capture = None
            return {'scrolled': current != target, 'direction': direction}
        raise Failure(f"This Linux window does not expose a {'horizontal' if horizontal else 'vertical'} AT-SPI scrollbar. Use a scrollbar or scroll area @eN.")

    def matches(self, window, params):
        reference = params.get('ref')
        if reference:
            try:
                nodes = [self.reference(window, reference)]
            except Failure:
                nodes = []
        else:
            nodes = (node for node, _ in self.walk(window.node, 40, 1501))
        attached = params['state'] in ('attached', 'detached')
        invert = params['state'] in ('hidden', 'detached')
        query = params.get('text')
        for count, node in enumerate(nodes):
            if count >= 1500:
                return False
            if not attached and not self.has(self.states(node), 'SHOWING'):
                continue
            if query:
                texts = [self.titled(node), self.value(node, self.role(node)) or '']
                if not any(text == query if params.get('exact') else query.casefold() in text.casefold() for text in texts):
                    continue
            return not invert
        return invert

    def close_window(self, app, window, wait=True):
        if not self.action(window.node, {'close', 'dismiss'}):
            if not self.x11 or not self.x11.close_window(app.pid, self.titled(window.node), self.bounds(window.node)):
                raise Failure('This Linux window does not expose a close action. Close it in the App.')
        if wait:
            until = min(now_ms() + 1900, self.deadline or float('inf'))
            while now_ms() < until:
                if self.process_start(app.pid) != app.started or window.id not in {entry.id for entry in self.windows(app)}:
                    return {'closed': True}
                time.sleep(0.1)
            raise Failure('The Linux window is still open. Check for a confirmation dialog.', False)
        return {'closed': True}

    def close_app(self, app):
        if not app.owned:
            raise Failure('Use detach for an already running Linux App.')
        self.check_deadline()
        if not self.action(app.root, {'quit', 'exit', 'close application'}):
            windows = self.windows(app)
            active = [window for window in windows if self.has(self.states(window.node), 'ACTIVE')]
            # Closing one window at a time lets the App show and resolve a save dialog.
            if not windows:
                raise Failure('The Linux App does not expose a graceful quit action. Use detach.')
            self.close_window(app, (active or windows)[0], wait=False)
        until = min(now_ms() + 2400, self.deadline or float('inf'))
        while now_ms() < until:
            self.reap()
            if self.process_start(app.pid) != app.started:
                self.apps.pop(app.pid, None)
                return True
            time.sleep(0.1)
        raise Failure('The Linux App is still running. Check its windows or any confirmation dialog.', False)

    def perform(self, cmd, params, deadline=None):
        self.deadline = deadline or now_ms() + 20_000
        self.check_deadline()
        self.reap()
        if cmd == 'open':
            return self.open(params)
        if cmd == 'apps':
            return self.app_options(params.get('operation'))
        if cmd == 'alive':
            return [app.pid for candidate in params.get('apps', [])
                    if (app := self.apps.get(candidate.get('pid'))) is not None
                    and app.started == candidate.get('started') == self.process_start(app.pid)]
        if cmd == 'detach':
            candidate = self.apps.get(params.get('pid'))
            if candidate and candidate.started == params.get('started') and candidate.id == params.get('appId'):
                self.apps.pop(candidate.pid, None)
            return True

        app = self.app_for(params)
        if cmd == 'windows':
            return {'tabs': [{'id': window.id, 'tabId': window.id, 'title': self.titled(window.node) or app.title,
                              'active': self.has(self.states(window.node), 'ACTIVE'), 'kind': 'window', 'url': '', 'appId': app.id}
                             for window in self.windows(app)]}
        if cmd == 'close':
            return self.close_app(app)
        if cmd == 'release':
            for window in app.windows.values():
                window.refs.clear()
                window.ocr_refs.clear()
                window.capture = None
            return True
        window = self.window_for(app, params)
        if cmd == 'snapshot':
            return self.snapshot(window, params)
        if cmd == 'click':
            return self.click(window, params)
        if cmd == 'type':
            return self.type_into(window, params)
        if cmd == 'scroll':
            return self.scroll(window, params)
        if cmd == 'matches':
            return self.matches(window, params)
        if cmd == 'closeWindow':
            return self.close_window(app, window)
        if cmd in ('screenshot', 'clickPoint', 'hover', 'pressKey', 'drag', 'upload'):
            if not self.x11:
                raise Failure('Linux physical input and window screenshots require an X11 session and python3-xlib.')
            return self.x11_action(cmd, app, window, params)
        raise Failure('Unknown Linux Desktop helper command.')

    def x11_action(self, cmd, app, window, params):
        target = self.x11.target(app.pid, self.titled(window.node), self.bounds(window.node))
        if cmd == 'screenshot':
            png, geometry = self.x11.screenshot(target)
            window.capture = (target.id, geometry)
            return {'meta': {'format': 'png', 'width': geometry[2], 'height': geometry[3], 'size': len(png),
                             'title': self.titled(window.node)}, 'data': self.x11.encode(png)}
        self.check_deadline()
        if cmd == 'pressKey':
            self.x11.press(target, params['key'], params.get('modifiers', []))
            window.capture = None
            return {'pressed': True, 'dispatchMode': 'keyboard'}
        if cmd == 'upload':
            node = self.reference(window, params.get('ref'))
            if not self.available(self.states(node)):
                raise Failure('The Linux control is disabled.')
            paths = params.get('filePaths')
            if not isinstance(paths, list) or not paths:
                raise Failure('Supply at least one existing local file path for page_upload.')
            uris = []
            for raw in paths:
                if not isinstance(raw, str) or not os.path.isabs(raw) or not os.path.isfile(raw):
                    raise Failure(f'Desktop upload file does not exist or is not a regular file: {raw}')
                uris.append(Path(raw).resolve().as_uri())
            xclip = shutil.which('xclip')
            if not xclip:
                raise Failure('Linux file upload requires xclip on an X11 session.')
            component = safe(node.get_component_iface)
            if component is not None:
                safe(component.grab_focus)
            self.x11.activate(app.pid, self.titled(window.node), self.bounds(window.node))
            if hasattr(self.x11, 'active'):
                until = min(now_ms() + 300, self.deadline or float('inf'))
                while not self.x11.active(target) and now_ms() < until:
                    time.sleep(0.03)
            self.check_deadline()
            uri_list = ('\r\n'.join(uris) + '\r\n').encode('utf-8')
            try:
                subprocess.run(
                    [xclip, '-selection', 'clipboard', '-t', 'text/uri-list', '-i'],
                    input=uri_list, check=True, timeout=3,
                    stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                )
            except (OSError, subprocess.SubprocessError) as error:
                raise Failure(f'Linux could not stage the selected files on the clipboard: {error}') from error
            self.check_deadline()
            self.x11.press(target, 'v', ['ctrl'])
            window.capture = None
            return {'uploaded': True, 'fileCount': len(paths), 'dispatchMode': 'clipboard'}

        def position(point):
            if isinstance(point, str):
                ocr = window.ocr_refs.get(point)
                if ocr is not None:
                    current = self.x11.geometry(target)
                    if (target.id, current) != (ocr['target_id'], ocr['geometry']):
                        window.ocr_refs.clear()
                        raise Failure('The Linux window moved or resized since the OCR snapshot. Run page_snapshot again.')
                    return ocr['x'], ocr['y']
                rect = self.bounds(self.reference(window, point))
                if rect is None:
                    raise Failure('The Linux control is not visible.')
                return rect[0] + rect[2] // 2, rect[1] + rect[3] // 2
            current = self.x11.geometry(target)
            if not isinstance(point, dict) or not window.capture or (target.id, current) != window.capture:
                raise Failure('Take a fresh screenshot of the target X11 window before using coordinates.')
            x, y = point.get('x'), point.get('y')
            if any(isinstance(value, bool) or not isinstance(value, (int, float)) or not math.isfinite(value) for value in (x, y)) or (
                    not 0 <= x < current[2] or not 0 <= y < current[3]):
                raise Failure('Supply a point inside the target X11 window.')
            return current[0] + int(x), current[1] + int(y)

        if cmd == 'hover':
            point = position(params['ref'] if params.get('ref') else params['point'])
            self.check_deadline()
            self.x11.hover(target, point)
            return {'hovered': True, 'dispatchMode': 'mouse'}
        if cmd == 'clickPoint':
            point = position(params['point'])
            button = params.get('button') or 'left'
            click_count = int(params.get('clickCount') or 1)
            modifiers = params.get('modifiers') or []
            force_mouse = bool(params.get('mouseOnly')) or button != 'left' or click_count > 1 or bool(modifiers)
            if not force_mouse and self.click_accessible_point(window, point):
                window.capture = None
                return {'clicked': True, 'dispatchMode': 'ax'}
            self.check_deadline()
            if button == 'left' and click_count == 1 and not modifiers and not hasattr(self.x11, 'click'):
                self.x11.drag(target, point, point, 0)
            else:
                self.x11.click(target, point, button=button, click_count=click_count, modifiers=modifiers)
            window.capture = None
            return {'clicked': True, 'dispatchMode': 'mouse',
                    **({'button': button} if button != 'left' else {}),
                    **({'clickCount': click_count} if click_count != 1 else {})}
        start, end = position(params['from']), position(params['to'])
        self.check_deadline()
        self.x11.drag(target, start, end, params['durationMs'])
        window.capture = None
        return {'dragged': True, 'dispatchMode': 'mouse'}


class SessionState:
    """Lazy session hydrator that invokes Atspi.init() at most once after a session exists."""

    def __init__(self, load_atspi, open_x11, hydrate=hydrate_graphical_session_env, clock=now_ms):
        self.load_atspi = load_atspi
        self.open_x11 = open_x11
        self.hydrate = hydrate
        self.clock = clock
        self.atspi_attempted = False
        self.atspi_error = None
        self.last_probe_ms = -10_000

    def probe_atspi(self):
        if self.atspi_attempted:
            return None, self.atspi_error
        if not has_graphical_display() and not os.environ.get('DBUS_SESSION_BUS_ADDRESS'):
            return None, 'Start Mearl in the logged-in Linux desktop with its D-Bus and AT-SPI sessions available.'
        self.atspi_attempted = True
        try:
            atspi = self.load_atspi()
            if atspi.init() not in (0, 1):
                raise RuntimeError('AT-SPI could not initialize')
            atspi.set_timeout(1200, 4000)
            self.atspi_error = None
            return atspi, None
        except (ImportError, ValueError):
            self.atspi_error = 'Install the AT-SPI 2.0 introspection package to attach to Linux Apps.'
            return None, self.atspi_error
        except remote_errors:
            self.atspi_error = 'Start Mearl in the logged-in Linux desktop with its D-Bus and AT-SPI sessions available.'
            return None, self.atspi_error

    def refresh(self, target):
        now = self.clock()
        if not has_graphical_display() and now - self.last_probe_ms >= 1000:
            self.last_probe_ms = now
            self.hydrate()
        if target.ax is None and not self.atspi_attempted:
            target.ax, target.atspi_error = self.probe_atspi()
        if target.x11 is None and has_graphical_display():
            target.x11 = self.open_x11()


def main():
    global remote_errors
    desktop = None
    failure = None
    hydrate_graphical_session_env()
    try:
        import gi
        from gi.repository import Gio, GLib
        remote_errors += (GLib.Error,)
    except (ImportError, ValueError):
        failure = 'Install the system Python GObject bindings.'
    if not failure:
        try:
            gi.require_version('GioUnix', '2.0')
            from gi.repository import GioUnix
            desktop_entry = GioUnix.DesktopAppInfo
        except (ImportError, ValueError):
            desktop_entry = getattr(Gio, 'DesktopAppInfo', None)
        launchers = DesktopLaunchers(Gio, GLib, desktop_entry) if desktop_entry is not None else None

        def load_atspi():
            gi.require_version('Atspi', '2.0')
            from gi.repository import Atspi
            return Atspi

        session = SessionState(load_atspi, X11.open)
        atspi, atspi_error = session.probe_atspi()
        desktop = Desktop(atspi, X11.open(), context=GLib.MainContext.default(), launchers=launchers,
                          atspi_error=atspi_error, refresh_session=session.refresh)
    for line in sys.stdin:
        try:
            request = json.loads(line)
            identifier = request['id']
        except (ValueError, KeyError, TypeError):
            continue
        try:
            if failure:
                raise Failure(failure)
            result = desktop.perform(request.get('command'), request.get('params', {}), request.get('deadline'))
            reply = {'id': identifier, 'result': result}
        except Failure as error:
            reply = {'id': identifier, 'error': str(error), 'precondition': error.precondition}
        except Exception as error:
            reply = {'id': identifier, 'error': f'The Linux helper could not confirm the operation: {error}'}
        print(json.dumps(reply, ensure_ascii=True, allow_nan=False), flush=True)


if __name__ == '__main__':
    main()
