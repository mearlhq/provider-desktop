import base64
import os
import struct
import time
import zlib


class Failure(Exception):
    def __init__(self, message, precondition=True):
        super().__init__(message)
        self.precondition = precondition


def chunk(kind, data):
    return struct.pack('>I', len(data)) + kind + data + struct.pack('>I', zlib.crc32(kind + data))


def png_image(data, width, height, bits, pad, little_endian, masks):
    if bits not in (16, 24, 32) or pad not in (8, 16, 32):
        raise Failure('This X11 window pixel format is unsupported.')
    stride = ((width * bits + pad - 1) // pad) * pad // 8
    if len(data) < stride * height:
        raise Failure('This X11 window pixel format is unsupported.')
    step = bits // 8
    fast_rgb = masks == (0xff0000, 0xff00, 0xff) and step >= 3
    if not fast_rgb:
        if any(mask == 0 for mask in masks):
            raise Failure('This X11 visual does not supply RGB color masks.')
        shifts = [(mask & -mask).bit_length() - 1 for mask in masks]
    compressor = zlib.compressobj(3)
    parts = []
    for y in range(height):
        source = data[y * stride:y * stride + width * step]
        row = bytearray(width * 3 + 1)
        if fast_rgb:
            offsets = (2, 1, 0) if little_endian else (step - 3, step - 2, step - 1)
            for i, offset in enumerate(offsets):
                row[i + 1::3] = source[offset::step]
        else:
            for x in range(width):
                pixel = int.from_bytes(source[x * step:x * step + step], 'little' if little_endian else 'big')
                for channel, (mask, shift) in enumerate(zip(masks, shifts)):
                    row[x * 3 + channel + 1] = ((pixel & mask) >> shift) * 255 // (mask >> shift)
        parts.append(compressor.compress(row))
    parts.append(compressor.flush())
    header = struct.pack('>IIBBBBB', width, height, 8, 2, 0, 0, 0)
    return b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', header) + chunk(b'IDAT', b''.join(parts)) + chunk(b'IEND', b'')


class X11:
    @staticmethod
    def open():
        if not os.environ.get('DISPLAY') or os.environ.get('WAYLAND_DISPLAY') or (
                os.environ.get('XDG_SESSION_TYPE', '').lower() == 'wayland'):
            return None
        try:
            from Xlib import X, Xatom, XK, display, error
            from Xlib.ext import composite, xtest
            from Xlib.protocol import event
        except ImportError:
            return None
        try:
            return X11(display.Display(), X, Xatom, XK, error, event, composite, xtest)
        except (error.DisplayError, error.XError, OSError):
            return None

    def __init__(self, display, x, atom, keys, errors, events, composite, xtest):
        self.display = display
        self.root = display.screen().root
        self.x = x
        self.atom = atom
        self.keys = keys
        self.errors = errors
        self.events = events
        self.composite = composite
        self.xtest = xtest
        self.atoms = {}
        self.input_available = display.has_extension('XTEST')
        self.capture_available = False
        if display.has_extension('Composite'):
            version = display.composite_query_version()
            self.capture_available = (version.major_version, version.minor_version) >= (0, 2)

    def name(self, name):
        if name not in self.atoms:
            self.atoms[name] = self.display.intern_atom(name)
        return self.atoms[name]

    def property(self, window, name, value_type):
        result = window.get_full_property(self.name(name), value_type, sizehint=4096)
        return result.value if result is not None else ()

    def geometry(self, window):
        geometry = window.get_geometry()
        translated = self.root.translate_coords(window, 0, 0)
        return translated.x, translated.y, geometry.width, geometry.height

    def target(self, pid, title, bounds):
        clients = self.property(self.root, '_NET_CLIENT_LIST', self.atom.WINDOW)[:4096]
        if not clients:
            raise Failure('The X11 window manager did not list any client windows (_NET_CLIENT_LIST).')
        pid_matches = 0
        matching = []
        for xid in clients:
            window = self.display.create_resource_object('window', xid)
            try:
                owner = self.property(window, '_NET_WM_PID', self.atom.CARDINAL)
                if len(owner) != 1 or owner[0] != pid:
                    continue
                pid_matches += 1
                raw = self.property(window, '_NET_WM_NAME', self.name('UTF8_STRING'))
                name = raw.decode('utf-8', 'replace') if isinstance(raw, bytes) else window.get_wm_name()
                same_title = bool(title and name and title == name)
                same_bounds = bounds is not None and all(abs(a - b) <= 3 for a, b in zip(bounds, self.geometry(window)))
                if same_title or same_bounds:
                    matching.append((window, same_title, same_bounds))
            except self.errors.XError:
                continue
        confirmed = [window for window, same_title, same_bounds in matching if same_title and same_bounds]
        if len(confirmed) == 1:
            return confirmed[0]
        if not confirmed and len(matching) == 1:
            return matching[0][0]
        if not pid_matches:
            raise Failure(f'No X11 client window reports PID {pid}. Check that Mearl and the app use the same X11 session.')
        if not matching:
            raise Failure(f'No X11 client window for PID {pid} matched the AT-SPI title or bounds. Run tab_list again.')
        raise Failure(f'Multiple X11 client windows for PID {pid} matched the AT-SPI window. Run tab_list to check the target.')

    def client_message(self, window, name, data, root=False):
        message = self.events.ClientMessage(window=window, client_type=self.name(name), data=(32, data))
        mask = self.x.SubstructureRedirectMask | self.x.SubstructureNotifyMask if root else 0
        destination = self.root if root else window
        caught = self.errors.CatchError(self.errors.XError)
        destination.send_event(message, event_mask=mask, onerror=caught)
        self.display.sync()
        return caught.get_error() is None

    def activate(self, pid, title, bounds):
        try:
            window = self.target(pid, title, bounds)
            self.client_message(window, '_NET_ACTIVE_WINDOW', [1, self.x.CurrentTime, 0, 0, 0], root=True)
        except (Failure, self.errors.XError):
            pass

    def close_window(self, pid, title, bounds):
        window = self.target(pid, title, bounds)
        protocol = self.name('WM_DELETE_WINDOW')
        if protocol not in (window.get_wm_protocols() or ()):
            return False
        if not self.client_message(window, 'WM_PROTOCOLS', [protocol, self.x.CurrentTime, 0, 0, 0]):
            raise Failure('The X11 window did not confirm the close request.', False)
        return True

    def active(self, window):
        active = self.property(self.root, '_NET_ACTIVE_WINDOW', self.atom.WINDOW)
        if len(active) != 1 or active[0] != window.id:
            return False
        focus = self.display.get_input_focus().focus
        for _ in range(64):
            if not hasattr(focus, 'id'):
                return False
            if focus.id == window.id:
                return True
            if focus.id == self.root.id:
                return False
            focus = focus.query_tree().parent
        return False

    def target_at(self, window, point):
        if any(value < -32768 or value > 32767 for value in point):
            return False
        top = self.root
        for _ in range(64):
            if top.id == window.id:
                return True
            hit = top.translate_coords(self.root, *point).child
            if not hit or not hasattr(hit, 'id') or hit.id == top.id:
                return False
            top = hit
        return False

    def ready(self, window):
        if not self.input_available:
            raise Failure('The X11 server does not expose the XTEST extension.')
        if not self.active(window):
            raise Failure('Physical input requires the target X11 window in the foreground.')

    def hover(self, window, point):
        self.ready(window)
        if not self.target_at(window, point):
            raise Failure('The X11 hover point must be unobstructed within the target window.')
        self.xtest.fake_input(self.display, self.x.MotionNotify, x=point[0], y=point[1])
        self.display.sync()

    def click(self, window, point, button='left', click_count=1, modifiers=()):
        self.ready(window)
        button_map = {'left': 1, 'middle': 2, 'right': 3}
        btn = button_map.get(button, 1)
        mods = {'control': 'Control_L', 'ctrl': 'Control_L', 'shift': 'Shift_L', 'alt': 'Alt_L',
                'super': 'Super_L', 'meta': 'Super_L', 'command': 'Super_L', 'cmd': 'Super_L'}
        if any(mod.lower() not in mods for mod in modifiers):
            raise Failure('This X11 click modifier is unavailable.')
        modifier_codes = list(dict.fromkeys(
            self.display.keysym_to_keycode(self.keys.string_to_keysym(mods[mod.lower()]))
            for mod in modifiers
        ))
        if 0 in modifier_codes:
            raise Failure('The X11 keymap does not contain a requested modifier.')
        if not self.target_at(window, point):
            raise Failure('The X11 click point must be unobstructed within the target window.')
        self.xtest.fake_input(self.display, self.x.MotionNotify, x=point[0], y=point[1])
        self.display.sync()
        if not self.active(window) or not self.target_at(window, point):
            raise Failure('The target X11 window changed before the click.')
        held = []
        try:
            for code in modifier_codes:
                self.xtest.fake_input(self.display, self.x.KeyPress, code)
                held.append(code)
            self.display.sync()
            for index in range(max(1, int(click_count))):
                self.xtest.fake_input(self.display, self.x.ButtonPress, btn)
                self.xtest.fake_input(self.display, self.x.ButtonRelease, btn)
                self.display.sync()
                if index + 1 < click_count:
                    time.sleep(0.04)
        finally:
            for code in reversed(held):
                self.xtest.fake_input(self.display, self.x.KeyRelease, code)
            self.display.sync()

    def drag(self, window, start, end, duration):
        self.ready(window)
        if self.root.query_pointer().mask & self.x.Button1Mask:
            raise Failure('Release the physical mouse button before sending X11 input.')
        if not self.target_at(window, start) or not self.target_at(window, end):
            raise Failure('Both X11 input points must be unobstructed within the target window.')
        self.xtest.fake_input(self.display, self.x.MotionNotify, x=start[0], y=start[1])
        self.display.sync()
        if not self.active(window) or not self.target_at(window, start):
            raise Failure('The target X11 window changed before the click.')
        self.xtest.fake_input(self.display, self.x.ButtonPress, 1)
        try:
            self.display.sync()
            if not duration:
                return
            steps = max(1, duration // 18)
            for step in range(1, steps + 1):
                time.sleep(duration / steps / 1000)
                point = tuple(a + (b - a) * step // steps for a, b in zip(start, end))
                if not self.active(window) or not self.target_at(window, point):
                    raise Failure('The X11 window lost focus or became obstructed during the drag.', False)
                self.xtest.fake_input(self.display, self.x.MotionNotify, x=point[0], y=point[1])
                self.display.sync()
        finally:
            self.xtest.fake_input(self.display, self.x.ButtonRelease, 1)
            self.display.sync()

    def press(self, window, key, modifiers):
        self.ready(window)
        names = {'enter': 'Return', 'return': 'Return', 'esc': 'Escape', 'escape': 'Escape',
                 'arrowleft': 'Left', 'arrowright': 'Right', 'arrowup': 'Up', 'arrowdown': 'Down',
                 'pageup': 'Page_Up', 'pagedown': 'Page_Down', 'home': 'Home', 'end': 'End',
                 'tab': 'Tab', 'space': 'space', ' ': 'space', 'delete': 'Delete', 'backspace': 'BackSpace'}
        mods = {'control': 'Control_L', 'ctrl': 'Control_L', 'shift': 'Shift_L', 'alt': 'Alt_L',
                'super': 'Super_L', 'meta': 'Super_L', 'command': 'Super_L', 'cmd': 'Super_L'}
        def code(symbol):
            return self.display.keysym_to_keycode(self.keys.string_to_keysym(symbol))
        keycode = code(names.get(key.lower(), key.upper() if key.lower() in {f'f{i}' for i in range(1, 25)} else key))
        if not keycode or any(mod.lower() not in mods for mod in modifiers):
            raise Failure('This X11 key or modifier is unavailable.')
        modifier_codes = list(dict.fromkeys(code(mods[mod.lower()]) for mod in modifiers))
        if len(key) == 1 and key.isascii() and key.isupper() and code('Shift_L') not in modifier_codes:
            modifier_codes.append(code('Shift_L'))
        if 0 in modifier_codes:
            raise Failure('The X11 keymap does not contain a requested modifier.')
        pressed = self.display.query_keymap()
        held_codes = [code(f'{modifier}_{side}') for modifier in ('Control', 'Shift', 'Alt', 'Super') for side in ('L', 'R')]
        if any(k and pressed[k // 8] & (1 << (k % 8)) for k in [keycode, *held_codes]):
            raise Failure('Release the physical keyboard keys before sending X11 input.')
        if not self.active(window):
            raise Failure('The target X11 window lost focus before typing.')
        handed_off = []
        try:
            for target in [*modifier_codes, keycode]:
                self.xtest.fake_input(self.display, self.x.KeyPress, target)
                handed_off.append(target)
            self.display.sync()
        finally:
            for target in reversed(handed_off):
                self.xtest.fake_input(self.display, self.x.KeyRelease, target)
            self.display.sync()

    def pixmap(self, window):
        caught = self.errors.CatchError(self.errors.XError)
        pixmap = window.composite_name_window_pixmap(onerror=caught)
        self.display.sync()
        if caught.get_error() is not None:
            pixmap.free(onerror=self.errors.CatchError(self.errors.XError))
            return None
        return pixmap

    def screenshot(self, window):
        if not self.capture_available:
            raise Failure('This X11 server does not expose the Composite window capture extension.')
        dimensions = self.geometry(window)
        width, height = dimensions[2:]
        if width < 1 or height < 1 or width * height > 16_000_000:
            raise Failure('The X11 window is too large or does not have capture bounds.')
        attributes = window.get_attributes()
        if attributes.map_state != self.x.IsViewable:
            raise Failure('Restore the X11 window before capturing it.')
        pixmap = self.pixmap(window)
        redirected = False
        try:
            if pixmap is None:
                caught = self.errors.CatchError(self.errors.XError)
                window.composite_redirect_window(self.composite.RedirectAutomatic, onerror=caught)
                self.display.sync()
                redirected = caught.get_error() is None
                if redirected:
                    pixmap = self.pixmap(window)
            if pixmap is None:
                raise Failure('The X11 compositor did not return a window pixmap.')
            geometry = pixmap.get_geometry()
            border = window.get_geometry().border_width
            if (geometry.width, geometry.height) == (width, height):
                border = 0
            elif (geometry.width, geometry.height) != (width + 2 * border, height + 2 * border):
                raise Failure('The X11 window changed during capture. Take a fresh screenshot.')
            image = pixmap.get_image(border, border, width, height, self.x.ZPixmap, 0xffffffff)
            format_ = next((item for item in self.display.display.info.pixmap_formats if item.depth == geometry.depth), None)
            visuals = (visual for depth in self.display.screen().allowed_depths for visual in depth.visuals)
            visual = next((visual for visual in visuals if visual.visual_id == attributes.visual), None)
            if image is None or format_ is None or visual is None:
                raise Failure('The X11 compositor did not return a supported window image.')
            order = self.display.display.info.image_byte_order
            image_bytes = png_image(image.data, width, height, format_.bits_per_pixel, format_.scanline_pad,
                                    order == self.x.LSBFirst, (visual.red_mask, visual.green_mask, visual.blue_mask))
            if self.geometry(window) != dimensions:
                raise Failure('The X11 window changed during capture. Take a fresh screenshot.')
            return image_bytes, dimensions
        finally:
            if pixmap is not None:
                pixmap.free(onerror=self.errors.CatchError(self.errors.XError))
            if redirected:
                window.composite_unredirect_window(self.composite.RedirectAutomatic,
                                                  onerror=self.errors.CatchError(self.errors.XError))
            self.display.flush()

    @staticmethod
    def encode(data):
        return base64.b64encode(data).decode('ascii')
