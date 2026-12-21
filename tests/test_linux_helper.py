import os
import struct
import sys
import tempfile
import unittest
import zlib
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'native'))
from linux_helper import (
    Desktop,
    DesktopLaunchers,
    Failure,
    SessionState,
    Window,
    dedupe_ocr_items,
    discover_graphical_session_env,
    hydrate_graphical_session_env,
    is_ephemeral_tmp_subdir,
    parse_systemd_environment,
    parse_tesseract_tsv,
    read_desktop_process_environment,
    read_systemd_user_environment,
    sanitize_launch_env,
    should_run_ocr,
)
from linux_x11 import X11, png_image


class Node:
    def __init__(self, role, name='', *, pid=None, value='', states=None, actions=()):
        self.role, self.name, self.pid, self.value = role, name, pid, value
        self.states = {'ENABLED', 'SENSITIVE', 'SHOWING'} if states is None else set(states)
        self.actions = tuple(actions)
        self.invoked = []
        self.children = []
        self.parent = None
        self.range = None

    def add(self, *children):
        self.children.extend(children)
        for child in children:
            child.parent = self

    def get_child_count(self): return len(self.children)
    def get_child_at_index(self, index): return self.children[index]
    def get_parent(self): return self.parent
    def get_process_id(self): return self.pid
    def get_role_name(self): return self.role
    def get_name(self): return self.name
    def get_description(self): return ''
    def get_state_set(self): return SimpleNamespace(contains=self.states.__contains__)
    def get_action_iface(self): return self if self.actions else None
    def get_n_actions(self): return len(self.actions)
    def get_action_name(self, index): return self.actions[index]
    def do_action(self, index): self.invoked.append(self.actions[index]); return True
    def get_editable_text_iface(self): return self if self.role == 'password text' or 'EDITABLE' in self.states else None
    def get_text_iface(self): return self if self.role in ('entry', 'text', 'password text') else None
    def get_character_count(self): return len(self.value)
    def read_text(self, start, end):
        if self.role == 'password text':
            raise AssertionError('AT-SPI password text must not be read')
        return self.value[start:end]
    def set_text_contents(self, text): self.value = text; return True
    def insert_text(self, position, text, length):
        self.value = self.value[:position] + text.encode('utf-8')[:length].decode('utf-8') + self.value[position:]
        return True
    def get_value_iface(self): return self if self.range else None
    def get_minimum_value(self): return self.range[0]
    def get_maximum_value(self): return self.range[1]
    def get_current_value(self): return self.range[2]
    def set_current_value(self, value): self.range[2] = value; return True


class States:
    def __getattr__(self, name):
        return name


def all_refs(node):
    yield node['name'], node['ref']
    for child in node['children']:
        yield from all_refs(child)


class LinuxHelperTests(unittest.TestCase):
    def setUp(self):
        self.root = Node('desktop')
        self.app = Node('application', 'Example', pid=501)
        self.other = Node('application', 'Other', pid=502)
        self.window = Node('frame', 'Example', states={'ACTIVE', 'SHOWING'})
        self.button = Node('push button', 'Open', actions=['click'])
        self.field = Node('text', 'Search', value='初始', states={'ENABLED', 'SENSITIVE', 'SHOWING', 'EDITABLE'})
        self.password = Node('password text', 'Password', value='private-value')
        self.pane = Node('scroll pane', 'Results')
        self.bar = Node('scroll bar', 'Vertical', states={'VERTICAL', 'ENABLED'})
        self.bar.range = [0, 100, 30]
        self.root.add(self.app, self.other)
        self.app.add(self.window)
        self.window.add(self.button, self.field, self.password, self.pane)
        self.pane.add(self.bar)
        self.identities = {501: 'start-one', 502: 'start-two'}
        ax = SimpleNamespace(get_desktop=lambda _: self.root, StateType=States(), CoordType=SimpleNamespace(SCREEN=0),
                             Text=SimpleNamespace(get_text=Node.read_text))
        self.desktop = Desktop(ax, start=self.identities.get, executable=lambda _: '/usr/bin/fixture',
                               name=lambda _: 'fixture')

    def attached(self):
        entry = self.desktop.perform('open', {'appId': 'pid:501', 'operation': 'attach'})
        tab = self.desktop.perform('windows', entry)['tabs'][0]
        return {**entry, 'tabId': tab['tabId']}

    def snapshot(self, params, limit=100):
        return self.desktop.perform('snapshot', {**params, 'maxNodes': limit, 'depth': 10})

    def test_background_refs_typing_scroll_wait_and_password(self):
        params = self.attached()
        self.assertFalse(params['screenshot'])
        self.assertFalse(params['owned'])
        self.assertEqual(params['unavailable'], ['page_press', 'page_drag', 'page_hover', 'page_upload'])
        tree = self.snapshot(params)['tree']
        self.assertNotIn('private-value', str(tree))
        self.assertEqual(next(child for child in tree['children'] if child['name'] == 'Search')['role'], 'textbox')
        refs = dict(all_refs(tree))
        result = self.desktop.perform('click', {**params, 'ref': refs['Open']})
        self.assertEqual(result['dispatchMode'], 'ax')
        self.assertEqual(self.button.invoked, ['click'])
        self.desktop.perform('type', {**params, 'ref': refs['Search'], 'text': '你好🙂'})
        self.assertEqual(self.field.value, '初始你好🙂')
        self.desktop.perform('type', {**params, 'ref': refs['Search'], 'text': '新', 'clearFirst': True})
        self.assertTrue(self.desktop.perform('matches', {**params, 'text': '新', 'state': 'visible', 'exact': True}))
        self.desktop.perform('scroll', {**params, 'ref': refs['Results'], 'direction': 'bottom', 'distance': 400})
        self.assertEqual(self.bar.range[2], 100)

    def test_ref_invalidation_window_scope_and_pid_reuse(self):
        params = self.attached()
        tree = self.snapshot(params)['tree']
        old = dict(all_refs(tree))['Open']
        tree = self.snapshot(params, limit=2)
        self.assertTrue(tree['truncated'])
        with self.assertRaisesRegex(Failure, 'fresh page_snapshot'):
            self.desktop.perform('click', {**params, 'ref': old})
        current = dict(all_refs(tree['tree']))['Open']
        self.other.add(self.button)
        with self.assertRaisesRegex(Failure, 'fresh page_snapshot'):
            self.desktop.perform('click', {**params, 'ref': current})
        self.identities[501] = 'reused'
        self.assertEqual(self.desktop.perform('alive', {'apps': [params]}), [])
        with self.assertRaisesRegex(Failure, 'no longer attached'):
            self.desktop.perform('windows', params)

    def test_snapshot_warns_for_frame_only_but_not_a_node_limit(self):
        params = self.attached()
        limited = self.snapshot(params, limit=1)
        self.assertTrue(limited['truncated'])
        self.assertNotIn('warnings', limited)

        self.window.children.clear()
        result = self.snapshot(params)
        self.assertEqual(result['tree']['name'], 'Example')
        self.assertFalse(result['truncated'])
        self.assertIn('only the window frame', result['warnings'][0])

    def test_close_must_be_graceful_and_owned(self):
        params = self.attached()
        with self.assertRaisesRegex(Failure, 'Use detach'):
            self.desktop.perform('close', params)
        self.window.actions = ('close',)
        def close(_):
            self.app.children.clear()
            return True
        self.window.do_action = close
        self.assertEqual(self.desktop.perform('closeWindow', params), {'closed': True})

    def test_launch_checks_process_identity_and_never_uses_a_shell(self):
        self.root.children = [self.other]
        args = []
        def launch(argv, **options):
            args.append((argv, options))
            self.root.add(self.app)
            return SimpleNamespace(pid=501, poll=lambda: None)
        self.desktop.launch_process = launch
        with patch('linux_helper.shutil.which', return_value='/usr/bin/fixture'), patch('linux_helper.os.path.isfile', return_value=True):
            result = self.desktop.perform('open', {'appId': 'unique-app'})
        self.assertTrue(result['owned'])
        self.assertEqual(args[0][0], ['/usr/bin/fixture'])
        self.assertNotIn('shell', args[0][1])

    def test_desktop_entry_launch_and_atspi_attachment_are_independent(self):
        self.root.children = [self.other]
        calls = []
        entry = SimpleNamespace(get_display_name=lambda: 'Example Launcher')
        def launch(selected, background, started):
            calls.append((selected, background))
            started(501)
        self.desktop.launchers = SimpleNamespace(entry=lambda _: entry, launch=launch)
        clock = [1000]
        def pass_confirmation_window(_delay):
            clock[0] += 6001
        with (patch.dict(os.environ, {'WAYLAND_DISPLAY': 'wayland-0'}),
              patch('linux_helper.now_ms', side_effect=lambda: clock[0]),
              patch('linux_helper.time.sleep', side_effect=pass_confirmation_window)):
            result = self.desktop.perform('open', {'appId': 'example.desktop', 'background': False})
        self.assertEqual(calls, [(entry, False)])
        self.assertEqual(result['title'], 'Example Launcher')
        self.assertEqual(result['pid'], 501)
        self.assertIn('could not attach with AT-SPI', result['accessibilityMessage'])
        self.assertTrue(result['owned'])
        self.assertEqual(self.desktop.perform('alive', {'apps': [result]}), [501])
        with self.assertRaisesRegex(Failure, 'no AT-SPI attachment'):
            self.desktop.perform('windows', result)

        self.root.add(self.app)
        attached = self.desktop.perform('open', {'appId': 'pid:501', 'operation': 'attach'})
        self.assertEqual(attached['pid'], result['pid'])
        self.assertTrue(attached['owned'])
        self.assertNotIn('accessibilityMessage', attached)
        self.assertEqual(len(self.desktop.perform('windows', attached)['tabs']), 1)

    def test_desktop_entry_dispatch_without_a_live_pid_is_uncertain(self):
        def launch(_entry, _background, started):
            started(501)
            self.identities[501] = 'pid-reused'
        entry = SimpleNamespace(get_display_name=lambda: 'Example Launcher')
        self.desktop.launchers = SimpleNamespace(entry=lambda _: entry, launch=launch)
        with patch.dict(os.environ, {'DISPLAY': ':99'}):
            with self.assertRaisesRegex(Failure, 'request was sent') as error:
                self.desktop.perform('open', {'appId': 'example.desktop'})
        self.assertFalse(error.exception.precondition)
        self.assertEqual(self.desktop.apps, {})

    def test_wayland_never_uses_the_xwayland_display_for_input(self):
        with patch.dict(os.environ, {'WAYLAND_DISPLAY': 'wayland-0', 'DISPLAY': ':0'}):
            self.assertIsNone(X11.open())
        with self.assertRaisesRegex(Failure, 'require an X11 session'):
            self.desktop.perform('screenshot', self.attached())

    def test_coordinate_auto_click_stays_inside_the_snapshotted_window(self):
        params = self.attached()
        target = SimpleNamespace(id=9)
        geometry = (12, 15, 100, 100)
        calls = []
        self.desktop.x11 = SimpleNamespace(target=lambda *_: target, geometry=lambda _: geometry,
                                           drag=lambda *args: calls.append(args))
        window = self.desktop.apps[params['pid']].windows[params['tabId']]
        self.button.get_component_iface = lambda: None
        self.window.get_component_iface = lambda: SimpleNamespace(
            get_accessible_at_point=lambda *_: self.button,
            get_extents=lambda _: None,
        )
        window.capture = (target.id, geometry)
        point = {**params, 'point': {'x': 10, 'y': 20}}
        self.assertEqual(self.desktop.perform('clickPoint', point)['dispatchMode'], 'ax')
        self.assertFalse(calls)
        with self.assertRaisesRegex(Failure, 'fresh screenshot'):
            self.desktop.perform('clickPoint', point)
        window.capture = (target.id, geometry)
        self.other.add(self.button)
        self.assertEqual(self.desktop.perform('clickPoint', point)['dispatchMode'], 'mouse')
        self.assertEqual(self.button.invoked, ['click'])
        self.assertEqual(calls, [(target, (22, 35), (22, 35), 0)])

    def test_upload_stages_uri_list_focuses_control_and_pastes(self):
        with patch('linux_helper.shutil.which', return_value=None):
            self.desktop.x11 = SimpleNamespace(input_available=True, capture_available=False)
            self.assertEqual(self.attached()['unavailable'], ['page_upload'])

        focused = []
        activated = []
        pressed = []
        clipboard_calls = []
        target = SimpleNamespace(id=11)
        self.window.get_component_iface = lambda: None
        self.field.get_component_iface = lambda: SimpleNamespace(grab_focus=lambda: focused.append(True) or True)
        self.desktop.x11 = SimpleNamespace(
            input_available=True,
            capture_available=False,
            target=lambda *_: target,
            activate=lambda *args: activated.append(args),
            press=lambda *args: pressed.append(args),
        )
        with tempfile.TemporaryDirectory() as tmp:
            sample = Path(tmp) / 'mobile ok.png'
            sample.write_bytes(b'\x89PNG\r\n\x1a\n')
            with (patch('linux_helper.shutil.which', return_value='/usr/bin/xclip'),
                  patch('linux_helper.subprocess.run', side_effect=lambda argv, **kw: clipboard_calls.append((argv, kw['input'])))):
                params = self.attached()
                self.assertEqual(params['unavailable'], [])
                refs = dict(all_refs(self.snapshot(params)['tree']))
                result = self.desktop.perform('upload', {**params, 'ref': refs['Search'], 'filePaths': [str(sample)]})
        self.assertEqual(result, {'uploaded': True, 'fileCount': 1, 'dispatchMode': 'clipboard'})
        self.assertEqual(focused, [True])
        self.assertEqual(len(activated), 1)
        self.assertEqual(pressed, [(target, 'v', ['ctrl'])])
        self.assertEqual(clipboard_calls[0][0], ['/usr/bin/xclip', '-selection', 'clipboard', '-t', 'text/uri-list', '-i'])
        self.assertEqual(clipboard_calls[0][1], f'{sample.resolve().as_uri()}\r\n'.encode('utf-8'))


class X11Tests(unittest.TestCase):
    def test_target_distinguishes_missing_and_ambiguous_matches(self):
        native = X11.__new__(X11)
        native.root = 0
        native.atom = SimpleNamespace(WINDOW=1, CARDINAL=2)
        native.display = SimpleNamespace(create_resource_object=lambda _, xid: xid)
        native.name = lambda name: name
        native.errors = SimpleNamespace(XError=RuntimeError)
        windows = {}

        def read_property(window, name, _type):
            if name == '_NET_CLIENT_LIST':
                return list(windows)
            owner, title, _ = windows[window]
            return (owner,) if name == '_NET_WM_PID' else title.encode()

        native.property = read_property
        native.geometry = lambda window: windows[window][2]
        bounds = (10, 20, 320, 200)
        other_bounds = (50, 60, 320, 200)
        cases = [
            ({}, 'did not list any client windows'),
            ({1: (502, 'Example', bounds)}, 'No X11 client window reports PID 501'),
            ({1: (501, 'Other', other_bounds)}, 'matched the AT-SPI title or bounds'),
            ({1: (501, 'Example', other_bounds), 2: (501, 'Other', bounds)}, 'Multiple X11 client windows'),
        ]
        for client_windows, message in cases:
            with self.subTest(message=message):
                windows.clear()
                windows.update(client_windows)
                with self.assertRaisesRegex(Failure, message) as failure:
                    native.target(501, 'Example', bounds)
                self.assertTrue(failure.exception.precondition)

        windows[3] = (501, 'Example', bounds)
        self.assertEqual(native.target(501, 'Example', bounds), 3)

    def test_pixel_conversion_uses_drawable_rgb_channels(self):
        raw = bytes.fromhex('302010ff607050ff')
        png = png_image(raw, 2, 1, 32, 32, True, (0xff0000, 0xff00, 0xff))
        self.assertEqual(png[:8], bytes.fromhex('89504e470d0a1a0a'))
        self.assertEqual(struct.unpack('>II', png[16:24]), (2, 1))
        length = struct.unpack('>I', png[33:37])[0]
        self.assertEqual(zlib.decompress(png[41:41 + length]), bytes.fromhex('00102030507060'))

    def test_drag_releases_the_mouse_on_focus_loss(self):
        target = object()
        native = X11.__new__(X11)
        events = []
        native.x = SimpleNamespace(Button1Mask=1, MotionNotify=6, ButtonPress=4, ButtonRelease=5)
        native.display = SimpleNamespace(sync=lambda: None)
        native.root = SimpleNamespace(query_pointer=lambda: SimpleNamespace(mask=0))
        native.input_available = True
        active = iter([True, True, False])
        native.active = lambda _: next(active)
        native.target_at = lambda *_: True
        native.xtest = SimpleNamespace(fake_input=lambda _display, event, *_args, **_kwargs: events.append(event))
        with self.assertRaisesRegex(Failure, 'lost focus'):
            native.drag(target, (5, 5), (20, 20), 1)
        self.assertEqual(events, [6, 4, 5])


class GraphicalSessionDiscoveryTests(unittest.TestCase):
    def test_parse_systemd_environment_extracts_graphical_and_proxy_vars(self):
        output = '\n'.join([
            'DISPLAY=:1',
            'XAUTHORITY=/tmp/xauth_demo',
            'DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/1000/bus"',
            "LANG=$'zh_CN.UTF-8'",
            'http_proxy=http://127.0.0.1:3127',
            'SECRET_TOKEN=must-be-ignored',
            'TMPDIR=/tmp/custom',
        ])
        parsed = parse_systemd_environment(output)
        self.assertEqual(parsed, {
            'DISPLAY': ':1',
            'XAUTHORITY': '/tmp/xauth_demo',
            'DBUS_SESSION_BUS_ADDRESS': 'unix:path=/run/user/1000/bus',
            'LANG': 'zh_CN.UTF-8',
            'http_proxy': 'http://127.0.0.1:3127',
        })

    def test_read_systemd_user_environment_carries_forward_probed_runtime_and_handles_errors(self):
        import socket as sockmod
        with tempfile.TemporaryDirectory() as runtime_dir:
            os.chmod(runtime_dir, 0o700)
            bus_path = os.path.join(runtime_dir, 'bus')
            srv = sockmod.socket(sockmod.AF_UNIX, sockmod.SOCK_STREAM)
            srv.bind(bus_path)
            try:
                seen_env = {}

                def ok_runner(_cmd, **kwargs):
                    seen_env.update(kwargs['env'])
                    return SimpleNamespace(returncode=0, stdout='DISPLAY=:1\nXAUTHORITY=/tmp/xauth_demo\n')

                uid = os.getuid()
                real_lstat = os.lstat
                with patch('linux_helper.os.lstat', side_effect=lambda p: real_lstat(runtime_dir) if p == f'/run/user/{uid}' else real_lstat(bus_path) if p == f'/run/user/{uid}/bus' else real_lstat(p)):
                    parsed = read_systemd_user_environment({}, runner=ok_runner, uid=uid)
                self.assertEqual(seen_env['XDG_RUNTIME_DIR'], f'/run/user/{uid}')
                self.assertEqual(seen_env['DBUS_SESSION_BUS_ADDRESS'], f'unix:path=/run/user/{uid}/bus')
                self.assertEqual(parsed['DISPLAY'], ':1')
                self.assertEqual(parsed['XDG_RUNTIME_DIR'], f'/run/user/{uid}')
                self.assertEqual(parsed['DBUS_SESSION_BUS_ADDRESS'], f'unix:path=/run/user/{uid}/bus')

                self.assertEqual(
                    read_systemd_user_environment({}, runner=lambda *_a, **_k: SimpleNamespace(returncode=1, stdout=''), uid=uid),
                    {},
                )
                self.assertEqual(
                    read_systemd_user_environment({}, runner=lambda *_a, **_k: (_ for _ in ()).throw(OSError('no systemctl')), uid=uid),
                    {},
                )
            finally:
                srv.close()

    def test_discovery_preserves_existing_display_and_falls_back_to_proc(self):
        existing = {'DISPLAY': ':99'}
        self.assertEqual(
            discover_graphical_session_env(
                existing,
                systemd_reader=lambda _env: {'DISPLAY': ':1'},
                proc_reader=lambda: {'DISPLAY': ':2'},
            ),
            {},
        )

        with tempfile.TemporaryDirectory() as proc_dir:
            non_desktop = Path(proc_dir) / '1000'
            non_desktop.mkdir()
            (non_desktop / 'comm').write_text('bash\n', encoding='utf-8')
            (non_desktop / 'environ').write_bytes(b'DISPLAY=:9\0')

            no_display = Path(proc_dir) / '2000'
            no_display.mkdir()
            (no_display / 'comm').write_text('gnome-shell\n', encoding='utf-8')
            (no_display / 'environ').write_bytes(b'LANG=C.UTF-8\0')

            pid_dir = Path(proc_dir) / '4242'
            pid_dir.mkdir()
            (pid_dir / 'comm').write_text('gnome-shell\n', encoding='utf-8')
            (pid_dir / 'environ').write_bytes(
                b'DISPLAY=:1\0XAUTHORITY=/tmp/xauth_test\0DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1000/bus\0IGNORED=1\0',
            )
            self.assertEqual(read_desktop_process_environment(proc_dir, uid=os.getuid() + 1), {})
            discovered = discover_graphical_session_env(
                {},
                systemd_reader=lambda _env: {},
                proc_reader=lambda: read_desktop_process_environment(proc_dir, uid=os.getuid()),
            )
            self.assertEqual(discovered, {
                'DISPLAY': ':1',
                'XAUTHORITY': '/tmp/xauth_test',
                'DBUS_SESSION_BUS_ADDRESS': 'unix:path=/run/user/1000/bus',
            })

        target = {'LANG': 'C.UTF-8'}
        hydrate_graphical_session_env(target, discover=lambda _env: {'DISPLAY': ':1', 'LANG': 'zh_CN.UTF-8'})
        self.assertEqual(target, {'LANG': 'C.UTF-8', 'DISPLAY': ':1'})

    def test_sanitize_launch_env_strips_ephemeral_tmp_subdirs(self):
        self.assertFalse(is_ephemeral_tmp_subdir(None))
        self.assertFalse(is_ephemeral_tmp_subdir(''))
        self.assertFalse(is_ephemeral_tmp_subdir('/tmp'))
        self.assertFalse(is_ephemeral_tmp_subdir('/tmp2/task-dir'))
        with tempfile.TemporaryDirectory(prefix='mearl-task-tmp-', dir='/tmp') as ephemeral:
            self.assertTrue(is_ephemeral_tmp_subdir(ephemeral))
            cleaned = sanitize_launch_env({
                'DISPLAY': ':1',
                'TMPDIR': ephemeral,
                'TEMP': ephemeral,
                'TMP': '/tmp',
            })
            self.assertEqual(cleaned['DISPLAY'], ':1')
            self.assertNotIn('TMPDIR', cleaned)
            self.assertNotIn('TEMP', cleaned)
            self.assertEqual(cleaned['TMP'], '/tmp')

    def test_executable_launch_hydrates_session_and_strips_ephemeral_tmpdir(self):
        identities = {501: 'start-one'}
        root = Node('desktop')
        app = Node('application', 'Fixture', pid=501)
        root.add(app)
        ax = SimpleNamespace(get_desktop=lambda _: root, StateType=States(), CoordType=SimpleNamespace(SCREEN=0))
        captured_env = {}

        def fake_launch(argv, **kwargs):
            captured_env.update(kwargs['env'])
            return SimpleNamespace(pid=501, poll=lambda: None)

        desktop = Desktop(
            ax,
            start=identities.get,
            executable=lambda _: '/usr/bin/fixture',
            name=lambda _: 'fixture',
            launch=fake_launch,
            refresh_session=lambda _target: os.environ.setdefault('DISPLAY', ':1'),
        )
        with tempfile.TemporaryDirectory(prefix='mearl-task-tmp-', dir='/tmp') as ephemeral:
            with (patch.dict(os.environ, {'TMPDIR': ephemeral}, clear=True),
                  patch('linux_helper.shutil.which', return_value='/usr/bin/fixture'),
                  patch('linux_helper.os.path.isfile', return_value=True)):
                root.children.clear()
                result = desktop.perform('open', {'appId': 'fixture'})
        self.assertEqual(result['pid'], 501)
        self.assertEqual(captured_env.get('DISPLAY'), ':1')
        self.assertNotIn('TMPDIR', captured_env)

    def test_session_state_never_retries_failed_atspi_init_and_defers_until_session_exists(self):
        init_calls = []

        class FailingAtspi:
            @staticmethod
            def init():
                init_calls.append('init')
                return 2

            @staticmethod
            def set_timeout(*_args):
                pass

        clock = [1000]
        hydrated = [False]

        def hydrate():
            if hydrated[0]:
                os.environ['DISPLAY'] = ':1'

        state = SessionState(lambda: FailingAtspi, lambda: None, hydrate=hydrate, clock=lambda: clock[0])
        with patch.dict(os.environ, {}, clear=True):
            # Without a graphical/D-Bus session, Atspi.init must not be invoked yet.
            ax, err = state.probe_atspi()
            self.assertIsNone(ax)
            self.assertIn('AT-SPI', err)
            self.assertEqual(init_calls, [])

            # Once a graphical session appears, Atspi.init runs once and never retries after failure.
            hydrated[0] = True
            clock[0] = 5000
            target = SimpleNamespace(ax=None, x11=None, atspi_error=err)
            state.refresh(target)
            self.assertIsNone(target.ax)
            self.assertEqual(init_calls, ['init'])

            clock[0] = 9000
            state.refresh(target)
            self.assertIsNone(target.ax)
            self.assertEqual(init_calls, ['init'])

    def test_desktop_launcher_populates_session_env_and_clears_ephemeral_tmpdir(self):
        set_calls = []
        unset_calls = []

        class FakeContext:
            def setenv(self, key, value):
                set_calls.append((key, value))

            def unsetenv(self, key):
                unset_calls.append(key)

        fake_gio = SimpleNamespace(AppLaunchContext=FakeContext)
        fake_glib = SimpleNamespace(
            SpawnFlags=SimpleNamespace(STDOUT_TO_DEV_NULL=1, STDERR_TO_DEV_NULL=2),
            Error=RuntimeError,
        )
        fake_entry_type = SimpleNamespace(
            get_boolean=lambda _entry, _key: False,
            launch_uris_as_manager=lambda _entry, _uris, _ctx, _flags, *_rest: True,
        )
        launchers = DesktopLaunchers(fake_gio, fake_glib, fake_entry_type)
        with tempfile.TemporaryDirectory(prefix='mearl-task-tmp-', dir='/tmp') as ephemeral:
            with patch.dict(os.environ, {'DISPLAY': ':1', 'XAUTHORITY': '/tmp/xauth', 'TMPDIR': ephemeral}, clear=True):
                launchers.launch(object(), True, lambda _pid: None)
        self.assertIn(('DISPLAY', ':1'), set_calls)
        self.assertIn(('XAUTHORITY', '/tmp/xauth'), set_calls)
        self.assertIn('TMPDIR', unset_calls)
        self.assertIn('XDG_ACTIVATION_TOKEN', unset_calls)

    def test_desktop_refreshes_session_lazily_before_launching_entry(self):
        entry = SimpleNamespace(get_display_name=lambda: 'Example Launcher')
        identities = {501: 'start-one'}
        root = Node('desktop')
        app = Node('application', 'Example', pid=501)
        root.add(app)
        ax = SimpleNamespace(get_desktop=lambda _: root, StateType=States(), CoordType=SimpleNamespace(SCREEN=0))
        refreshed = []

        def refresh(target):
            refreshed.append(True)
            os.environ['DISPLAY'] = ':1'
            target.ax = ax
            target.atspi_error = None

        desktop = Desktop(
            None,
            start=identities.get,
            launchers=SimpleNamespace(entry=lambda _: entry, launch=lambda _e, _bg, started: started(501)),
            atspi_error='unavailable before session',
            refresh_session=refresh,
        )
        with patch.dict(os.environ, {}, clear=True):
            result = desktop.perform('open', {'appId': 'example.desktop'})
        self.assertEqual(refreshed, [True])
        self.assertEqual(result['pid'], 501)
        self.assertNotIn('accessibilityMessage', result)

    def test_ocr_helpers_parse_dedupe_and_trigger_policy(self):
        self.assertFalse(should_run_ocr('off', 1, 0, 500_000, True))
        self.assertTrue(should_run_ocr('always', 200, 100, 500_000, False))
        self.assertTrue(should_run_ocr('auto', 5, 2, 500_000, False))
        self.assertTrue(should_run_ocr('auto', 40, 20, 500_000, True))
        self.assertFalse(should_run_ocr('auto', 40, 20, 500_000, False))

        tsv = '\n'.join([
            'level\tpage_num\tblock_num\tpar_num\tline_num\tword_num\tleft\ttop\twidth\theight\tconf\ttext',
            '5\t1\t1\t1\t1\t1\t10\t20\t40\t16\t92\tSave',
            '5\t1\t1\t1\t1\t2\t55\t20\t50\t16\t88\tDraft',
            '5\t1\t1\t1\t2\t1\t12\t60\t80\t18\t95\tConfirm',
            '5\t1\t1\t1\t3\t1\t12\t90\t40\t18\t12\tNoise',
        ])
        parsed = parse_tesseract_tsv(tsv)
        self.assertEqual(len(parsed), 2)
        self.assertEqual(parsed[0][0], 'Save Draft')
        self.assertEqual(parsed[1][0], 'Confirm')

        # Window at (100, 200, 800, 600); "Save Draft" center = (157, 228) covered by AX rect
        filtered = dedupe_ocr_items(parsed, (100, 200, 800, 600), [(105, 215, 110, 30)])
        self.assertEqual(len(filtered), 1)
        self.assertEqual(filtered[0][0], 'Confirm')
        self.assertEqual((filtered[0][1], filtered[0][2]), (152, 269))

    def test_ocr_ref_click_drag_and_stale_window_guard(self):
        root = Node('desktop')
        app = Node('application', 'CanvasApp', pid=601)
        win = Node('frame', 'Canvas')
        app.add(win)
        root.add(app)
        ax = SimpleNamespace(get_desktop=lambda _: root, StateType=States(), CoordType=SimpleNamespace(SCREEN=0))
        drags = []
        current_geom = [(10, 20, 800, 600)]
        x11 = SimpleNamespace(
            capture_available=True,
            target=lambda pid, title, bounds: SimpleNamespace(id=77),
            geometry=lambda target: current_geom[0],
            drag=lambda target, p1, p2, dur: drags.append((target.id, p1, p2, dur)),
        )
        desktop = Desktop(ax, x11=x11, start=lambda pid: 's1')
        window = Window(1, win)
        window.ocr_refs['@e99'] = {'target_id': 77, 'geometry': (10, 20, 800, 600), 'x': 220, 'y': 140, 'text': 'Submit'}

        res = desktop.click(window, {'pid': 601, 'ref': '@e99'})
        self.assertEqual(res, {'clicked': True, 'target': '@e99', 'dispatchMode': 'mouse', 'via': 'ocr'})
        self.assertEqual(drags, [(77, (220, 140), (220, 140), 0)])

        with self.assertRaisesRegex(Failure, 'OCR references support page_click, page_hover, and page_drag'):
            desktop.type_into(window, {'ref': '@e99', 'text': 'hello'})

        # Window moved -> stale OCR ref rejected
        current_geom[0] = (50, 60, 800, 600)
        with self.assertRaisesRegex(Failure, 'moved or resized'):
            desktop.click(window, {'pid': 601, 'ref': '@e99'})
        self.assertEqual(window.ocr_refs, {})

    def test_hover_right_double_click_focus_type_and_horizontal_scroll(self):
        root = Node('desktop frame', 'desktop')
        app = Node('application', 'Editor', pid=701)
        win = Node('frame', 'Doc')
        pane = Node('scroll pane', 'Canvas')
        hbar = Node('scroll bar', 'HScroll', states={'ENABLED', 'SENSITIVE', 'SHOWING', 'HORIZONTAL'})
        hbar.range = [0.0, 100.0, 20.0]
        field = Node('text', 'Input', states={'ENABLED', 'SENSITIVE', 'SHOWING', 'EDITABLE', 'FOCUSED'}, value='abc')
        pane.add(hbar)
        win.add(pane, field)
        app.add(win)
        root.add(app)
        ax = SimpleNamespace(get_desktop=lambda _: root, StateType=States(), CoordType=SimpleNamespace(SCREEN=0))
        events = []
        geom = (0, 0, 800, 600)
        target = SimpleNamespace(id=88)
        x11 = SimpleNamespace(
            input_available=True,
            capture_available=True,
            target=lambda *_: target,
            geometry=lambda _: geom,
            hover=lambda win_t, pt: events.append(('hover', win_t.id, pt)),
            click=lambda win_t, pt, button='left', click_count=1, modifiers=(): events.append(
                ('click', win_t.id, pt, button, click_count, list(modifiers))
            ),
        )
        desktop = Desktop(ax, x11=x11, start=lambda pid: 's1')
        window = Window(1, win)
        window.capture = (target.id, geom)
        window.ocr_refs['@e10'] = {'target_id': 88, 'geometry': geom, 'x': 120, 'y': 90, 'text': 'Item'}

        # Hover OCR ref
        self.assertEqual(desktop.x11_action('hover', SimpleNamespace(pid=701), window, {'ref': '@e10'}),
                         {'hovered': True, 'dispatchMode': 'mouse'})
        # Right double-click with Shift modifier on OCR ref
        res = desktop.click(window, {'pid': 701, 'ref': '@e10', 'button': 'right', 'clickCount': 2, 'modifiers': ['Shift']})
        self.assertEqual(res, {'clicked': True, 'target': '@e10', 'dispatchMode': 'mouse', 'via': 'ocr', 'button': 'right', 'clickCount': 2})
        self.assertEqual(events, [
            ('hover', 88, (120, 90)),
            ('click', 88, (120, 90), 'right', 2, ['Shift']),
        ])

        # :focus typing
        typed = desktop.type_into(window, {'ref': ':focus', 'text': 'def', 'clearFirst': False})
        self.assertEqual(typed, {'typed': True, 'textLength': 3})
        self.assertEqual(field.value, 'abcdef')

        # Horizontal scroll
        scrolled = desktop.scroll(window, {'direction': 'right', 'distance': 480})
        self.assertEqual(scrolled, {'scrolled': True, 'direction': 'right'})
        self.assertAlmostEqual(hbar.range[2], 40.0)
