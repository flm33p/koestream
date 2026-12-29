"""
KoeStream Virtual Camera Bridge
Direct injection into OBS Virtual Camera (pyvirtualcam) on Windows with:
1. 30/60 FPS Keep-Alive standby generator (no drops in Zoom/Discord/OBS).
2. Local TCP socket frame receiver (localhost:8768).
3. Local keep-alive standby frame generator.
"""

import argparse
import os
import struct
import sys
import threading
import time
import numpy as np

try:
    import pyvirtualcam
    HAS_PVC = True
except ImportError:
    HAS_PVC = False

try:
    import mss
    HAS_MSS = True
except ImportError:
    HAS_MSS = False


def create_standby_frame(width, height, text="KoeStream Virtual Camera - Active"):
    """Creates a smooth KoeStream styled standby frame (dark navy with cyan indicator)."""
    frame = np.zeros((height, width, 3), dtype=np.uint8)
    # Background: dark palette #12141C (RGB: 18, 20, 28)
    frame[:, :] = (18, 20, 28)
    
    # Draw a subtle cyan accent bar at top and bottom
    bar_h = max(4, height // 120)
    frame[0:bar_h, :] = (0, 210, 255)  # Accent Cyan
    frame[height - bar_h:height, :] = (0, 210, 255)
    
    # Draw a centered status box
    box_w = min(width - 40, max(360, width // 2))
    box_h = min(height - 40, max(80, height // 6))
    x1 = (width - box_w) // 2
    y1 = (height - box_h) // 2
    x2 = x1 + box_w
    y2 = y1 + box_h
    
    frame[y1:y2, x1:x2] = (26, 31, 46)  # Card color
    frame[y1:y1+2, x1:x2] = (0, 210, 255)
    frame[y2-2:y2, x1:x2] = (0, 210, 255)
    frame[y1:y2, x1:x1+2] = (0, 210, 255)
    frame[y1:y2, x2-2:x2] = (0, 210, 255)
    
    return frame


def find_window_rect(window_keyword):
    """Finds screen coordinates of window matching keyword on Windows."""
    if not HAS_MSS or sys.platform != "win32":
        return None
    try:
        import ctypes
        from ctypes import wintypes
        user32 = ctypes.windll.user32
        
        found = {}
        def enum_proc(hwnd, _):
            if not user32.IsWindowVisible(hwnd):
                return True
            length = user32.GetWindowTextLengthW(hwnd)
            if length:
                buf = ctypes.create_unicode_buffer(length + 1)
                user32.GetWindowTextW(hwnd, buf, length + 1)
                title = buf.value.lower()
                if window_keyword.lower() in title and "visual studio" not in title:
                    # Get client area
                    pt = wintypes.POINT(0, 0)
                    user32.ClientToScreen(hwnd, ctypes.byref(pt))
                    rect = wintypes.RECT()
                    user32.GetClientRect(hwnd, ctypes.byref(rect))
                    w = rect.right - rect.left
                    h = rect.bottom - rect.top
                    if w > 100 and h > 100:
                        found["rect"] = {"left": pt.x, "top": pt.y, "width": w, "height": h}
                        return False
            return True
            
        WNDENUMPROC = ctypes.WINFUNCTYPE(ctypes.c_bool, wintypes.HWND, wintypes.LPARAM)
        user32.EnumWindows(WNDENUMPROC(enum_proc), 0)
        return found.get("rect")
    except Exception:
        return None


class VcamBridge:
    def __init__(self, width=1280, height=720, fps=30, port=8768, window_title="koestream"):
        self.width = width
        self.height = height
        self.fps = fps
        self.port = port
        self.window_title = window_title
        self.running = False
        self.latest_frame = None
        self.last_frame_time = 0
        self.lock = threading.Lock()

    def _recv_exact(self, conn, n):
        buf = bytearray()
        while len(buf) < n and self.running:
            chunk = conn.recv(min(65536, n - len(buf)))
            if not chunk:
                return None
            buf.extend(chunk)
        return buf

    def start_socket_server(self):
        """Listens for raw RGBA / RGB / PNG / JPEG camera frames sent by KoeStream Desktop over localhost TCP."""
        import socket
        from PIL import Image
        import io

        server = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        server.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        try:
            server.bind(("127.0.0.1", self.port))
            server.listen(2)
            server.settimeout(1.0)
        except Exception as e:
            print(f"[*] TCP server bind on {self.port} skipped: {e}", file=sys.stderr)
            return

        while self.running:
            try:
                conn, _ = server.accept()
                conn.settimeout(2.0)
                while self.running:
                    # Header: 12 bytes (length, width, height) in big-endian uint32
                    hdr = self._recv_exact(conn, 12)
                    if not hdr or len(hdr) < 12:
                        break
                    length, fw, fh = struct.unpack(">III", hdr)
                    if length <= 0 or length > 35000000:
                        break
                    data = self._recv_exact(conn, length)
                    if data is None or len(data) != length:
                        break
                    try:
                        if fw > 0 and fh > 0 and length == fw * fh * 4:
                            # Raw RGBA32 buffer from Flutter RenderRepaintBoundary
                            arr = np.frombuffer(data, dtype=np.uint8).reshape((fh, fw, 4))[:, :, :3]
                        elif fw > 0 and fh > 0 and length == fw * fh * 3:
                            # Raw RGB24 buffer
                            arr = np.frombuffer(data, dtype=np.uint8).reshape((fh, fw, 3))
                        else:
                            # Encoded PNG/JPEG fallback
                            img = Image.open(io.BytesIO(data)).convert("RGB")
                            arr = np.array(img)

                        if arr.shape[1] != self.width or arr.shape[0] != self.height:
                            from PIL import ImageOps
                            pil_img = Image.fromarray(arr)
                            pil_img = ImageOps.pad(pil_img, (self.width, self.height), color=(0, 0, 0))
                            frame = np.array(pil_img)
                        else:
                            frame = arr.copy()

                        with self.lock:
                            self.latest_frame = frame
                            self.last_frame_time = time.time()
                    except Exception:
                        pass
                conn.close()
            except socket.timeout:
                continue
            except Exception:
                time.sleep(0.1)
        try:
            server.close()
        except Exception:
            pass

    def run(self):
        if not HAS_PVC:
            print("[!] pyvirtualcam is not installed.", file=sys.stderr)
            return 1

        self.running = True
        # Start TCP frame listener in background
        t_sock = threading.Thread(target=self.start_socket_server, daemon=True)
        t_sock.start()

        standby_frame = create_standby_frame(self.width, self.height)
        device_name = "OBS Virtual Camera"

        try:
            cam = pyvirtualcam.Camera(width=self.width, height=self.height, fps=self.fps, device=device_name, print_fps=False)
        except Exception:
            try:
                cam = pyvirtualcam.Camera(width=self.width, height=self.height, fps=self.fps, print_fps=False)
            except Exception as e:
                print(f"[!] Could not open virtual camera: {e}", file=sys.stderr)
                return 1

        print(f"[+] KoeStream Virtual Camera active on: {cam.device} ({self.width}x{self.height} @ {self.fps}fps)")
        sys.stdout.flush()

        sct = None
        if HAS_MSS:
            try:
                sct = mss.mss()
            except Exception:
                sct = None

        try:
            while self.running:
                now = time.time()
                frame_to_send = None

                # 1. Check if a recent camera frame arrived via socket (< 2.5 seconds old)
                with self.lock:
                    if self.latest_frame is not None and (now - self.last_frame_time) < 2.5:
                        frame_to_send = self.latest_frame

                # 2. Fallback to keep-alive standby frame so downstream apps never drop
                if frame_to_send is None:
                    frame_to_send = standby_frame

                cam.send(frame_to_send)
                cam.sleep_until_next_frame()

        except KeyboardInterrupt:
            pass
        finally:
            self.running = False
            if sct:
                try: sct.close()
                except Exception: pass
            try:
                cam.close()
            except Exception:
                pass
            print("[*] KoeStream Virtual Camera stopped.")
        return 0


def main():
    parser = argparse.ArgumentParser(description="KoeStream Virtual Camera Bridge")
    parser.add_argument("--width", type=int, default=1280, help="Width in pixels (default: 1280)")
    parser.add_argument("--height", type=int, default=720, help="Height in pixels (default: 720)")
    parser.add_argument("--fps", type=int, default=30, help="Frame rate (default: 30)")
    parser.add_argument("--port", type=int, default=8768, help="Local frame socket port (default: 8768)")
    parser.add_argument("--window", type=str, default="koestream", help="Window keyword to capture (default: koestream)")
    args = parser.parse_args()

    bridge = VcamBridge(width=args.width, height=args.height, fps=args.fps, port=args.port, window_title=args.window)
    sys.exit(bridge.run())


if __name__ == "__main__":
    main()
