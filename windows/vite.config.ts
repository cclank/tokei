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

function previewArgsAllowed(args: string[]): boolean {
  const [command, flag, period, extra] = args;
  if (command === "--json" && flag === "--no-sync-snapshot") {
    return args.length === 2 || (args.length === 3 && period === "--local-only");
  }
  if (command === "--dashboard" && flag === "--period") {
    return (args.length === 3 && /^(1d|7d|30d|365d|all|\d{4})$/.test(period)) ||
      (args.length === 4 && /^\d{4}$/.test(period) && extra === "--separate-cursor");
  }
  if (command === "--projects") return args.length === 1 || (args.length === 2 && flag === "--prefer-cache");
  return args.length === 1 && ["--quota-detail", "--update-prices", "--update-unknown"].includes(command);
}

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
      // The development server may also serve a Tauri device on a LAN.
      // Only its same-origin local UI may see host data or launch a collector.
      server.middlewares.use("/__tokei", (req, res, next) => {
        const { host, origin } = req.headers;
        res.setHeader("Cache-Control", "no-store");
        res.setHeader("X-Content-Type-Options", "nosniff");
        if (req.method !== "GET" || req.headers["x-tokei-dev"] !== "1" ||
            !["127.0.0.1", "::1", "::ffff:127.0.0.1"].includes(req.socket.remoteAddress ?? "") ||
            !host || !["localhost:1420", "127.0.0.1:1420", "[::1]:1420"].includes(host) ||
            (origin && origin !== "http://" + host) ||
            (req.headers["sec-fetch-site"] && req.headers["sec-fetch-site"] !== "same-origin")) {
          res.statusCode = 403;
          res.end();
          return;
        }
        next();
      });
      server.middlewares.use("/__tokei/file", (req, res) => {
        const name = new URL(req.url ?? "", "http://localhost").searchParams.get("name") ?? "";
        // 浏览器预览只读这三个缓存文件，不读配置、脚本或账本。
        if (!["quota_history.json", "quota_detail.json", "windows-usage-preview.json"].includes(name)) {
          res.statusCode = 400;
          res.end();
          return;
        }
        const file = path.join(os.homedir(), ".tokei", name);
        if (!fs.lstatSync(file, { throwIfNoEntry: false })?.isFile()) {
          res.statusCode = 404;
          res.end();
          return;
        }
        fs.readFile(file, (err, data) => {
          res.statusCode = err ? 404 : 200;
          res.setHeader("Content-Type", "text/plain; charset=utf-8");
          res.end(err ? "" : data);
        });
      });
      server.middlewares.use("/__tokei/collect", (req, res) => {
        const url = new URL(req.url ?? "", "http://localhost");
        const args = url.searchParams.getAll("arg");
        if (!previewArgsAllowed(args)) {
          res.statusCode = 400;
          res.end();
          return;
        }
        const python = process.env.TOKEI_PYTHON || (process.platform === "win32" ? "python" : "python3");
        if (args[0] === "--json" && !args.includes("--local-only")) args.push("--local-only");
        const env: NodeJS.ProcessEnv = { PYTHONUTF8: "1", PYTHONIOENCODING: "utf-8", TOKEI_AUTO_PRICING: "0" };
        for (const key of ["HOME", "USERPROFILE", "PATH", "SYSTEMROOT", "WINDIR", "LANG", "TEMP", "TMP",
                           "TMPDIR", "LOCALAPPDATA", "APPDATA", "XDG_CONFIG_HOME", "XDG_DATA_HOME"]) {
          if (process.env[key]) env[key] = process.env[key];
        }
        const child = spawn(python, [path.join(repoRoot, "usage.30s.py"), ...args], { env });
        const out: Buffer[] = [];
        child.stdout.on("data", (chunk: Buffer) => out.push(chunk));
        child.stderr.resume();
        child.on("error", () => {
          res.statusCode = 500;
          res.end("Collector unavailable");
        });
        child.on("close", (code) => {
          if (res.writableEnded) return;
          res.statusCode = code === 0 ? 200 : 500;
          res.setHeader("Content-Type", "text/plain; charset=utf-8");
          res.end(code === 0 ? Buffer.concat(out) : "Collector failed");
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
  publicDir: path.join(repoRoot, "Tokei/Sources/Tokei/Resources/ToolArt"),
  plugins: [react(), compactDictionaries(), devCollector()],
  clearScreen: false,
  build: { manifest: true },
  server: {
    cors: false,
    port: 1420,
    strictPort: true,
    host: host || false,
    hmr: host ? { protocol: "ws", host, port: 1421 } : undefined,
    watch: { ignored: ["**/src-tauri/**"] },
    // 词表直接读 Mac 版的 Tokei/Localization，在仓库根目录下。
    fs: { allow: [repoRoot] },
  },
}));
