from __future__ import annotations

import argparse
import asyncio
import ctypes
import json
import platform
import re
import socket
import ssl
import subprocess
import threading
import time
import uuid
from dataclasses import dataclass
from pathlib import Path
from typing import Any

import websockets
from pynput import keyboard, mouse
from pynput.mouse import Button, Controller
from screeninfo import get_monitors


WS_PORT = 8765
DISCOVERY_PORT = 8766
EDGE_SLOP = 2
EXIT_OFFSET = 120
MOUSE_SCALE = 4.2
CAPTURE_PARK_X_RATIO = 0.5
CAPTURE_PARK_Y_RATIO = 0.5
CAPTURE_POLL_SECONDS = 0.006
MOVE_SEND_INTERVAL_SECONDS = 0.012
DRAG_MOVE_THRESHOLD = 8.0
DRAG_SAMPLE_DISTANCE = 5.0
DRAG_MAX_POINTS = 72
LONG_PRESS_SECONDS = 0.55
DOUBLE_CLICK_SECONDS = 0.28
TRUSTED_DEVICES_PATH = Path(__file__).with_name("trusted_devices.json")
WM_MOUSEWHEEL = 0x020A
WM_MOUSEHWHEEL = 0x020E


class Point(ctypes.Structure):
    _fields_ = [("x", ctypes.c_long), ("y", ctypes.c_long)]


def encode(message: dict[str, Any]) -> str:
    return json.dumps(message, separators=(",", ":"))


def local_ip_address() -> str:
    addresses = local_ip_addresses()
    if addresses:
        return addresses[0]
    return socket.gethostbyname(socket.gethostname())


def local_ip_addresses() -> list[str]:
    addresses: list[str] = []

    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
        try:
            sock.connect(("8.8.8.8", 80))
            addresses.append(sock.getsockname()[0])
        except OSError:
            pass

    try:
        hostname = socket.gethostname()
        for result in socket.getaddrinfo(hostname, None, socket.AF_INET):
            addresses.append(result[4][0])
    except OSError:
        pass

    if platform.system().lower() == "windows":
        addresses.extend(_windows_ipconfig_addresses())

    return _dedupe_private_ipv4(addresses)


def _windows_ipconfig_addresses() -> list[str]:
    try:
        completed = subprocess.run(
            ["ipconfig"],
            check=False,
            capture_output=True,
            text=True,
            timeout=3,
        )
    except (OSError, subprocess.SubprocessError):
        return []

    return re.findall(r"IPv4 Address[.\s]*:\s*([0-9.]+)", completed.stdout)


def _dedupe_private_ipv4(addresses: list[str]) -> list[str]:
    unique: list[str] = []
    seen: set[str] = set()
    for address in addresses:
        if address in seen or not _is_usable_private_ipv4(address):
            continue
        seen.add(address)
        unique.append(address)
    return unique


def _is_usable_private_ipv4(address: str) -> bool:
    if address.startswith(("127.", "169.254.", "0.")):
        return False

    parts = address.split(".")
    if len(parts) != 4:
        return False

    try:
        first, second = int(parts[0]), int(parts[1])
    except ValueError:
        return False

    return (
        first == 10
        or (first == 172 and 16 <= second <= 31)
        or (first == 192 and second == 168)
    )


@dataclass(eq=False)
class PhoneConnection:
    websocket: Any
    device_id: str = ""
    device_name: str = "Android"
    screen_width: float = 360.0
    screen_height: float = 760.0
    paired: bool = False


class TrustedDevices:
    def __init__(self, path: Path) -> None:
        self.path = path
        self.device_ids = self._load()

    def has(self, device_id: str) -> bool:
        return bool(device_id) and device_id in self.device_ids

    def add(self, device_id: str, device_name: str) -> None:
        if not device_id:
            return

        self.device_ids[device_id] = {
            "deviceName": device_name,
            "trustedAt": int(time.time()),
        }
        self._save()

    def _load(self) -> dict[str, dict[str, Any]]:
        if not self.path.exists():
            return {}

        try:
            data = json.loads(self.path.read_text(encoding="utf-8"))
        except (OSError, json.JSONDecodeError):
            return {}

        devices = data.get("devices", {})
        return devices if isinstance(devices, dict) else {}

    def _save(self) -> None:
        payload = {"devices": self.device_ids}
        try:
            self.path.write_text(
                json.dumps(payload, indent=2, sort_keys=True),
                encoding="utf-8",
            )
        except OSError as error:
            print(f"Could not save trusted devices: {error}")


class SystemCursor:
    def __init__(self) -> None:
        self._hidden = False
        self._is_windows = platform.system().lower() == "windows"
        self._user32 = ctypes.windll.user32 if self._is_windows else None

    def hide(self) -> None:
        if not self._is_windows or self._hidden or self._user32 is None:
            return

        for _ in range(12):
            count = self._user32.ShowCursor(False)
            if count < 0:
                break
        self._hidden = True

    def show(self) -> None:
        if not self._is_windows or not self._hidden or self._user32 is None:
            return

        for _ in range(12):
            count = self._user32.ShowCursor(True)
            if count >= 0:
                break
        self._hidden = False

    def position(self) -> tuple[int, int] | None:
        if not self._is_windows or self._user32 is None:
            return None

        point = Point()
        if not self._user32.GetCursorPos(ctypes.byref(point)):
            return None
        return point.x, point.y

    def move_to(self, x: int, y: int) -> bool:
        if not self._is_windows or self._user32 is None:
            return False

        return bool(self._user32.SetCursorPos(int(x), int(y)))


class DiscoveryBroadcaster:
    def __init__(
        self,
        desktop_id: str,
        desktop_name: str,
        ws_hosts: list[str],
        ws_port: int,
    ) -> None:
        self.desktop_id = desktop_id
        self.desktop_name = desktop_name
        self.ws_hosts = ws_hosts
        self.ws_port = ws_port
        self.devices: dict[str, dict[str, Any]] = {}
        self._stop_event = threading.Event()
        self._thread: threading.Thread | None = None

    def start(self) -> None:
        if self._thread is not None:
            return

        self._thread = threading.Thread(target=self._run, daemon=True)
        self._thread.start()

    def stop(self) -> None:
        self._stop_event.set()
        if self._thread is not None:
            self._thread.join(timeout=1)

    def _run(self) -> None:
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
            sock.setsockopt(socket.SOL_SOCKET, socket.SO_BROADCAST, 1)
            sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            sock.settimeout(0.25)
            try:
                sock.bind(("0.0.0.0", DISCOVERY_PORT))
            except OSError as error:
                print(f"Discovery listen on UDP {DISCOVERY_PORT} unavailable: {error}")

            while not self._stop_event.is_set():
                targets = self._broadcast_targets()
                for ws_host in self.ws_hosts:
                    message = encode(
                        {
                            "type": "who_is_available",
                            "desktopId": self.desktop_id,
                            "desktopName": self.desktop_name,
                            "wsHost": ws_host,
                            "wsPort": self.ws_port,
                        }
                    ).encode("utf-8")
                    for target in targets:
                        try:
                            sock.sendto(message, (target, DISCOVERY_PORT))
                        except OSError:
                            pass

                deadline = time.monotonic() + 1.4
                while time.monotonic() < deadline and not self._stop_event.is_set():
                    try:
                        data, address = sock.recvfrom(4096)
                    except socket.timeout:
                        continue
                    except OSError:
                        break
                    self._handle_response(sock, data, address)

    def _broadcast_targets(self) -> list[str]:
        targets = {"255.255.255.255"}
        for ws_host in self.ws_hosts:
            parts = ws_host.split(".")
            if len(parts) == 4 and all(part.isdigit() for part in parts):
                targets.add(f"{parts[0]}.{parts[1]}.{parts[2]}.255")
        return sorted(targets)

    def _handle_response(
        self,
        sock: socket.socket,
        data: bytes,
        address: tuple[str, int],
    ) -> None:
        try:
            message = json.loads(data.decode("utf-8"))
        except (UnicodeDecodeError, json.JSONDecodeError):
            return

        if message.get("type") != "device_available":
            return

        device_id = str(message.get("deviceId") or address[0])
        first_seen = device_id not in self.devices
        self.devices[device_id] = {
            "ip": address[0],
            "deviceName": message.get("deviceName", "Android"),
            "screenWidth": message.get("screenWidth"),
            "screenHeight": message.get("screenHeight"),
            "lastSeen": time.time(),
        }

        if first_seen:
            print(
                "Discovered Android "
                f"{self.devices[device_id]['deviceName']} at {address[0]}"
            )
        self._send_desktop_hello(sock, address[0], address[1])

    def _send_desktop_hello(
        self,
        sock: socket.socket,
        target_host: str,
        target_port: int,
    ) -> None:
        for ws_host in self.ws_hosts:
            message = encode(
                {
                    "type": "desktop_hello",
                    "desktopId": self.desktop_id,
                    "desktopName": self.desktop_name,
                    "wsHost": ws_host,
                    "wsPort": self.ws_port,
                }
            ).encode("utf-8")
            try:
                sock.sendto(message, (target_host, target_port))
            except OSError:
                pass


class DesktopAgent:
    def __init__(self, host: str, port: int, desktop_name: str) -> None:
        monitor = get_monitors()[0]
        self.host = host
        self.port = port
        self.desktop_id = str(uuid.uuid5(uuid.NAMESPACE_DNS, desktop_name))
        self.desktop_name = desktop_name
        self.screen_width = monitor.width
        self.screen_height = monitor.height
        self.capture_park_x = int(self.screen_width * CAPTURE_PARK_X_RATIO)
        self.capture_park_y = int(self.screen_height * CAPTURE_PARK_Y_RATIO)
        self.phone_cursor_x = 1.0
        self.phone_cursor_y = 1.0
        self.phone_width = 360.0
        self.phone_height = 760.0
        self.cursor_on_phone = False
        self.last_x = 0
        self.last_y = 0
        self.active_phone: PhoneConnection | None = None
        self.connections: set[PhoneConnection] = set()
        self.loop: asyncio.AbstractEventLoop | None = None
        self.mouse_controller = Controller()
        self.system_cursor = SystemCursor()
        self.trusted_devices = TrustedDevices(TRUSTED_DEVICES_PATH)
        self.ip_addresses = local_ip_addresses()
        if host != "0.0.0.0":
            self.ip_addresses = [host]
        elif not self.ip_addresses:
            self.ip_addresses = [local_ip_address()]
        self._lock = threading.RLock()
        self._suppress_until = 0.0
        self._click_down_at = 0.0
        self._last_single_click_at = 0.0
        self._last_move_sent_at = 0.0
        self._last_filtered_scroll_at = 0.0
        self._drag_active = False
        self._drag_moved = False
        self._drag_points: list[tuple[float, float]] = []
        self._pending_single_click: threading.Timer | None = None
        self._mouse_listener: mouse.Listener | None = None
        self._keyboard_listener: keyboard.Listener | None = None
        self._capture_stop_event = threading.Event()
        self._capture_thread: threading.Thread | None = None
        self.discovery = DiscoveryBroadcaster(
            desktop_id=self.desktop_id,
            desktop_name=self.desktop_name,
            ws_hosts=self.ip_addresses,
            ws_port=port,
        )

    async def run(self) -> None:
        self.loop = asyncio.get_running_loop()
        server: Any | None = None
        input_listeners_started = False

        try:
            try:
                server = await websockets.serve(
                    self._handle_websocket,
                    self.host,
                    self.port,
                    ping_interval=8,
                    ping_timeout=12,
                    close_timeout=2,
                )
            except OSError as error:
                print(
                    f"Could not start WiFi KVM server on {self.host}:{self.port}: "
                    f"{error}"
                )
                print(
                    "Close the existing WiFi KVM desktop agent or free the port, "
                    "then press Start again."
                )
                return

            self.discovery.start()
            self._start_input_listeners()
            input_listeners_started = True
            print(f"WiFi KVM desktop agent running on {self.host}:{self.port}")
            print(f"Broadcasting discovery as {self.desktop_name}")
            self._print_connection_help()
            await server.wait_closed()
        finally:
            self.system_cursor.show()
            self.discovery.stop()
            if input_listeners_started:
                self._stop_input_listeners()
            if server is not None:
                server.close()

    def _print_connection_help(self) -> None:
        print("Desktop IP candidates for Android manual connect:")
        for address in self.ip_addresses:
            print(f"  {address}:{self.port}")
        print("Hotspot mode: turn on phone hotspot, connect laptop to it,")
        print("then enter one of the IPs above in the Android app if discovery fails.")

    async def _handle_websocket(self, websocket: Any) -> None:
        connection = PhoneConnection(websocket=websocket)
        self.connections.add(connection)
        print("Android connected")

        try:
            async for raw_message in websocket:
                await self._handle_phone_message(connection, raw_message)
        except websockets.ConnectionClosed:
            print("Android connection closed")
        except (OSError, TimeoutError, ssl.SSLError) as error:
            print(f"Android network link dropped: {error}")
        finally:
            self.connections.discard(connection)
            if self.active_phone is connection:
                self._release_phone_control()
            print("Android disconnected")

    def _release_phone_control(self) -> None:
        self.active_phone = None
        self.cursor_on_phone = False
        self._cancel_pending_single_click()
        self._end_drag_candidate()
        self.system_cursor.show()

    async def _handle_phone_message(
        self,
        connection: PhoneConnection,
        raw_message: str,
    ) -> None:
        try:
            message = json.loads(raw_message)
        except json.JSONDecodeError:
            return

        message_type = message.get("type")
        if message_type == "hello":
            await self._handle_hello(connection, message)
        elif message_type == "pair_response":
            await self._handle_pair_response(connection, message)

    async def _handle_hello(
        self,
        connection: PhoneConnection,
        message: dict[str, Any],
    ) -> None:
        connection.device_id = str(message.get("deviceId") or "")
        connection.device_name = str(message.get("deviceName") or "Android")
        connection.screen_width = float(message.get("screenWidth") or 360)
        connection.screen_height = float(message.get("screenHeight") or 760)
        self.phone_width = connection.screen_width
        self.phone_height = connection.screen_height

        if self.trusted_devices.has(connection.device_id):
            connection.paired = True
            self.active_phone = connection
            await self._send(connection, {"type": "pair_trusted"})
            print(f"Trusted Android ready: {connection.device_name}")
            return

        await self._send(
            connection,
            {
                "type": "pair_request",
                "desktopId": self.desktop_id,
                "desktopName": self.desktop_name,
            },
        )
        print(f"Pairing requested: {connection.device_name}")

    async def _handle_pair_response(
        self,
        connection: PhoneConnection,
        message: dict[str, Any],
    ) -> None:
        accepted = bool(message.get("accepted"))
        if not accepted:
            await self._send(connection, {"type": "pair_rejected"})
            print(f"Pairing rejected: {connection.device_name}")
            return

        connection.paired = True
        self.active_phone = connection
        self.phone_width = connection.screen_width
        self.phone_height = connection.screen_height
        if bool(message.get("rememberDevice", True)):
            self.trusted_devices.add(connection.device_id, connection.device_name)
        await self._send(connection, {"type": "pair_accepted"})
        print(f"Paired with {connection.device_name}")

    async def _send(
        self,
        connection: PhoneConnection,
        message: dict[str, Any],
    ) -> None:
        try:
            await connection.websocket.send(encode(message))
        except websockets.ConnectionClosed:
            pass

    def _send_to_active(self, message: dict[str, Any]) -> None:
        loop = self.loop
        phone = self.active_phone
        if loop is None or phone is None or not phone.paired:
            return

        asyncio.run_coroutine_threadsafe(self._send(phone, message), loop)

    def _start_input_listeners(self) -> None:
        self._capture_stop_event.clear()
        self._capture_thread = threading.Thread(
            target=self._capture_mouse_deltas,
            daemon=True,
        )
        mouse_kwargs = {}
        if platform.system().lower() == "windows":
            mouse_kwargs["win32_event_filter"] = self._win32_mouse_event_filter
        self._mouse_listener = mouse.Listener(
            on_move=self._on_move,
            on_click=self._on_click,
            on_scroll=self._on_scroll,
            **mouse_kwargs,
        )
        self._keyboard_listener = keyboard.Listener(
            on_press=self._on_key_press,
        )
        self._capture_thread.start()
        self._mouse_listener.start()
        self._keyboard_listener.start()

    def _stop_input_listeners(self) -> None:
        self._capture_stop_event.set()
        if self._capture_thread is not None:
            self._capture_thread.join(timeout=1)
        self._mouse_listener.stop() if self._mouse_listener else None
        self._keyboard_listener.stop() if self._keyboard_listener else None

    def _win32_mouse_event_filter(self, msg: int, data: Any) -> None:
        if not self.cursor_on_phone or self._mouse_listener is None:
            return

        if msg not in {WM_MOUSEWHEEL, WM_MOUSEHWHEEL}:
            return

        try:
            delta = self._wheel_delta_from_event(data)
        except (TypeError, ValueError, AttributeError):
            delta = 0
        if delta != 0:
            self._send_to_active({"type": "scroll", "delta": delta})
            self._last_filtered_scroll_at = time.perf_counter()
        self._mouse_listener.suppress_event()

    def _wheel_delta_from_event(self, data: Any) -> int:
        mouse_data = int(getattr(data, "mouseData", 0))
        delta = (mouse_data >> 16) & 0xFFFF
        if delta >= 0x8000:
            delta -= 0x10000
        if delta == 0:
            return 0
        return int(delta / 120) or (1 if delta > 0 else -1)

    def _on_move(self, x: int, y: int) -> None:
        with self._lock:
            if time.perf_counter() < self._suppress_until:
                return

            if self.active_phone is None:
                return

            if self.cursor_on_phone:
                return

            if not self.cursor_on_phone:
                if x >= self.screen_width - EDGE_SLOP:
                    self._enter_phone(y)
                return

    def _enter_phone(self, y: int) -> None:
        self.phone_cursor_x = 1
        self.phone_cursor_y = max(
            0,
            min(self.phone_height, y / self.screen_height * self.phone_height),
        )
        self.system_cursor.hide()
        self._park_hidden_cursor()
        self.cursor_on_phone = True
        self._send_to_active({"type": "enter"})
        self._send_cursor_position(force=True)
        print("ENTER_PHONE")

    def _leave_phone(self) -> None:
        self.cursor_on_phone = False
        self._cancel_pending_single_click()
        self._end_drag_candidate()
        restore_y = int(
            max(
                0,
                min(
                    self.screen_height - 1,
                    self.phone_cursor_y / max(1, self.phone_height) * self.screen_height,
                ),
            )
        )
        self.system_cursor.show()
        self._warp_mouse(self.screen_width - EXIT_OFFSET, restore_y)
        self._send_to_active({"type": "leave"})
        print("LEAVE_PHONE")

    def _park_hidden_cursor(self) -> None:
        self._warp_mouse(self.capture_park_x, self.capture_park_y)

    def _capture_mouse_deltas(self) -> None:
        while not self._capture_stop_event.is_set():
            if not self.cursor_on_phone:
                time.sleep(0.02)
                continue

            position = self._current_mouse_position()
            if position is None:
                time.sleep(CAPTURE_POLL_SECONDS)
                continue

            with self._lock:
                if not self.cursor_on_phone:
                    continue

                x, y = position
                dx = x - self.capture_park_x
                dy = y - self.capture_park_y
                if dx == 0 and dy == 0:
                    time.sleep(CAPTURE_POLL_SECONDS)
                    continue

                self.phone_cursor_x = max(
                    0,
                    min(self.phone_width, self.phone_cursor_x + dx * MOUSE_SCALE),
                )
                self.phone_cursor_y = max(
                    0,
                    min(self.phone_height, self.phone_cursor_y + dy * MOUSE_SCALE),
                )
                if self._drag_active:
                    self._record_drag_point()
                self._send_cursor_position()

                if self.phone_cursor_x <= 0 and dx < 0:
                    self._leave_phone()
                elif self.cursor_on_phone:
                    self._park_hidden_cursor()

            time.sleep(CAPTURE_POLL_SECONDS)

    def _current_mouse_position(self) -> tuple[int, int] | None:
        position = self.system_cursor.position()
        if position is not None:
            return position

        try:
            x, y = self.mouse_controller.position
        except Exception:
            return None
        return int(x), int(y)

    def _warp_mouse(self, x: int, y: int) -> None:
        self._suppress_until = time.perf_counter() + 0.018
        if not self.system_cursor.move_to(x, y):
            self.mouse_controller.position = (x, y)

    def _on_click(self, x: int, y: int, button: Button, pressed: bool) -> None:
        if button != Button.left or not self.cursor_on_phone:
            return

        if pressed:
            self._click_down_at = time.perf_counter()
            self._begin_drag_candidate()
            self._send_to_active({"type": "pointer", "phase": "down"})
            return

        self._send_to_active({"type": "pointer", "phase": "up"})
        duration = time.perf_counter() - self._click_down_at
        if self._drag_active and self._drag_moved:
            self._finish_drag(duration)
            return

        self._end_drag_candidate()
        if duration >= LONG_PRESS_SECONDS:
            self._cancel_pending_single_click()
            self._send_to_active(
                {
                    "type": "long_press",
                    "duration": int(duration * 1000),
                }
            )
            return

        self._schedule_click_or_double_click()

    def _send_cursor_position(self, force: bool = False) -> None:
        now = time.perf_counter()
        if not force and now - self._last_move_sent_at < MOVE_SEND_INTERVAL_SECONDS:
            return

        self._last_move_sent_at = now
        self._send_to_active(
            {
                "type": "move",
                "x": round(self.phone_cursor_x, 2),
                "y": round(self.phone_cursor_y, 2),
            }
        )

    def _begin_drag_candidate(self) -> None:
        self._drag_active = True
        self._drag_moved = False
        self._drag_points = [(self.phone_cursor_x, self.phone_cursor_y)]

    def _record_drag_point(self) -> None:
        if not self._drag_points:
            self._begin_drag_candidate()
            return

        point = (self.phone_cursor_x, self.phone_cursor_y)
        start = self._drag_points[0]
        if self._distance(start, point) >= DRAG_MOVE_THRESHOLD:
            self._drag_moved = True

        if self._distance(self._drag_points[-1], point) < DRAG_SAMPLE_DISTANCE:
            return

        self._drag_points.append(point)
        if len(self._drag_points) > DRAG_MAX_POINTS:
            self._drag_points = [self._drag_points[0], *self._drag_points[2:]]

    def _finish_drag(self, duration: float) -> None:
        self._record_drag_point()
        points = [
            {"x": round(point[0], 2), "y": round(point[1], 2)}
            for point in self._drag_points
        ]
        launcher_drag = duration >= LONG_PRESS_SECONDS
        hold_ms = 320 if launcher_drag else 0
        replay_duration_ms = 520 if launcher_drag else self._swipe_duration_ms(points)
        self._cancel_pending_single_click()
        self._send_to_active(
            {
                "type": "drag",
                "gesture": "drag" if launcher_drag else "swipe",
                "points": points,
                "duration": replay_duration_ms,
                "hold": hold_ms,
            }
        )
        self._end_drag_candidate()

    def _end_drag_candidate(self) -> None:
        self._drag_active = False
        self._drag_moved = False
        self._drag_points = []

    def _distance(
        self,
        first: tuple[float, float],
        second: tuple[float, float],
    ) -> float:
        dx = first[0] - second[0]
        dy = first[1] - second[1]
        return (dx * dx + dy * dy) ** 0.5

    def _swipe_duration_ms(self, points: list[dict[str, float]]) -> int:
        if len(points) < 2:
            return 180

        distance = 0.0
        previous = points[0]
        for point in points[1:]:
            distance += self._distance(
                (float(previous["x"]), float(previous["y"])),
                (float(point["x"]), float(point["y"])),
            )
            previous = point
        return int(max(120, min(260, distance * 0.42)))

    def _schedule_click_or_double_click(self) -> None:
        now = time.perf_counter()
        if now - self._last_single_click_at <= DOUBLE_CLICK_SECONDS:
            self._cancel_pending_single_click()
            self._last_single_click_at = 0.0
            self._send_to_active({"type": "double_click"})
            return

        self._last_single_click_at = now
        self._pending_single_click = threading.Timer(
            DOUBLE_CLICK_SECONDS,
            self._send_pending_single_click,
        )
        self._pending_single_click.daemon = True
        self._pending_single_click.start()

    def _send_pending_single_click(self) -> None:
        self._pending_single_click = None
        self._send_to_active({"type": "click"})

    def _cancel_pending_single_click(self) -> None:
        if self._pending_single_click is not None:
            self._pending_single_click.cancel()
            self._pending_single_click = None

    def _on_scroll(self, x: int, y: int, dx: int, dy: int) -> None:
        if not self.cursor_on_phone:
            return
        if time.perf_counter() - self._last_filtered_scroll_at < 0.035:
            return

        self._send_to_active(
            {
                "type": "scroll",
                "delta": dy,
            }
        )

    def _on_key_press(self, key: keyboard.Key | keyboard.KeyCode | None) -> None:
        with self._lock:
            if self.cursor_on_phone and key == keyboard.Key.f12:
                self._leave_phone()
                return

            if not self.cursor_on_phone:
                return

            payload = self._key_payload(key)
            if payload is not None:
                self._send_to_active(payload)

    def _key_payload(
        self,
        key: keyboard.Key | keyboard.KeyCode | None,
    ) -> dict[str, Any] | None:
        if key is None:
            return None

        if isinstance(key, keyboard.KeyCode) and key.char:
            return {"type": "text", "value": key.char}

        special_keys = {
            keyboard.Key.space: "space",
            keyboard.Key.enter: "enter",
            keyboard.Key.backspace: "backspace",
            keyboard.Key.left: "arrow_left",
            keyboard.Key.right: "arrow_right",
            keyboard.Key.up: "arrow_up",
            keyboard.Key.down: "arrow_down",
            keyboard.Key.esc: "escape",
            keyboard.Key.home: "home",
        }
        value = special_keys.get(key)
        if value is None:
            return None
        return {"type": "key", "value": value}


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="WiFi KVM desktop agent")
    parser.add_argument("--host", default="0.0.0.0")
    parser.add_argument("--port", default=WS_PORT, type=int)
    parser.add_argument("--name", default=platform.node() or "Desktop")
    return parser.parse_args()


def main() -> None:
    args = parse_args()
    agent = DesktopAgent(
        host=args.host,
        port=args.port,
        desktop_name=args.name,
    )
    asyncio.run(agent.run())


if __name__ == "__main__":
    main()
