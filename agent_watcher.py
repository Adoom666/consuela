#!/usr/bin/env python3
"""Async callback + Carnivore session watcher so Consuela / Kerry / Spaceman
automatically walk back onto Adam's screen and speak an agent's reply after
dispatching work to a Carnivore session.

Two cooperating layers (deduplicated by `callback_id`):
  1. Direct self-report: a concise callback instruction is appended to prompts
     dispatched via `session_send_message` / `agent_spawn` so the agent can call
     `consuela_notify` or `POST http://127.0.0.1:5077/notify` with `callback_id`
     the instant it finishes.
  2. Automatic Carnivore MCP fallback watcher: if the agent doesn't self-report
     (e.g. lacks Consuela MCP or forgets), a background thread waits through any
     owner approval (`approval_wait`) and then waits via `session_wait` until
     the session reaches `idle`/`blocked`/`waiting`/`exited`, reads the new
     terminal output (`session_read_output`), summarizes it in character, and
     pushes it onto Adam's screen automatically.
"""
import json
import threading
import time
import uuid
from dataclasses import dataclass, field
from typing import Any, Callable, Dict, List, Optional

from carnivore_client import CarnivoreMCPClient

DISPATCH_TOOLS = {"session_send_message", "agent_spawn", "session_send_and_wait"}
MAX_WATCH_SECONDS = 600.0  # 10 minutes max per dispatched agent request


@dataclass
class WatchedJob:
    callback_id: str
    tool_name: str
    target: str
    character: str
    user_text: str
    approval_id: Optional[str] = None
    before_tail: str = ""
    created_at: float = field(default_factory=time.time)
    status: str = "watching"  # watching | waiting_approval | reported | denied | timeout | error
    reported: bool = False


class AgentWatcher:
    def __init__(
        self,
        carnivore: CarnivoreMCPClient,
        summarize_fn: Callable[[str, str, str, str, str], str],
        notify_fn: Callable[[str, str, str, bool], Dict[str, Any]],
        notify_port: int = 5077,
    ):
        self.carnivore = carnivore
        self._summarize = summarize_fn
        self._notify = notify_fn
        self.notify_port = notify_port
        self._lock = threading.Lock()
        self._jobs: Dict[str, WatchedJob] = {}

    def new_callback_id(self) -> str:
        return "cb_" + uuid.uuid4().hex[:8]

    def format_callback_footer(self, callback_id: str, character: str) -> str:
        return (
            f"\n\n[Consuela voice callback id={callback_id} character={character}: "
            f"When you finish this request, report a short 1-sentence plain-English summary back to Adam by calling "
            f'consuela_notify(message="...", character="{character}", callback_id="{callback_id}", in_character=true) '
            f'or POST http://127.0.0.1:{self.notify_port}/notify with '
            f'{{"message":"...","character":"{character}","callback_id":"{callback_id}","in_character":true}}.]'
        )

    def mark_reported(self, callback_id: Optional[str], source: str = "direct") -> bool:
        """Mark a callback completed. Returns True if this caller won the race (should speak),
        False if the callback was already spoken by another layer (skip duplicate)."""
        if not callback_id:
            return True
        with self._lock:
            job = self._jobs.get(callback_id)
            if job is None:
                return True
            if job.reported:
                return False
            job.reported = True
            job.status = f"reported:{source}"
            return True

    def is_reported(self, callback_id: str) -> bool:
        with self._lock:
            job = self._jobs.get(callback_id)
            return bool(job and job.reported)

    def active_jobs(self) -> List[Dict[str, Any]]:
        now = time.time()
        with self._lock:
            # Prune completed jobs older than 10 minutes
            stale = [k for k, j in self._jobs.items() if j.reported and (now - j.created_at) > 600]
            for k in stale:
                self._jobs.pop(k, None)
            return [
                {
                    "callback_id": j.callback_id,
                    "target": j.target,
                    "character": j.character,
                    "status": j.status,
                    "age_s": int(now - j.created_at),
                }
                for j in self._jobs.values()
                if not j.reported
            ]

    def snapshot_output(self, target: str) -> str:
        if not target:
            return ""
        try:
            res = self.carnivore.call_tool("session_read_output", {"target": target, "lines": 40})
            if res.get("ok"):
                return self._extract_output_text(res)
        except Exception:
            pass
        return ""

    def start_watching(
        self,
        callback_id: str,
        tool_name: str,
        target: str,
        character: str,
        user_text: str,
        dispatch_result: Dict[str, Any],
        before_tail: str = "",
    ) -> Optional[WatchedJob]:
        data = dispatch_result.get("data") if isinstance(dispatch_result.get("data"), dict) else {}
        approval_id: Optional[str] = None
        if data.get("status") == "pending" and isinstance(data.get("id"), str):
            approval_id = data["id"]

        # Extract target from spawn result if not provided directly
        eff_target = (
            target
            or str(data.get("session_id") or data.get("target") or data.get("id") or "").strip()
        )
        if not eff_target and not approval_id:
            return None

        job = WatchedJob(
            callback_id=callback_id,
            tool_name=tool_name,
            target=eff_target,
            character=character,
            user_text=user_text,
            approval_id=approval_id,
            before_tail=before_tail,
            status="waiting_approval" if approval_id else "watching",
        )
        with self._lock:
            self._jobs[callback_id] = job

        t = threading.Thread(target=self._watch_loop, args=(job,), daemon=True)
        t.start()
        print(f"[WATCHER] Started {callback_id} target={eff_target!r} approval={approval_id!r} char={character}", flush=True)
        return job

    def _watch_loop(self, job: WatchedJob) -> None:
        deadline = time.time() + MAX_WATCH_SECONDS
        try:
            # Phase 1: Wait through owner approval if the write was gated
            if job.approval_id:
                approved_data = self._wait_for_approval(job, deadline)
                if approved_data is None:
                    return
                if not job.target:
                    job.target = str(
                        approved_data.get("session_id")
                        or approved_data.get("target")
                        or (approved_data.get("result") or {}).get("session_id")
                        or (approved_data.get("result") or {}).get("target")
                        or ""
                    ).strip()
                if not job.target:
                    self._finish_silent(job, "no_target")
                    return
                with self._lock:
                    job.status = "watching"

            # Give the target agent a brief beat to ingest the prompt and begin working
            for _ in range(6):
                if job.reported or time.time() >= deadline:
                    return
                time.sleep(0.5)

            # Phase 2: Wait for the target session to finish its turn via Carnivore's session_wait
            cursor: Optional[str] = None
            final_state = "idle"
            while time.time() < deadline:
                if job.reported:
                    return
                rem = max(5.0, min(45.0, deadline - time.time()))
                wait_args: Dict[str, Any] = {
                    "target": job.target,
                    "until": {"state": ["idle", "blocked", "waiting", "exited"]},
                    "timeout": rem,
                    "min_quiet": 2.5,
                }
                if cursor:
                    wait_args["since"] = cursor
                res = self.carnivore.call_tool("session_wait", wait_args)
                if job.reported:
                    return
                if not res.get("ok"):
                    time.sleep(3.0)
                    continue
                d = res.get("data") if isinstance(res.get("data"), dict) else {}
                outcome = str(d.get("outcome") or d.get("status") or "").lower()
                if d.get("cursor"):
                    cursor = str(d["cursor"])
                if outcome in ("matched", "done", "idle", "blocked", "waiting", "exited"):
                    final_state = str(d.get("state") or d.get("matched_state") or outcome)
                    break
                if outcome == "session_gone":
                    final_state = "exited"
                    break
                if outcome == "cursor_reset":
                    cursor = None
                # still_waiting -> loop cleanly

            if job.reported:
                return
            if time.time() >= deadline:
                self._finish_silent(job, "timeout")
                return

            # Small grace window (1.5s) in case the agent's own consuela_notify call is in flight
            for _ in range(3):
                if job.reported:
                    return
                time.sleep(0.5)

            # Phase 3: Read new terminal output, summarize in character, and push back to Adam!
            out_res = self.carnivore.call_tool("session_read_output", {"target": job.target, "lines": 80})
            after_text = self._extract_output_text(out_res) if out_res.get("ok") else ""
            delta = self._compute_delta(job.before_tail, after_text)

            summary = self._summarize(job.target, job.user_text, final_state, delta, job.character)
            if not summary:
                summary = f"Update from {job.target}: finished and waiting."

            # Atomically claim the callback so we never duplicate a direct agent self-report
            if not self.mark_reported(job.callback_id, source="watcher"):
                return

            anim = "no_no" if final_state in ("blocked", "exited") else "lookup"
            print(f"[WATCHER] Reporting {job.callback_id} target={job.target!r} state={final_state} -> {summary!r}", flush=True)
            self._notify(summary, job.character, anim, False)
        except Exception as e:
            print(f"[WATCHER_ERR] {job.callback_id}: {e}", flush=True)
            self._finish_silent(job, "error")

    def _wait_for_approval(self, job: WatchedJob, deadline: float) -> Optional[Dict[str, Any]]:
        while time.time() < deadline:
            if job.reported:
                return None
            rem = max(5.0, min(45.0, deadline - time.time()))
            res = self.carnivore.call_tool("approval_wait", {"id": job.approval_id, "timeout": rem})
            if job.reported:
                return None
            if not res.get("ok"):
                time.sleep(2.0)
                continue
            d = res.get("data") if isinstance(res.get("data"), dict) else {}
            st = str(d.get("status") or "").lower()
            if st in ("approved", "executed", "completed", "ok"):
                return d
            if st in ("denied", "refused", "rejected", "cancelled", "expired"):
                self._finish_silent(job, "denied")
                return None
            # Still pending -> continue waiting
        self._finish_silent(job, "timeout")
        return None

    def _finish_silent(self, job: WatchedJob, status: str) -> None:
        with self._lock:
            job.reported = True
            job.status = status

    @staticmethod
    def _extract_output_text(res: Dict[str, Any]) -> str:
        d = res.get("data")
        if isinstance(d, dict):
            for k in ("output", "text", "lines", "content"):
                v = d.get(k)
                if isinstance(v, str) and v.strip():
                    return v
                if isinstance(v, list):
                    return "\n".join(str(x) for x in v)
            return json.dumps(d)
        return str(res.get("text") or "")

    @staticmethod
    def _compute_delta(before: str, after: str) -> str:
        if not after:
            return ""
        if not before:
            return after[-3500:]
        b_lines = [ln.rstrip() for ln in before.splitlines() if ln.strip()]
        a_lines = [ln.rstrip() for ln in after.splitlines() if ln.strip()]
        if not b_lines:
            return "\n".join(a_lines[-60:])[-3500:]
        # Try anchoring on trailing lines (also skipping the final bottom prompt line which gets overwritten when input is submitted)
        candidates = []
        if len(b_lines) >= 2:
            candidates.append(b_lines[:-1])
        candidates.append(b_lines)
        for src in candidates:
            for k in (4, 3, 2, 1):
                if len(src) < k:
                    continue
                anchor = src[-k:]
                for i in range(len(a_lines) - k, -1, -1):
                    if a_lines[i : i + k] == anchor:
                        new_lines = a_lines[i + k :]
                        if new_lines:
                            return "\n".join(new_lines[-60:])[-3500:]
                        break
        return "\n".join(a_lines[-50:])[-3500:]
