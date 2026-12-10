"""Run the desktop client's built-in compact command through Windows UI Automation."""

from collections import deque
from ctypes import WinDLL, create_unicode_buffer, wintypes
import os
from pathlib import PureWindowsPath
import re
from time import monotonic, sleep

import uiautomation as automation

from codex_logs import THREAD_ID

COMPACT_NAMES = {"compact", "/compact", "压缩", "压缩上下文", "压缩对话", "壓縮", "壓縮上下文", "精簡", "コンパクト"}
TRIM = " \r\n\t\u200b\ufeff"


def process_image(process_id):
    kernel = WinDLL("kernel32", use_last_error=True)
    kernel.OpenProcess.argtypes = (wintypes.DWORD, wintypes.BOOL, wintypes.DWORD)
    kernel.OpenProcess.restype = wintypes.HANDLE
    kernel.QueryFullProcessImageNameW.argtypes = (
        wintypes.HANDLE, wintypes.DWORD, wintypes.LPWSTR, wintypes.LPDWORD,
    )
    kernel.QueryFullProcessImageNameW.restype = wintypes.BOOL
    kernel.CloseHandle.argtypes = (wintypes.HANDLE,)
    handle = kernel.OpenProcess(0x1000, False, process_id)
    if not handle:
        return ""
    try:
        buffer = create_unicode_buffer(32768)
        length = wintypes.DWORD(len(buffer))
        return buffer.value.lower() if kernel.QueryFullProcessImageNameW(handle, 0, buffer, length) else ""
    finally:
        kernel.CloseHandle(handle)


def target_process(window, source):
    image = process_image(window.ProcessId)
    binary = PureWindowsPath(image).name
    if source == "antigravity":
        return binary == "antigravity.exe"
    return binary == "codex.exe" or (binary == "chatgpt.exe" and ("openai" in image or "codex" in image))


def controls(window):
    remaining = deque(window.GetChildren())
    descendants = []
    while remaining and len(descendants) < 2200:
        item = remaining.popleft()
        descendants.append(item)
        remaining.extend(item.GetChildren())
    return descendants


def point_in(window, rect, *, header=False):
    frame = window.BoundingRectangle
    x, y = (rect.left + rect.right) / 2, (rect.top + rect.bottom) / 2
    if header:
        return (frame.left + min(200, (frame.right - frame.left) * 0.24) <= x < frame.right
                and frame.top <= y < frame.top + 140)
    return frame.left <= x < frame.right and frame.top <= y < frame.bottom


def pattern_value(control, pattern_id, property_name):
    pattern = control.GetPattern(pattern_id)
    return getattr(pattern, property_name, None) if pattern else None


def editor_text(editor):
    value = pattern_value(editor, automation.PatternId.ValuePattern, "Value")
    if isinstance(value, str):
        return value.strip(TRIM)
    document = pattern_value(editor, automation.PatternId.TextPattern, "DocumentRange")
    if document:
        return document.GetText(4096).strip(TRIM)
    return None


def active_thread(window, descendants, target, unique_title):
    escaped_id = re.escape(target.thread_id)
    for node in descendants:
        if node.ControlTypeName != "DocumentControl":
            continue
        url = pattern_value(node, automation.PatternId.ValuePattern, "Value")
        if isinstance(url, str) and re.search(r"(?<![\w-])" + escaped_id + r"(?![\w-])", url, re.I):
            return True
    if not unique_title:
        return False
    expected = target.title.strip(TRIM)
    return window.Name.strip(TRIM) == expected or any(
        node.ControlTypeName in {"TextControl", "ButtonControl", "HeadingControl"}
        and node.Name.strip(TRIM) == expected
        and point_in(window, node.BoundingRectangle, header=True)
        for node in descendants
    )


def composer(window, descendants):
    editors = []
    center_y = (window.BoundingRectangle.top + window.BoundingRectangle.bottom) / 2
    for node in descendants:
        if node.ControlTypeName not in {"EditControl", "DocumentControl", "ComboBoxControl"} or not node.IsEnabled:
            continue
        rect = node.BoundingRectangle
        if rect.bottom < center_y or rect.right - rect.left < 160 or not point_in(window, rect):
            continue
        if node.IsKeyboardFocusable and editor_text(node) is not None:
            editors.append((rect.bottom, node))
    return max(editors, key=lambda editor: editor[0])[1] if editors else None


def is_compact_label(text):
    label = " ".join(text.strip(TRIM).lower().replace("’", "'").split())
    return label in COMPACT_NAMES or label.startswith((
        "compact compact this chat", "compact this chat's context", "压缩此对话的上下文",
        "压缩 压缩此对话", "压缩此聊天的上下文", "压缩 压缩此聊天", "壓縮這個聊天的上下文",
    ))


def command(descendants):
    for node in descendants:
        if (node.ControlTypeName not in {"ButtonControl", "ListItemControl", "MenuItemControl", "RadioButtonControl"}
                and not re.search(r"-option-\d+$", node.AutomationId)):
            continue
        if node.IsEnabled and (is_compact_label(node.Name) or any(
            child.ControlTypeName == "TextControl" and is_compact_label(child.Name)
            for child in node.GetChildren()
        )):
            return node
    return None


def same_window(handle):
    return automation.GetForegroundWindow() == handle


def activate_command(window, item):
    for pattern_id, method in (
        (automation.PatternId.InvokePattern, "Invoke"),
        (automation.PatternId.LegacyIAccessiblePattern, "DoDefaultAction"),
    ):
        pattern = item.GetPattern(pattern_id)
        if pattern and getattr(pattern, method)(waitTime=0):
            return True
    scroll = item.GetPattern(automation.PatternId.ScrollItemPattern)
    if item.IsOffscreen and scroll:
        scroll.ScrollIntoView(waitTime=0)
    rect = item.BoundingRectangle
    if item.IsOffscreen or not point_in(window, rect):
        return False
    x, y = (rect.left + rect.right) // 2, (rect.top + rect.bottom) // 2
    hit = automation.ControlFromPoint(x, y)
    item_id = item.GetRuntimeId()
    for _ in range(8):
        if not hit:
            return False
        if hit.GetRuntimeId() == item_id:
            if not same_window(window.NativeWindowHandle):
                return False
            cursor = automation.GetCursorPos()
            automation.Click(x, y, waitTime=0)
            automation.SetCursorPos(*cursor)
            return True
        hit = hit.GetParentControl()
    return False


def run_compact(source, target, unique_title):
    try:
        if source == "codex":
            if not THREAD_ID.fullmatch(target.thread_id):
                return "会话 ID 无效。"
            os.startfile(f"codex://threads/{target.thread_id}")
        else:
            if target.side_question:
                return "请在 Gemini 的 /btw 输入框手动执行 /compact。"
            with automation.UIAutomationInitializerInThread():
                windows = automation.GetRootControl().GetChildren()
                window = next((item for item in windows if target_process(item, source)), None)
                if not window or not automation.SetForegroundWindow(window.NativeWindowHandle):
                    return "请先打开 Gemini 的目标会话。"
        with automation.UIAutomationInitializerInThread():
            return _run_in_window(source, target, unique_title)
    except (OSError, RuntimeError, AttributeError, ValueError, automation.comtypes.COMError):
        return "无法连接到桌面客户端，请确认客户端已打开。"


def _run_in_window(source, target, unique_title):
    until = monotonic() + 5
    window = None
    editor = None
    while monotonic() < until:
        window = automation.GetForegroundControl()
        if window and target_process(window, source):
            descendants = controls(window)
            if active_thread(window, descendants, target, unique_title):
                editor = composer(window, descendants)
                if editor:
                    break
        sleep(0.2)

    if not editor:
        return "没有确认到目标会话的输入框。请打开相应会话后重试。"
    draft = editor_text(editor)
    query = "/compact" if source == "codex" else "/"
    if draft not in {"", "/", query}:
        return "输入框里有草稿。请先保存草稿后重试。"
    handle = window.NativeWindowHandle
    editor_id = editor.GetRuntimeId()
    editor.SetFocus()
    sleep(0.1)
    focus = automation.GetFocusedControl()
    if not same_window(handle) or not focus or focus.GetRuntimeId() != editor_id or editor_text(editor) != draft:
        return "没有聚焦到目标会话的输入框。"
    if draft:
        automation.SendKeys("{Ctrl}{End}" + "{Backspace}" * len(draft), waitTime=0)
    for character in query:
        if not same_window(handle):
            return "客户端窗口已切换。"
        automation.SendKeys(character, interval=0.032, waitTime=0)

    until = monotonic() + 2
    while monotonic() < until and same_window(handle):
        descendants = controls(window)
        if not active_thread(window, descendants, target, unique_title):
            return "当前会话已切换。"
        draft = editor_text(editor)
        if draft != query:
            replacement = composer(window, descendants)
            if replacement and replacement.ControlTypeName == "ComboBoxControl":
                editor = replacement
                editor_id = editor.GetRuntimeId()
                draft = editor_text(editor)
        if draft is not None and not query.startswith(draft):
            return "客户端输入框已经改变。"
        item = command(descendants) if draft == query else None
        if item and same_window(handle):
            focus = automation.GetFocusedControl()
            if source == "codex" and focus and focus.GetRuntimeId() == item.GetRuntimeId():
                # Chromium can expose the highlighted option as focus while the editor receives keys.
                automation.SendKeys("{Enter}", waitTime=0)
                return ""
            if activate_command(window, item):
                return _submit_gemini_chip(window, editor, editor_id) if source == "antigravity" else ""
        sleep(0.12)

    if same_window(handle) and active_thread(window, controls(window), target, unique_title):
        focus = automation.GetFocusedControl()
        draft = editor_text(editor)
        if focus and focus.GetRuntimeId() == editor_id and draft and query.startswith(draft):
            automation.SendKeys("{Esc}", waitTime=0)
            focus = automation.GetFocusedControl()
            if focus and focus.GetRuntimeId() == editor_id and editor_text(editor) == draft:
                automation.SendKeys("{Ctrl}{End}" + "{Backspace}" * len(draft), waitTime=0)
    return "未找到可执行的 /compact。请确认会话空闲，并查看客户端的命令菜单。"


def _submit_gemini_chip(window, editor, editor_id):
    # Antigravity inserts a command chip. Submit only when the accessible composer exposes that chip.
    handle = window.NativeWindowHandle
    until = monotonic() + 1
    while monotonic() < until and same_window(handle):
        focus = automation.GetFocusedControl()
        chip = any(
            item.ControlTypeName in {"ButtonControl", "ListItemControl"}
            and item.Name.strip(TRIM).lower() in COMPACT_NAMES
            for item in controls(editor)
        )
        if chip and focus and focus.GetRuntimeId() == editor_id and editor_text(editor) in {"", "/compact"}:
            automation.SendKeys("{Enter}", waitTime=0)
            return ""
        sleep(0.10)
    return "已选择 /compact。请在 Gemini 中检查命令并提交。"
