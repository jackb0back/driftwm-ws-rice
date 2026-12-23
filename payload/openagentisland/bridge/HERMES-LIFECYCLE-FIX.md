# Hermes lifecycle fix — 2026-10-06

The restored oai_hook.py forwarded Hermes event names to a Claude-only AgentService. Live replay reproduced a session staying idle after post_tool_call and surviving on_session_finalize.

The bridge now maps on_session_start→SessionStart, pre_llm_call→UserPromptSubmit, pre_tool_call→PreToolUse, post_tool_call→PostToolUse, on_session_end→Stop, on_session_finalize→SessionEnd. Hermes on_session_end fires per turn, not just on exit. User prompts are read from extra.user_message.

Hermes permission Deny now returns {action: block, message: ...}; Claude hookSpecificOutput was previously ignored by Hermes. Allow returns no directive and does NOT bypass Hermes native security checks. Claude responses are unchanged.

Verification actually executed:
- python3 bridge/test_hermes.py: 4 tests PASS (lifecycle mapping/prompt, Hermes deny/allow, Claude decisions).
- python3 bridge/test_hermes_live.py: 7 real socket/QML assertions PASS: idle, working, working, done, removed after linger, working on next turn, immediately removed on finalize.
- Existing test_safety.py: 13/13 PASS with XDG_RUNTIME_DIR set to a temporary directory. Never run this harness against the live runtime directory: it unlinks its socket.

Backup: bridge/backups/20261006-130205/oai_hook.py

Only bridge code changed; no config changes, no agent processes killed, no QML reload. Existing records from killed processes still depend on AgentService's five-minute staleness timer. Pending permissions rely on socket disconnect; process-aware crash cleanup was not added. OpenCode is outside this verified fix. Live IPC verifies model behavior, not the rendered appearance.
