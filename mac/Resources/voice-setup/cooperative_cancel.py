"""Bounded stdio control and narrowly verified CPU semantic checkpoints.

Only worker-local functions are changed; installed runtime files remain read-only.
Unknown runtime versions retain normal inference and discard cancelled output.
"""
import ast
import hashlib
import json
import os
import re
import sys
import threading
from pathlib import Path

_JOB_ID = re.compile(r"[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}")
_VERIFIED = {
    "GPT_SoVITS/AR/models/t2s_model.py": "3911c72644a5928193fa78cdafeda249b93bbcb592a209a07f5dbb2530172050",
    "GPT_SoVITS/TTS_infer_pack/TTS.py": "6c6c6bd7cc340fd4848ec6e99b86fe11c9601552d15c87de6175dbce83fec230",
    "tools/acceleration.py": "0352d0bfc675fb7ac70e6249ca9ce1da25b81f22878e7d78fbbe947fa5fb162a",
}

class RenderCancelled(BaseException):
    # Intentionally not Exception: the verified upstream TTS.run catches
    # Exception to replace its models. Cooperative cancellation is not a model
    # failure; its finally still releases per-inference transient resources.
    pass

class Control:
    def __init__(self, stdin=None):
        self.stdin = sys.stdin if stdin is None else stdin
        self.condition = threading.Condition()
        self.identifier = None
        self.pending = None
        self.cancelled = False
        self.closed = False

    def start(self):
        threading.Thread(target=self._read, daemon=True, name="local-voice-control").start()

    def _lines(self):
        # A daemon blocked in TextIOWrapper.readline holds a buffered-I/O
        # lock during interpreter shutdown. Use OS reads instead; bounded
        # buffer and complete UTF-8 lines preserve the original JSON protocol.
        fd = self.stdin.fileno()
        pending = bytearray()
        while True:
            block = os.read(fd, 4096)
            if not block:
                return
            pending.extend(block)
            while True:
                newline = pending.find(b"\n")
                if newline < 0:
                    break
                if newline > 32768:
                    return
                line = bytes(pending[:newline])
                del pending[:newline+1]
                yield line
            if len(pending) > 32768:
                return

    def _read(self):
        try:
            for line in self._lines():
                obj = json.loads(line)
                if not isinstance(obj, dict):
                    return
                event = obj.get("event", "render")
                if event == "close":
                    return
                identifier = obj.get("id")
                if not isinstance(identifier, str) or not _JOB_ID.fullmatch(identifier):
                    return
                with self.condition:
                    if event == "cancel":
                        if identifier == self.identifier:
                            self.cancelled = True
                        continue
                    if event != "render" or self.identifier is not None:
                        return  # exactly one outstanding render; fail closed
                    self.identifier = identifier
                    self.cancelled = False
                    self.pending = obj
                    self.condition.notify()
        except (ValueError, OSError, UnicodeError):
            pass
        finally:
            with self.condition:
                self.closed = True
                if self.identifier is not None:
                    self.cancelled = True
                self.condition.notify_all()

    def take(self):
        with self.condition:
            self.condition.wait_for(lambda: self.pending is not None or self.closed)
            task = self.pending
            self.pending = None
            return task

    def check(self):
        # No RNG calls, GPU work, or cancellation exceptions on normal runs.
        with self.condition:
            if self.identifier is not None and self.cancelled:
                raise RenderCancelled()

    def commit(self, identifier, publish):
        """One completion point; a concurrent cancel either wins or is stale."""
        with self.condition:
            if self.identifier != identifier:
                raise RuntimeError("invalid completion")
            if self.cancelled:
                raise RenderCancelled()
            publish()
            self.identifier = None
            self.cancelled = False

    def finish_cancelled(self, identifier, publish):
        with self.condition:
            if self.identifier != identifier:
                raise RuntimeError("invalid cancellation")
            publish()
            self.identifier = None
            self.cancelled = False


def install_checkpoints(gpt, model, check):
    """Patch exact known functions in-memory; return False for unknown builds."""
    import inspect
    try:
        paths = {rel: (gpt / rel).resolve() for rel in _VERIFIED}
        if any(hashlib.sha256(path.read_bytes()).hexdigest() != _VERIFIED[rel]
               for rel, path in paths.items()):
            return False
        from AR.models import t2s_model
        from tools import acceleration
        decoder = model.t2s_model.model
        cls = t2s_model.Text2SemanticDecoder
        if type(decoder) is not cls or str(model.configs.device) != "cpu":
            return False
        source_path = paths["GPT_SoVITS/AR/models/t2s_model.py"]
        if Path(inspect.getfile(cls)).resolve() != source_path:
            return False
        if Path(inspect.getfile(type(model))).resolve() != paths["GPT_SoVITS/TTS_infer_pack/TTS.py"]:
            return False
        if Path(inspect.getfile(acceleration.create_acceleration)).resolve() != paths["tools/acceleration.py"]:
            return False
        tree = ast.parse(source_path.read_text(encoding="utf-8"), filename=str(source_path))
        classes = [n for n in tree.body if isinstance(n, ast.ClassDef) and n.name == "Text2SemanticDecoder"]
        if len(classes) != 1:
            return False
        replacements = {}
        for name in ("infer_panel_batch_infer", "infer_panel_naive"):
            candidates = [n for n in classes[0].body if isinstance(n, ast.FunctionDef) and n.name == name]
            if len(candidates) != 1 or candidates[0].decorator_list:
                return False
            fn = candidates[0]
            names = [arg.arg for arg in fn.args.args]
            if names[:5] != ["self", "x", "x_lens", "prompts", "bert_feature"]:
                return False
            loops = [n for n in ast.walk(fn) if isinstance(n, ast.For)
                     and isinstance(n.target, ast.Name) and n.target.id == "idx"
                     and ast.unparse(n.iter) == "tqdm(range(1500))"]
            if len(loops) != 1:
                return False
            marker = ast.Expr(value=ast.Call(func=ast.Name(id="_virtualchat_cancel_checkpoint", ctx=ast.Load()), args=[], keywords=[]))
            loops[0].body.insert(0, ast.copy_location(marker, loops[0].body[0]))
            unit = ast.fix_missing_locations(ast.Module(body=[fn], type_ignores=[]))
            scope = dict(vars(t2s_model))
            scope["_virtualchat_cancel_checkpoint"] = check
            exec(compile(unit, str(source_path), "exec"), scope)
            replacement = scope[name]
            if inspect.signature(replacement) != inspect.signature(getattr(cls, name)):
                return False
            replacements[name] = replacement
        # Only install once BOTH normal decoder routes have been verified.
        for name, replacement in replacements.items():
            setattr(cls, name, replacement)
        return True
    except (OSError, ValueError, TypeError, AttributeError, SyntaxError, ImportError):
        return False
