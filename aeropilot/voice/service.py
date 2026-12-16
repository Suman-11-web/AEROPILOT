"""Voice session manager: push-to-talk state, language config, TTS, and cancellation."""

from __future__ import annotations

from dataclasses import dataclass
import shutil
import subprocess
import threading


@dataclass
class VoiceSessionState:
    active: bool = False
    language: str = "en-US"
    partial_transcript: str = ""
    final_transcript: str = ""
    speaking: bool = False


class VoiceService:
    """Coordinates push-to-talk sessions and spoken macOS feedback (never always-on by default)."""

    def __init__(self, language: str = "en-US", enable_tts: bool = True) -> None:
        self.state = VoiceSessionState(language=language)
        self.enable_tts = enable_tts
        self._tts_proc: subprocess.Popen[bytes] | None = None
        self._lock = threading.Lock()

    def start_push_to_talk(self, language: str | None = None) -> VoiceSessionState:
        with self._lock:
            if language:
                self.state.language = language
            self.state.active = True
            self.state.partial_transcript = ""
            self.state.final_transcript = ""
            return self.state

    def update_partial(self, transcript: str) -> VoiceSessionState:
        with self._lock:
            if self.state.active:
                self.state.partial_transcript = transcript.strip()
            return self.state

    def finish_push_to_talk(self, final_transcript: str) -> VoiceSessionState:
        with self._lock:
            self.state.active = False
            self.state.final_transcript = final_transcript.strip()
            return self.state

    def cancel_session(self) -> VoiceSessionState:
        """Immediately cancel active listening and terminate any ongoing spoken response."""
        with self._lock:
            self.state.active = False
            self.state.partial_transcript = ""
            if self._tts_proc is not None and self._tts_proc.poll() is None:
                self._tts_proc.terminate()
                self._tts_proc = None
            self.state.speaking = False
            return self.state

    def speak(self, text: str) -> bool:
        """Speak a short status response using macOS native `say` without blocking."""
        if not self.enable_tts or not text.strip():
            return False
        say_bin = shutil.which("say")
        if not say_bin:
            return False
        with self._lock:
            if self._tts_proc is not None and self._tts_proc.poll() is None:
                self._tts_proc.terminate()
            try:
                self._tts_proc = subprocess.Popen(
                    [say_bin, text.strip()],
                    stdout=subprocess.DEVNULL,
                    stderr=subprocess.DEVNULL,
                )
                self.state.speaking = True
                return True
            except OSError:
                return False
