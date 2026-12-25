import { spawn } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import process from "node:process";
import react from "@vitejs/plugin-react";
import { defineConfig, type Plugin } from "vite";
import { compactStrings, withEnglishFallback } from "./scripts/compact-strings.mjs";

const host = process.env.TAURI_DEV_HOST;
const repoRoot = path.resolve(__dirname, "..");

/**
 * 单独用浏览器开 vite 调界面时（不经过 Tauri），让 /__tokei/collect 跑一遍仓库里的
 * usage.30s.py，/__tokei/file 只读地取 `~/.tokei/<name>`（额度曲线的历史等），前端照常拿到真实数据。
 * 写文件、凭据这些仍然是空操作。只在 dev server 里生效，不进打包产物。
 */
function devCollector(): Plugin {
  return {
    name: "tokei-dev-collector",
    apply: "serve",
    configureServer(server) {
      server.middlewares.use("/__tokei/file", (req, res) => {
        const name = new URL(req.url ?? "", "http://localhost").searchParams.get("name") ?? "";
        // 与 Rust 侧 store::checked_name 同一规则：只认 ~/.tokei 下的单层文件名。
        if (!/^[A-Za-z0-9_-][A-Za-z0-9._-]{0,79}$/.test(name)) {
          res.statusCode = 400;
          res.end();
          return;
        }
        fs.readFile(path.join(os.homedir(), ".tokei", name), (err, data) => {
          res.statusCode = err ? 404 : 200;
          res.setHeader("Content-Type", "text/plain; charset=utf-8");
          res.end(err ? "" : data);
        });
      });
      server.middlewares.use("/__tokei/collect", (req, res) => {
        const url = new URL(req.url ?? "", "http://localhost");
        const args = url.searchParams.getAll("arg");
        const python = process.env.TOKEI_PYTHON || (process.platform === "win32" ? "python" : "python3");
        const child = spawn(python, [path.join(repoRoot, "usage.30s.py"), ...args], {
          env: { ...process.env, PYTHONUTF8: "1", PYTHONIOENCODING: "utf-8" },
        });
        const out: Buffer[] = [];
        const err: Buffer[] = [];
        child.stdout.on("data", (chunk: Buffer) => out.push(chunk));
        child.stderr.on("data", (chunk: Buffer) => err.push(chunk));
        child.on("close", (code) => {
          res.statusCode = code === 0 ? 200 : 500;
          res.setHeader("Content-Type", "text/plain; charset=utf-8");
          res.end(Buffer.concat(code === 0 ? out : err));
        });
      });
    },
  };
}

// Preserve the same lazy, one-file-per-language imports used in development.
function compactDictionaries(): Plugin {
  return {
    name: "tokei-compact-dictionaries",
    apply: "build",
    config: () => ({ define: { __TOKEI_BUNDLED_ENGLISH__: "true" } }),
    enforce: "pre",
    load(id) {
      if (!id.endsWith(".lproj/Localizable.strings?raw")) return;
      const file = id.slice(0, -"?raw".length);
      this.addWatchFile(file);
      const source = fs.readFileSync(file, "utf8");
      let text: string;
      if (["ja.lproj", "ko.lproj", "fr.lproj"].includes(path.basename(path.dirname(file)))) {
        const english = path.resolve(path.dirname(file), "../en.lproj/Localizable.strings");
        this.addWatchFile(english);
        text = withEnglishFallback(fs.readFileSync(english, "utf8"), source);
      } else {
        text = compactStrings(source);
      }
      return "export default " + JSON.stringify(text);
    },
  };
}

// https://vite.dev/config/
export default defineConfig(() => ({
  plugins: [react(), compactDictionaries(), devCollector()],
  clearScreen: false,
  build: { manifest: true },
  server: {
    port: 1420,
    strictPort: true,
    host: host || false,
    hmr: host ? { protocol: "ws", host, port: 1421 } : undefined,
    watch: { ignored: ["**/src-tauri/**"] },
    // 词表直接读 Mac 版的 Tokei/Localization，在仓库根目录下。
    fs: { allow: [repoRoot] },
  },
}));
