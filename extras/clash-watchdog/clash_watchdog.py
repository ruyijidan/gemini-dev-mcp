#!/usr/bin/env python3
"""
Clash Verge / mihomo auto-failover watchdog.

Keeps a selector proxy group locked onto a fast, healthy node from a preferred
candidate pool (explicit list or regex), only switching when the active node
times out, exceeds max_delay_ms, or leaves the pool (configurable).
Zero third-party dependencies (Python 3.9+ stdlib + curl).
"""

from __future__ import annotations

import argparse
import concurrent.futures
import json
import os
import re
import subprocess
import sys
import time
import urllib.parse

DEFAULT_CONFIG_PATH = os.path.expanduser("~/.config/clash-watchdog/config.json")
DEFAULT_LOG_PATH = os.path.expanduser("~/.local/state/clash-watchdog/watchdog.log")
DEFAULT_TEST_URL = "https://www.gstatic.com/generate_204"
DEFAULT_VERGE_SECRET = "set-your-secret"


def default_unix_socket() -> str:
    uid = os.getuid() if hasattr(os, "getuid") else 501
    return f"/var/run/clash-verge-service/users/{uid}/verge-mihomo.sock"


def parse_bool(value, default: bool) -> bool:
    if isinstance(value, bool):
        return value
    if value is None:
        return default
    s = str(value).strip().lower()
    if s in ("1", "true", "yes", "on"):
        return True
    if s in ("0", "false", "no", "off"):
        return False
    return default


def parse_int(value, default: int) -> int:
    if value is None or value == "":
        return default
    try:
        return int(value)
    except (TypeError, ValueError):
        return default


def load_config(config_path: str | None) -> dict:
    path = config_path or os.environ.get("CLASH_WATCHDOG_CONFIG") or DEFAULT_CONFIG_PATH
    file_cfg: dict = {}
    if path and os.path.exists(path):
        with open(path, "r", encoding="utf-8") as f:
            raw = json.load(f)
            if isinstance(raw, dict):
                file_cfg = raw

    api_url = (os.environ.get("CLASH_API_URL") or file_cfg.get("api_url") or "").strip().rstrip("/")
    sock_raw = os.environ.get("CLASH_SOCK")
    if sock_raw is None:
        sock_raw = file_cfg.get("socket", "")
    sock = os.path.expanduser(str(sock_raw).strip()) if sock_raw else ("" if api_url else default_unix_socket())

    if "CLASH_SECRET" in os.environ:
        secret = os.environ["CLASH_SECRET"]
    elif "secret" in file_cfg:
        secret = str(file_cfg["secret"] or "")
    else:
        secret = DEFAULT_VERGE_SECRET if (sock and not api_url) else ""

    group = (os.environ.get("CLASH_GROUP") or file_cfg.get("group") or "节点选择").strip()

    env_nodes = os.environ.get("CLASH_NODES")
    if env_nodes is not None and env_nodes.strip():
        nodes = [n.strip() for n in env_nodes.split(",") if n.strip()]
    else:
        raw_nodes = file_cfg.get("nodes") or []
        nodes = [str(n).strip() for n in raw_nodes if str(n).strip()]

    node_regex = (os.environ.get("CLASH_NODE_REGEX") or file_cfg.get("node_regex") or "").strip()
    if not nodes and not node_regex:
        node_regex = r"(?i)(united\s*states|美国|\bUS\b)"

    test_url = (os.environ.get("CLASH_TEST_URL") or file_cfg.get("test_url") or DEFAULT_TEST_URL).strip()
    max_delay_ms = parse_int(os.environ.get("CLASH_MAX_DELAY_MS", file_cfg.get("max_delay_ms")), 1200)
    probe_timeout_ms = parse_int(os.environ.get("CLASH_TIMEOUT_MS", file_cfg.get("probe_timeout_ms")), 3500)
    stay_in_pool = parse_bool(os.environ.get("CLASH_STAY_IN_POOL", file_cfg.get("stay_in_pool")), True)

    log_raw = os.environ.get("CLASH_LOG") or file_cfg.get("log_path") or DEFAULT_LOG_PATH
    log_path = os.path.expanduser(str(log_raw).strip())

    return {
        "config_path": path,
        "api_url": api_url,
        "socket": sock,
        "secret": secret,
        "group": group,
        "nodes": nodes,
        "node_regex": node_regex,
        "test_url": test_url,
        "max_delay_ms": max(100, max_delay_ms),
        "probe_timeout_ms": max(500, probe_timeout_ms),
        "stay_in_pool": stay_in_pool,
        "log_path": log_path,
    }


class MihomoClient:
    def __init__(self, cfg: dict):
        self.api_url = cfg["api_url"]
        self.socket = cfg["socket"]
        self.secret = cfg["secret"]

    def endpoint_label(self) -> str:
        return self.api_url if self.api_url else f"unix:{self.socket}"

    def is_available(self) -> bool:
        if self.api_url:
            return True
        return bool(self.socket) and os.path.exists(self.socket)

    def request(self, method: str, path: str, body: dict | None = None, timeout: float = 6.0) -> dict:
        cmd = ["curl", "-sS", "--fail", "--max-time", str(timeout), "-X", method]
        if self.api_url:
            url = f"{self.api_url}{path}"
        else:
            cmd += ["--unix-socket", self.socket]
            url = f"http://localhost{path}"
        if self.secret:
            cmd += ["-H", f"Authorization: Bearer {self.secret}"]
        if body is not None:
            cmd += ["-H", "Content-Type: application/json", "-d", json.dumps(body, ensure_ascii=False)]
        cmd.append(url)
        out = subprocess.check_output(cmd, text=True, stderr=subprocess.DEVNULL)
        return json.loads(out) if out.strip() else {}

    def get_proxies(self) -> dict:
        return self.request("GET", "/proxies").get("proxies", {})

    def probe_delay(self, node: str, test_url: str, timeout_ms: int) -> int | None:
        try:
            q_node = urllib.parse.quote(node, safe="")
            q_url = urllib.parse.quote(test_url, safe="")
            curl_timeout = max(3.0, timeout_ms / 1000.0 + 1.5)
            res = self.request(
                "GET",
                f"/proxies/{q_node}/delay?timeout={timeout_ms}&url={q_url}",
                timeout=curl_timeout,
            )
            d = res.get("delay")
            return d if isinstance(d, int) and d > 0 else None
        except Exception:
            return None

    def switch_group(self, group: str, node: str) -> None:
        q_group = urllib.parse.quote(group, safe="")
        self.request("PUT", f"/proxies/{q_group}", {"name": node})


META_PROXY_TYPES = {
    "Selector",
    "URLTest",
    "Fallback",
    "LoadBalance",
    "Direct",
    "Reject",
    "RejectDrop",
    "Pass",
    "Compatible",
}


def resolve_candidates(cfg: dict, proxies: dict, grp: dict) -> list[str]:
    group_members = grp.get("all") or []
    member_set = set(group_members)
    if cfg["nodes"]:
        return [n for n in cfg["nodes"] if n in proxies and (not member_set or n in member_set)]
    pattern = cfg["node_regex"]
    if not pattern:
        return []
    rx = re.compile(pattern)
    source = group_members if group_members else list(proxies.keys())
    return [
        n
        for n in source
        if n in proxies
        and proxies[n].get("type") not in META_PROXY_TYPES
        and rx.search(n)
    ]


def write_log(log_path: str, msg: str, verbose: bool = False) -> None:
    ts = time.strftime("%Y-%m-%d %H:%M:%S")
    line = f"[{ts}] {msg}"
    if verbose:
        print(line)
    if not log_path:
        return
    try:
        parent = os.path.dirname(log_path)
        if parent:
            os.makedirs(parent, exist_ok=True)
        with open(log_path, "a", encoding="utf-8") as f:
            f.write(line + "\n")
    except OSError as exc:
        if verbose:
            print(f"[WARN] failed to write log {log_path}: {exc}", file=sys.stderr)


def probe_all(client: MihomoClient, candidates: list[str], test_url: str, timeout_ms: int) -> list[tuple[int, str]]:
    if not candidates:
        return []
    results: list[tuple[int, str]] = []
    workers = min(6, max(1, len(candidates)))
    with concurrent.futures.ThreadPoolExecutor(max_workers=workers) as pool:
        futs = {pool.submit(client.probe_delay, n, test_url, timeout_ms): n for n in candidates}
        for fut, node in futs.items():
            d = fut.result()
            if d is not None:
                results.append((d, node))
    results.sort(key=lambda item: (item[0], item[1]))
    return results


def run_list(cfg: dict, client: MihomoClient) -> int:
    print(f"Endpoint : {client.endpoint_label()}")
    print(f"Config   : {cfg['config_path']} ({'loaded' if os.path.exists(cfg['config_path']) else 'defaults'})")
    if not client.is_available():
        print("Status   : control socket/endpoint not available", file=sys.stderr)
        return 1
    try:
        proxies = client.get_proxies()
    except Exception as exc:
        print(f"Status   : failed to query /proxies ({exc})", file=sys.stderr)
        return 1

    selectors = [name for name, info in proxies.items() if info.get("type") == "Selector"]
    print(f"Selectors: {', '.join(selectors) if selectors else '(none)'}")
    grp = proxies.get(cfg["group"])
    if not grp:
        print(f"Group    : {cfg['group']} (NOT FOUND)", file=sys.stderr)
        return 1
    candidates = resolve_candidates(cfg, proxies, grp)
    print(f"Group    : {cfg['group']} (now: {grp.get('now')})")
    print(f"Policy   : max_delay_ms={cfg['max_delay_ms']}, stay_in_pool={cfg['stay_in_pool']}")
    print(f"Matched  : {len(candidates)} candidate(s)")
    for idx, n in enumerate(candidates, 1):
        print(f"  {idx}. {n}")
    return 0


def run_once(cfg: dict, client: MihomoClient, dry_run: bool = False, verbose: bool = False) -> int:
    if not client.is_available():
        if verbose:
            print(f"Skip: control endpoint unavailable ({client.endpoint_label()})")
        return 0
    try:
        proxies = client.get_proxies()
    except Exception as exc:
        if verbose:
            print(f"Skip: failed to fetch /proxies ({exc})", file=sys.stderr)
        return 0

    grp = proxies.get(cfg["group"])
    if not grp:
        if verbose:
            print(f"Skip: group {cfg['group']!r} not found", file=sys.stderr)
        return 0

    candidates = resolve_candidates(cfg, proxies, grp)
    if not candidates:
        write_log(cfg["log_path"], f"WARN: no candidate nodes matched in [{cfg['group']}]", verbose=verbose)
        return 0

    cur = grp.get("now")
    in_pool = cur in candidates
    if not in_pool and not cfg["stay_in_pool"]:
        if verbose:
            print(f"Skip: current node {cur!r} is outside pool and stay_in_pool=false")
        return 0

    cur_d = client.probe_delay(cur, cfg["test_url"], cfg["probe_timeout_ms"]) if cur else None
    if in_pool and cur_d is not None and cur_d < cfg["max_delay_ms"]:
        if verbose:
            print(f"OK [{cfg['group']}]: {cur} ({cur_d} ms < {cfg['max_delay_ms']} ms)")
        return 0

    results = probe_all(client, candidates, cfg["test_url"], cfg["probe_timeout_ms"])
    if not results:
        write_log(
            cfg["log_path"],
            f"WARN: all {len(candidates)} candidate nodes timed out (current={cur}, delay={cur_d})",
            verbose=verbose,
        )
        return 0

    if verbose:
        summary = ", ".join(f"{n}={d}ms" for d, n in results)
        print(f"Probed: {summary}")

    best_d, best_n = results[0]
    if best_n == cur:
        if verbose:
            print(f"Keep [{cfg['group']}]: {cur} is already fastest ({best_d} ms)")
        return 0

    if dry_run:
        print(f"DRY-RUN SWITCH [{cfg['group']}]: {cur} (delay={cur_d}) -> {best_n} ({best_d} ms)")
        return 0

    client.switch_group(cfg["group"], best_n)
    write_log(
        cfg["log_path"],
        f"SWITCH [{cfg['group']}]: {cur} (delay={cur_d}) -> {best_n} ({best_d} ms)",
        verbose=verbose,
    )
    return 0


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Clash Verge / mihomo auto-failover watchdog")
    parser.add_argument("--config", help=f"Path to JSON config (default: {DEFAULT_CONFIG_PATH})")
    parser.add_argument("--list", action="store_true", help="Inspect endpoint, groups, and matched nodes")
    parser.add_argument("--dry-run", action="store_true", help="Probe delays and print switch decision without switching")
    parser.add_argument("--verbose", "-v", action="store_true", help="Print status details to stdout")
    args = parser.parse_args(argv)

    cfg = load_config(args.config)
    client = MihomoClient(cfg)
    if args.list:
        return run_list(cfg, client)
    return run_once(cfg, client, dry_run=args.dry_run, verbose=args.verbose or args.dry_run)


if __name__ == "__main__":
    raise SystemExit(main())
