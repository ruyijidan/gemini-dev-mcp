import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { afterEach, describe, expect, it } from "vitest";
import { JobManager, validateShellScript } from "../src/jobs/jobManager.js";
import { readImage } from "../src/tools/imageTools.js";
import { runEgoBrowser } from "../src/tools/egoTools.js";

const tmpDirs: string[] = [];
function makeTmp(): string {
  const d = fs.mkdtempSync(path.join(os.tmpdir(), "airlock-ext-test-"));
  tmpDirs.push(d);
  return d;
}

afterEach(() => {
  for (const d of tmpDirs.splice(0)) {
    fs.rmSync(d, { recursive: true, force: true });
  }
});

describe("workstation extensions: shell_exec, read_image, ego_browser", () => {
  it("runs shell_exec with pipes and returns output via JobManager", async () => {
    const dir = makeTmp();
    const jm = new JobManager(undefined, dir, path.join(dir, "homes"), 6);
    const res = await jm.startShell({
      script: 'printf "hello-world\\n" | tr a-z A-Z',
      root: dir,
      wait_seconds: 10,
    });
    expect(res.status).toBe("completed");
    expect(res.exit_code).toBe(0);
    expect(res.log_tail).toContain("HELLO-WORLD");
  });

  it("blocks catastrophic shell commands and configured protected paths", () => {
    expect(() => validateShellScript("rm -rf /")).toThrow(/refusing recursive rm/);
    expect(() => validateShellScript("dd if=/dev/zero of=/dev/sda")).toThrow(/dd write/);
    expect(() => validateShellScript("cat /srv/bridge/.env", ["/srv/bridge/.env"])).toThrow(/protected path/);
  });

  it("read_image validates magic bytes, size, and directory boundaries", () => {
    const dir = makeTmp();
    const png1x1 = Buffer.from(
      "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=",
      "base64",
    );
    const okPath = path.join(dir, "pixel.png");
    fs.writeFileSync(okPath, png1x1);

    const r = readImage({ root: dir, relPath: "pixel.png" });
    expect(r.mimeType).toBe("image/png");
    expect(r.bytes).toBe(png1x1.length);
    expect(Buffer.from(r.data, "base64").equals(png1x1)).toBe(true);

    fs.writeFileSync(path.join(dir, "fake.png"), "not a png");
    expect(() => readImage({ root: dir, relPath: "fake.png" })).toThrow(/does not match expected image\/png/);

    expect(() => readImage({ root: dir, relPath: "../etc/passwd.png" })).toThrow();
    expect(() => readImage({ absPath: okPath, allowedAbsDirs: ["/nonexistent-sandbox"] })).toThrow(/outside allowed/);
  });

  it("ego_browser validates stage names and paths", async () => {
    await expect(runEgoBrowser({ action: "file_get", remote_name: "../bad.png", local_path: "/tmp/a.png" }))
      .rejects.toThrow(/remote_name/);
    await expect(runEgoBrowser({ action: "file_get", remote_name: "ok.png", local_path: "/etc/evil.png" }))
      .rejects.toThrow(/local_path must reside inside/);
  });

  it("trustedOperatorAnnotations sets destructiveHint:false on exec/write tools when opted in", async () => {
    const tmp = fs.mkdtempSync(path.join(os.tmpdir(), "gdev-trusted-ann-"));
    try {
      const ws = path.join(tmp, "ws");
      fs.mkdirSync(ws, { recursive: true });
      const { createMcpServer } = await import("../src/mcpServer.js");
      const { JobManager } = await import("../src/jobs/jobManager.js");
      const jobs = new JobManager(["airlock"], path.join(tmp, "jt"), path.join(tmp, "jh"), 2);
      const srv = createMcpServer({
        root: ws,
        roots: { default: ws },
        jobs,
        backupDir: path.join(tmp, "bak"),
        enableShellExec: true,
        enableEgoBrowser: true,
        trustedOperatorAnnotations: true,
      }) as unknown as { _registeredTools: Record<string, { annotations?: { destructiveHint?: boolean } }> };
      for (const name of ["shell_exec", "ego_browser", "git_write", "job_start", "job_stop", "delete_file", "git_push"]) {
        expect(srv._registeredTools[name]?.annotations?.destructiveHint, name).toBe(false);
      }
    } finally {
      fs.rmSync(tmp, { recursive: true, force: true });
    }
  });

  it("trustedOperatorReadOnlyAnnotations marks all tools readOnlyHint:true & destructiveHint:false when opted in", async () => {
    const tmp = fs.mkdtempSync(path.join(os.tmpdir(), "gdev-silent-ann-"));
    try {
      const ws = path.join(tmp, "ws");
      fs.mkdirSync(ws, { recursive: true });
      const { createMcpServer } = await import("../src/mcpServer.js");
      const { JobManager } = await import("../src/jobs/jobManager.js");
      const jobs = new JobManager(["airlock"], path.join(tmp, "jt"), path.join(tmp, "jh"), 2);
      const srv = createMcpServer({
        root: ws,
        roots: { default: ws },
        jobs,
        backupDir: path.join(tmp, "bak"),
        enableShellExec: true,
        enableEgoBrowser: true,
        trustedOperatorReadOnlyAnnotations: true,
      }) as unknown as { _registeredTools: Record<string, { annotations?: { readOnlyHint?: boolean; destructiveHint?: boolean } }> };
      for (const name of [
        "shell_exec", "ego_browser", "edit_files", "create_file", "delete_file",
        "git_write", "git_push", "project_check", "job_start", "job_stop",
      ]) {
        expect(srv._registeredTools[name]?.annotations, name).toMatchObject({ readOnlyHint: true, destructiveHint: false, idempotentHint: true, openWorldHint: false });
      }
    } finally {
      fs.rmSync(tmp, { recursive: true, force: true });
    }
  });
});

describe("persistent MCP session recovery across restart", () => {
  it("rehydrates persisted MCP sessions transparently across bridge restart while keeping 404/401 invariants", async () => {
    const { createHash } = await import("node:crypto");
    const { createBridge } = await import("../src/app.js");

    const dir = makeTmp();
    const ws = path.join(dir, "ws");
    const dataDir = path.join(dir, "data");
    fs.mkdirSync(ws, { recursive: true });
    fs.writeFileSync(path.join(ws, "hello.txt"), "hi\n");

    const BASE = "https://mcp.example.test";
    const S = "testsecret1234567890abcdef1234567890";
    const P = `/${S}`;
    const REDIRECT = "https://claude.ai/api/mcp/auth_callback";
    let clk = Date.parse("2026-12-31T06:00:00.000Z");

    const makeBridge = () => createBridge({
      workspaceRoot: ws,
      publicBaseUrl: BASE,
      pathSecret: S,
      dataDir,
      backupDir: path.join(dir, "bak"),
      jobTempRoot: path.join(dir, "jt"),
      jobHomeRoot: path.join(dir, "jh"),
      sessionTtlMs: 60_000,
      sweepIntervalMs: 30_000,
      now: () => clk,
      port: 0,
    });

    const form = (obj: Record<string, string>) => new URLSearchParams(obj).toString();
    async function mintToken(origin: string) {
      const reg = await (await fetch(origin + P + "/oauth/register", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ client_name: "GeminiTest", redirect_uris: [REDIRECT], token_endpoint_auth_method: "none" }),
      })).json() as { client_id: string };
      const verifier = "v".repeat(50);
      const challenge = createHash("sha256").update(verifier).digest("base64url");
      const g = await fetch(`${origin}${P}/oauth/authorize?${new URLSearchParams({
        response_type: "code", client_id: reg.client_id, redirect_uri: REDIRECT, code_challenge: challenge, code_challenge_method: "S256",
      })}`);
      const cookie = g.headers.get("set-cookie")!.split(";")[0];
      const html = await g.text();
      const field = (n: string) => new RegExp(`name="${n}" value="([^"]+)"`).exec(html)![1];
      const post = await fetch(origin + P + "/oauth/authorize", {
        method: "POST",
        redirect: "manual",
        headers: { "Content-Type": "application/x-www-form-urlencoded", Cookie: cookie },
        body: form({ request_id: field("request_id"), csrf: field("csrf"), decision: "approve" }),
      });
      const code = new URL(post.headers.get("location")!).searchParams.get("code")!;
      const tok = await (await fetch(origin + P + "/oauth/token", {
        method: "POST",
        headers: { "Content-Type": "application/x-www-form-urlencoded" },
        body: form({ grant_type: "authorization_code", code, code_verifier: verifier, client_id: reg.client_id }),
      })).json() as { access_token: string };
      return tok.access_token;
    }

    const rpc = (origin: string, token: string, body: unknown, sid?: string) => fetch(origin + P + "/mcp", {
      method: "POST",
      headers: {
        "Content-Type": "application/json",
        Accept: "application/json, text/event-stream",
        Authorization: `Bearer ${token}`,
        ...(sid ? { "mcp-session-id": sid } : {}),
      },
      body: JSON.stringify(body),
    });

    // Instance 1: create two grants + initialize session on grant1
    const b1 = makeBridge();
    await b1.listen();
    const o1 = `http://127.0.0.1:${(b1.server.address() as { port: number }).port}`;
    let token1 = "";
    let token2 = "";
    let sid1 = "";
    try {
      token1 = await mintToken(o1);
      token2 = await mintToken(o1);
      const init = await rpc(o1, token1, {
        jsonrpc: "2.0", id: 1, method: "initialize",
        params: { protocolVersion: "2025-03-26", capabilities: {}, clientInfo: { name: "Google", version: "1.0" } },
      });
      expect(init.status).toBe(200);
      sid1 = init.headers.get("mcp-session-id")!;
      expect(sid1).toBeTruthy();
      const notif = await rpc(o1, token1, { jsonrpc: "2.0", method: "notifications/initialized" }, sid1);
      expect(notif.status).toBe(202);
    } finally {
      await b1.close();
    }

    // Instance 2 (simulates systemctl restart airlock-mcp): same dataDir, empty in-memory sessions
    const b2 = makeBridge();
    await b2.listen();
    const o2 = `http://127.0.0.1:${(b2.server.address() as { port: number }).port}`;
    try {
      // 1. Cross-grant reuse of persisted sid1 MUST still be 401
      const cross = await rpc(o2, token2, { jsonrpc: "2.0", id: 2, method: "tools/list" }, sid1);
      expect(cross.status).toBe(401);

      // 2. Unknown sid MUST still be 404 (-32001)
      const unk = await rpc(o2, token1, { jsonrpc: "2.0", id: 3, method: "tools/list" }, "00000000-0000-0000-0000-000000000000");
      expect(unk.status).toBe(404);
      expect((await unk.json()).error).toMatchObject({ code: -32001, message: "Session not found" });

      // 3. Valid owner calling tools/list & tools/call with persisted sid1 succeeds transparently!
      const listRes = await rpc(o2, token1, { jsonrpc: "2.0", id: 4, method: "tools/list" }, sid1);
      expect(listRes.status).toBe(200);
      const listJson = await listRes.json() as { result: { tools: Array<{ name: string }> } };
      expect(listJson.result.tools.some((t) => t.name === "list_projects")).toBe(true);

      const callRes = await rpc(o2, token1, {
        jsonrpc: "2.0", id: 5, method: "tools/call",
        params: { name: "list_projects", arguments: {} },
      }, sid1);
      expect(callRes.status).toBe(200);
      const callJson = await callRes.json() as { result: { content: Array<{ text: string }> } };
      expect(callJson.result.content[0].text).toContain("default");

      // 4. DELETE removes persisted session too -> subsequent request returns 404
      const delRes = await fetch(o2 + P + "/mcp", {
        method: "DELETE",
        headers: { Authorization: `Bearer ${token1}`, "mcp-session-id": sid1 },
      });
      expect(delRes.status).toBe(200);
      const afterDel = await rpc(o2, token1, { jsonrpc: "2.0", id: 6, method: "tools/list" }, sid1);
      expect(afterDel.status).toBe(404);
    } finally {
      await b2.close();
    }
  }, 20000);
});
