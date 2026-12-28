#!/usr/bin/env python3
"""Append the same one-shot simulator probe to a clean disposable detached worktree."""
from pathlib import Path
import argparse
import subprocess

REFERENCE = "7130e7705c1ad68a9ec5f17ff04bc76e8bc906bf"
HERE = Path(__file__).resolve().parent


def git(root, *args):
    return subprocess.check_output(["git", "-C", root, *args], text=True).strip()


def inject(root):
    root = root.resolve(strict=True)
    if (not (root / ".git").is_file() or git(root, "branch", "--show-current")
            or root.name in ("ios", "v2", "candidate") or root.name.startswith("flat-")):
        raise ValueError("Use a new disposable detached git worktree")
    revision = git(root, "rev-parse", "HEAD")
    if revision == REFERENCE:
        path = "StrandiOS/App/RootTabView.swift"
        anchor = "        return Button {\n            if fanOpen {"
        assignment = "selection = item.tag"
        prefix, suffix = anchor.split("\n")
        replacement = prefix + """
            #if targetEnvironment(simulator)
            if !fanOpen && !active { NOOPFrameProbe.tap(item.tag) }
            #endif
""" + suffix
        flag = "--noop-coach-shell-qa"
    else:
        path = "App/Core/AppContent.swift"
        anchor = "                Button { selected = tab } label: {"
        assignment = "selected = tab"
        replacement = """                Button {
                    #if targetEnvironment(simulator)
                    if !active { NOOPFrameProbe.tap(tab == .today ? 0 : tab == .trends ? 1 : tab == .sleep ? 2 : -1) }
                    #endif
                    selected = tab
                } label: {"""
        flag = "--noop-qa"
    target = root / path
    if not target.is_file() or target.resolve() != target or target.stat().st_nlink != 1:
        raise ValueError("Expected an independent, regular tab source file")
    source = target.read_text()
    if source != git_blob(root, path) or "NOOPFrameProbe" in source:
        raise ValueError("Tab source is dirty or was already instrumented")
    if source.count(anchor) != 1 or assignment not in source[source.index(anchor):][:650]:
        raise ValueError("Tab handler changed. Review instrumentation placement.")
    probe = (HERE / "Probe.swift").read_text().replace("__LAB_FLAG__", flag).replace("__REVISION__", revision)
    target.write_text(source.replace(anchor, replacement) + "\n" + probe)
    print(f"{revision}  {path}  {flag}  tmp/noop-frame-probe.csv")


def git_blob(root, path):
    return subprocess.check_output(["git", "-C", root, "show", f"HEAD:{path}"], text=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("worktree", type=Path)
    inject(parser.parse_args().worktree)
