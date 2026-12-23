#!/usr/bin/env python3
"""Hermes regression tests. Never modifies the desktop's live socket."""
import json
import os
from pathlib import Path
import socket
import subprocess
import sys
import tempfile
import threading
import unittest
import oai_hook as hook


class HermesTests(unittest.TestCase):
    def test_lifecycle_translation(self):
        events = {
            'on_session_start': 'SessionStart',
            'pre_llm_call': 'UserPromptSubmit',
            'pre_tool_call': 'PreToolUse',
            'post_tool_call': 'PostToolUse',
            'on_session_end': 'Stop',
            'on_session_finalize': 'SessionEnd',
        }
        for event, expected in events.items():
            with self.subTest(event=event):
                msg = hook.base_msg({'hook_event_name': event, 'session_id': 'hermes-test',
                                     'cwd': '/tmp/project', 'extra': {'user_message': 'hello'}})
                self.assertEqual(msg['event'], expected)
                self.assertEqual(msg['session_id'], 'hermes-test')
        self.assertEqual(hook.base_msg({'hook_event_name': 'pre_llm_call',
                         'extra': {'user_message': 'hello'}})['message'], 'hello')

    def permission_roundtrip(self, event, decision):
        with tempfile.TemporaryDirectory(prefix='oai-test-') as tmp:
            server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
            server.bind(str(Path(tmp) / 'openagentisland.sock'))
            server.listen(1)
            server.settimeout(3)
            received = []
            def respond():
                conn, _ = server.accept()
                with conn:
                    data = b''
                    while b'\n' not in data:
                        data += conn.recv(4096)
                    received.append(json.loads(data))
                    conn.sendall((json.dumps({'decision': decision}) + '\n').encode())
            thread = threading.Thread(target=respond)
            thread.start()
            proc = subprocess.run([sys.executable, str(Path(hook.__file__)), 'permission'],
                input=json.dumps({'hook_event_name': event, 'session_id': 'test',
                                  'tool_name': 'terminal', 'tool_input': {'command': 'true'}}),
                text=True, capture_output=True, timeout=5,
                env={**os.environ, 'XDG_RUNTIME_DIR': tmp, 'OAI_PERMISSION_TIMEOUT': '1'})
            thread.join(4)
            server.close()
            self.assertEqual(proc.returncode, 0)
            self.assertEqual(len(received), 1)
            return proc.stdout.strip(), received[0]

    def test_hermes_deny_blocks(self):
        out, msg = self.permission_roundtrip('pre_tool_call', 'deny')
        self.assertEqual(json.loads(out), {'action': 'block', 'message': 'Denied from the island'})
        self.assertEqual(msg['event'], 'PreToolUse')

    def test_hermes_allow_keeps_native_security(self):
        out, _ = self.permission_roundtrip('pre_tool_call', 'allow')
        self.assertEqual(out, '')

    def test_claude_decisions_unchanged(self):
        for decision in ('allow', 'deny'):
            out, _ = self.permission_roundtrip('PreToolUse', decision)
            self.assertEqual(json.loads(out)['hookSpecificOutput']['permissionDecision'], decision)


if __name__ == '__main__':
    unittest.main()
