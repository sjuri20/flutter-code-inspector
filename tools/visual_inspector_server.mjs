#!/usr/bin/env node
/**
 * Visual Code Inspector — Local Node.js Bridge Server (macOS / Flutter)
 *
 * Zero external dependencies (Node.js built-in ESM modules only).
 * Default port: 3030 (override via PORT / INSPECTOR_PORT or --port=XXXX)
 *
 * Flags:
 *   --auto-reload        Send SIGUSR1 to PID in /tmp/flutter_inspector.pid after save/ai-edit/undo
 *   --pid-file=<path>    Custom Flutter PID file path (default: /tmp/flutter_inspector.pid)
 *   --port=<number>      Custom HTTP server port (default: 3030)
 */

import http from 'node:http';
import fs from 'node:fs';
import fsp from 'node:fs/promises';
import path from 'node:path';
import os from 'node:os';
import { spawn } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);

// ---------------------------------------------------------------------------
// CLI & Environment Configuration
// ---------------------------------------------------------------------------
const argv = process.argv.slice(2);

function getArgValue(prefix) {
  const found = argv.find((arg) => arg.startsWith(`${prefix}=`));
  return found ? found.slice(prefix.length + 1) : undefined;
}

const PROJECT_ROOT = path.resolve(
  getArgValue('--project-root') ??
    process.env.INSPECTOR_PROJECT_ROOT ??
    path.resolve(__dirname, '..'),
);

let autoReloadEnabled =
  argv.includes('--auto-reload') ||
  process.env.AUTO_RELOAD === 'true' ||
  process.env.AUTO_RELOAD === '1';

const WITH_FLUTTER = argv.includes('--with-flutter');
const OPEN_UI_ON_START = argv.includes('--open-ui');
const FLUTTER_DEVICE = getArgValue('--device') ?? (process.platform === 'darwin' ? 'macos' : 'chrome');
const FLUTTER_WEB_PORT = getArgValue('--web-port');
const UI_HTML_PATH = path.join(__dirname, 'inspector_window.html');

const PORT = Number(
  getArgValue('--port') ?? process.env.INSPECTOR_PORT ?? process.env.PORT ?? 3030,
);

const HOST = process.env.INSPECTOR_HOST ?? '127.0.0.1';
const DEFAULT_TMP_DIR = process.platform === 'win32' ? os.tmpdir() : '/tmp';
const PID_FILE =
  getArgValue('--pid-file') ??
  process.env.FLUTTER_PID_FILE ??
  path.join(DEFAULT_TMP_DIR, 'flutter_inspector.pid');
const BACKUP_FILE =
  process.env.INSPECTOR_BACKUP_FILE ??
  path.join(DEFAULT_TMP_DIR, 'ff_inspector_last_backup.json');
const CODEX_BIN = process.env.CODEX_BIN ?? 'codex';

// ---------------------------------------------------------------------------
// Managed Flutter Process (cross-platform Hot Reload via stdin)
// ---------------------------------------------------------------------------
let flutterProcess = null;

function isManagedFlutterRunning() {
  return Boolean(flutterProcess && flutterProcess.exitCode === null && !flutterProcess.killed && flutterProcess.stdin?.writable);
}

function startManagedFlutter() {
  const args = ['run', '-d', FLUTTER_DEVICE];
  if (FLUTTER_WEB_PORT) {
    args.push(`--web-port=${FLUTTER_WEB_PORT}`);
  }
  console.log(`[inspector] Starting managed Flutter process: flutter ${args.join(' ')}`);
  if (process.platform === 'win32') {
    flutterProcess = spawn('cmd.exe', ['/c', 'flutter', ...args], {
      cwd: PROJECT_ROOT,
      stdio: ['pipe', 'inherit', 'inherit'],
    });
  } else {
    flutterProcess = spawn('flutter', args, {
      cwd: PROJECT_ROOT,
      stdio: ['pipe', 'inherit', 'inherit'],
    });
  }
  flutterProcess.on('exit', (code, signal) => {
    console.log(`[inspector] Flutter process exited (code=${code}, signal=${signal})`);
    flutterProcess = null;
  });
  flutterProcess.on('error', (err) => {
    console.error(`[inspector] Failed to start Flutter process: ${err.message}`);
  });
}
const CODEX_TIMEOUT_MS = Number(process.env.CODEX_TIMEOUT_MS ?? 120_000);

// ---------------------------------------------------------------------------
// 1-Step Backup State (Memory + Disk Sync)
// ---------------------------------------------------------------------------
let lastBackup = null;

function loadBackupFromDisk() {
  try {
    if (!fs.existsSync(BACKUP_FILE)) return;
    const raw = fs.readFileSync(BACKUP_FILE, 'utf8');
    const parsed = JSON.parse(raw);
    if (
      parsed &&
      typeof parsed.file_path === 'string' &&
      typeof parsed.original_content === 'string'
    ) {
      lastBackup = parsed;
    }
  } catch (err) {
    console.warn(`[inspector] Failed to load backup file (${BACKUP_FILE}):`, err.message);
  }
}

async function saveBackup({ filePath, originalContent, startLine, endLine, reason }) {
  lastBackup = {
    file_path: filePath,
    original_content: originalContent,
    start_line: startLine,
    end_line: endLine,
    reason,
    saved_at: new Date().toISOString(),
  };
  await fsp.writeFile(BACKUP_FILE, JSON.stringify(lastBackup, null, 2), 'utf8');
}

async function clearBackup() {
  lastBackup = null;
  try {
    await fsp.unlink(BACKUP_FILE);
  } catch (err) {
    if (err.code !== 'ENOENT') {
      console.warn(`[inspector] Failed to delete backup file:`, err.message);
    }
  }
}

function canUndo() {
  return Boolean(lastBackup && lastBackup.file_path && typeof lastBackup.original_content === 'string');
}

loadBackupFromDisk();

// ---------------------------------------------------------------------------
// Standalone Window State & Server-Sent Events (SSE)
// ---------------------------------------------------------------------------
let currentSelection = null;
const sseClients = new Set();

function buildStateSnapshot(type = 'state') {
  return {
    ok: true,
    type,
    project_root: PROJECT_ROOT,
    auto_reload: autoReloadEnabled,
    can_reload: canReloadFlutter(),
    managed_flutter: isManagedFlutterRunning(),
    can_undo: canUndo(),
    backup_file: lastBackup ? toDisplayRelativePath(lastBackup.file_path) : null,
    ui_url: `http://${HOST}:${PORT}/ui`,
    connected_windows: sseClients.size,
    selection: currentSelection,
  };
}

function broadcastState(type = 'state') {
  if (sseClients.size === 0) return;
  const payload = `data: ${JSON.stringify(buildStateSnapshot(type))}\n\n`;
  for (const clientRes of sseClients) {
    try {
      clientRes.write(payload);
    } catch {
      sseClients.delete(clientRes);
    }
  }
}

function openStandaloneWindow() {
  const url = `http://${HOST}:${PORT}/ui`;

  if (process.platform === 'darwin') {
    const chromeCandidates = [
      '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
      '/Applications/Brave Browser.app/Contents/MacOS/Brave Browser',
      '/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge',
    ];
    const browserBin = chromeCandidates.find((p) => fs.existsSync(p));
    if (browserBin) {
      const child = spawn(
        browserBin,
        [`--app=${url}`, '--window-size=640,860'],
        { detached: true, stdio: 'ignore' },
      );
      child.unref();
      return { opened: true, mode: 'app_window', url };
    }
    const child = spawn('open', [url], { detached: true, stdio: 'ignore' });
    child.unref();
    return { opened: true, mode: 'default_browser', url };
  }

  if (process.platform === 'win32') {
    const child = spawn('cmd.exe', ['/c', 'start', '', url], {
      detached: true,
      stdio: 'ignore',
    });
    child.unref();
    return { opened: true, mode: 'default_browser', url };
  }

  const child = spawn('xdg-open', [url], { detached: true, stdio: 'ignore' });
  child.unref();
  return { opened: true, mode: 'default_browser', url };
}

// ---------------------------------------------------------------------------
// Hot Reload (managed Flutter stdin or SIGUSR1 PID file)
// ---------------------------------------------------------------------------
function canReloadFlutter() {
  if (isManagedFlutterRunning()) return true;
  if (process.platform === 'win32') return false;
  return fs.existsSync(PID_FILE);
}

async function sendReloadSignal({ mode = 'reload', force = false } = {}) {
  if (!force && !autoReloadEnabled) {
    return { enabled: false, triggered: false, reason: 'auto_reload_disabled' };
  }

  // 1) Cross-platform managed Flutter stdin ('r' or 'R')
  if (isManagedFlutterRunning()) {
    const key = mode === 'restart' ? 'R' : 'r';
    flutterProcess.stdin.write(`${key}\n`);
    console.log(`[inspector] Sent '${key}' (${mode}) to managed Flutter process (PID ${flutterProcess.pid})`);
    return {
      enabled: autoReloadEnabled,
      triggered: true,
      method: 'stdin',
      mode,
      pid: flutterProcess.pid,
    };
  }

  // 2) Fallback: SIGUSR1 via PID file (macOS / Linux)
  if (process.platform === 'win32') {
    return {
      enabled: autoReloadEnabled,
      triggered: false,
      method: 'none',
      reason: 'managed_flutter_not_running (start with --with-flutter)',
    };
  }

  try {
    const rawPid = (await fsp.readFile(PID_FILE, 'utf8')).trim();
    const pid = Number.parseInt(rawPid, 10);
    if (!Number.isInteger(pid) || pid <= 0) {
      return {
        enabled: autoReloadEnabled,
        triggered: false,
        pid_file: PID_FILE,
        reason: `invalid_pid:${rawPid}`,
      };
    }

    const signal = mode === 'restart' ? 'SIGUSR2' : 'SIGUSR1';
    process.kill(pid, signal);
    console.log(`[inspector] Sent ${signal} (${mode}) to Flutter PID ${pid}`);
    return {
      enabled: autoReloadEnabled,
      triggered: true,
      method: signal.toLowerCase(),
      mode,
      pid,
    };
  } catch (err) {
    const reason =
      err.code === 'ENOENT'
        ? `pid_file_not_found (${PID_FILE})`
        : err.code === 'ESRCH'
          ? 'flutter_process_not_running'
          : err.message;
    console.warn(`[inspector] Hot Reload skipped: ${reason}`);
    return { enabled: autoReloadEnabled, triggered: false, pid_file: PID_FILE, reason };
  }
}

async function triggerHotReload() {
  return sendReloadSignal({ mode: 'reload', force: false });
}

// ---------------------------------------------------------------------------
// Path Resolution & Validation
// ---------------------------------------------------------------------------
function resolveDartFilePath(inputPath) {
  if (!inputPath || typeof inputPath !== 'string') {
    throw new HttpError(400, 'file_path is required.');
  }

  let normalized = inputPath.trim();
  if (normalized.startsWith('file://')) {
    normalized = fileURLToPath(normalized);
  } else if (normalized.startsWith('package:')) {
    // e.g. package:flutter_code_inspector/main.dart -> lib/main.dart
    const slashIdx = normalized.indexOf('/');
    if (slashIdx !== -1) {
      normalized = path.join(PROJECT_ROOT, 'lib', normalized.slice(slashIdx + 1));
    }
  }

  // Strip leading slash before Windows drive letter (e.g. "/C:/foo" from web)
  if (process.platform === 'win32' && /^[\\/][a-zA-Z]:[\\/]/.test(normalized)) {
    normalized = normalized.slice(1);
  }

  const absPath = path.isAbsolute(normalized)
    ? path.resolve(normalized)
    : path.resolve(PROJECT_ROOT, normalized);

  if (!absPath.endsWith('.dart')) {
    throw new HttpError(400, `Only .dart source files are supported: ${absPath}`);
  }

  if (!fs.existsSync(absPath)) {
    throw new HttpError(404, `File not found: ${absPath}`);
  }

  return absPath;
}

function toDisplayRelativePath(absPath) {
  const rel = path.relative(PROJECT_ROOT, absPath);
  if (!rel.startsWith('..') && !path.isAbsolute(rel)) {
    return rel;
  }
  const libIndex = absPath.lastIndexOf(`${path.sep}lib${path.sep}`);
  if (libIndex !== -1) {
    return absPath.slice(libIndex + 1);
  }
  return absPath;
}

// ---------------------------------------------------------------------------
// Dart-Aware Widget Block Extractor (handles comments, raw/triple strings, ${})
// ---------------------------------------------------------------------------
function detectEol(content) {
  return content.includes('\r\n') ? '\r\n' : '\n';
}

function splitLinesPreserveInfo(content) {
  const eol = detectEol(content);
  const lines = content.split(/\r?\n/);
  return { lines, eol };
}

function computeLineOffsets(content) {
  const offsets = [0];
  for (let i = 0; i < content.length; i += 1) {
    if (content[i] === '\n') {
      offsets.push(i + 1);
    }
  }
  return offsets;
}

function offsetToLineNumber(lineOffsets, offset) {
  let low = 0;
  let high = lineOffsets.length - 1;
  while (low <= high) {
    const mid = (low + high) >> 1;
    if (lineOffsets[mid] <= offset) {
      low = mid + 1;
    } else {
      high = mid - 1;
    }
  }
  return high + 1; // 1-based line number
}

/**
 * Extracts the exact Dart widget expression block starting at `lineNumber` (1-based)
 * by matching parentheses `(` ... `)` while properly ignoring Dart comments and strings.
 */
export function extractWidgetBlock(content, lineNumber, columnNumber = null) {
  const { lines } = splitLinesPreserveInfo(content);
  const totalLines = lines.length;

  if (!Number.isInteger(lineNumber) || lineNumber < 1 || lineNumber > totalLines) {
    throw new HttpError(
      400,
      `line_number (${lineNumber}) is out of bounds (1..${totalLines}).`,
    );
  }

  const lineOffsets = computeLineOffsets(content);
  const lineStartOffset = lineOffsets[lineNumber - 1];
  const lineText = lines[lineNumber - 1];

  // If column is provided (1-based) and lies within the line, begin scanning from there
  // so multiple widget calls on a single line resolve to the intended constructor.
  let scanStart = lineStartOffset;
  if (
    Number.isInteger(columnNumber) &&
    columnNumber >= 1 &&
    columnNumber <= lineText.length + 1
  ) {
    scanStart = lineStartOffset + (columnNumber - 1);
  }

  const endOffset = findMatchingParenEnd(content, scanStart, lineStartOffset);

  const startLine = lineNumber;
  const endLine =
    endOffset !== -1
      ? offsetToLineNumber(lineOffsets, endOffset)
      : lineNumber;

  const code = lines.slice(startLine - 1, endLine).join('\n');

  return {
    start_line: startLine,
    end_line: endLine,
    total_lines: totalLines,
    code,
    matched_parentheses: endOffset !== -1,
  };
}

/**
 * Scans Dart source from `preferredStart` (falling back to `lineStartOffset` if no '('
 * is found from `preferredStart` before statement end) and returns the offset of the
 * closing `)` that brings parenthesis depth back to 0.
 */
function findMatchingParenEnd(source, preferredStart, lineStartOffset) {
  const attempt = scanParenSpan(source, preferredStart);
  if (attempt !== -1) return attempt;
  if (preferredStart !== lineStartOffset) {
    return scanParenSpan(source, lineStartOffset);
  }
  return -1;
}

function scanParenSpan(source, startIndex) {
  const len = source.length;
  let i = startIndex;
  let depth = 0;
  let foundOpen = false;

  // Stack for string interpolation `${ ... }`:
  // Each entry stores the outer quote metadata so we resume string scanning when `}` closes.
  const interpolationStack = [];

  while (i < len) {
    const ch = source[i];
    const next = i + 1 < len ? source[i + 1] : '';

    // 1. Line comment: // ...
    if (ch === '/' && next === '/') {
      i += 2;
      while (i < len && source[i] !== '\n') i += 1;
      continue;
    }

    // 2. Block comment (Dart supports nested /* /* */ */)
    if (ch === '/' && next === '*') {
      i += 2;
      let commentDepth = 1;
      while (i < len && commentDepth > 0) {
        if (source[i] === '/' && source[i + 1] === '*') {
          commentDepth += 1;
          i += 2;
        } else if (source[i] === '*' && source[i + 1] === '/') {
          commentDepth -= 1;
          i += 2;
        } else {
          i += 1;
        }
      }
      continue;
    }

    // 3. Raw string literal: r'...' / r"..." / r'''...''' / r"""..."""
    if (ch === 'r' && (next === "'" || next === '"')) {
      const quote = next;
      const isTriple = source[i + 2] === quote && source[i + 3] === quote;
      const delim = isTriple ? quote.repeat(3) : quote;
      i += 1 + delim.length;
      const closeIdx = source.indexOf(delim, i);
      if (closeIdx === -1) return -1;
      i = closeIdx + delim.length;
      continue;
    }

    // 4. Standard or triple-quoted string literal (supports escapes & ${...})
    if (ch === "'" || ch === '"') {
      const quote = ch;
      const isTriple = source[i + 1] === quote && source[i + 2] === quote;
      const delimLen = isTriple ? 3 : 1;
      i += delimLen;
      i = scanStringBody(source, i, quote, isTriple, interpolationStack);
      if (i === -1) return -1;
      continue;
    }

    // 5. Handle closing `}` of an active `${...}` string interpolation
    if (interpolationStack.length > 0) {
      const top = interpolationStack[interpolationStack.length - 1];
      if (ch === '{') {
        top.braceDepth += 1;
        i += 1;
        continue;
      }
      if (ch === '}') {
        top.braceDepth -= 1;
        i += 1;
        if (top.braceDepth === 0) {
          interpolationStack.pop();
          i = scanStringBody(source, i, top.quote, top.isTriple, interpolationStack);
          if (i === -1) return -1;
        }
        continue;
      }
    }

    // 6. Track parentheses
    if (ch === '(') {
      foundOpen = true;
      depth += 1;
      i += 1;
      continue;
    }

    if (ch === ')') {
      if (foundOpen) {
        depth -= 1;
        if (depth === 0) {
          return i;
        }
      }
      i += 1;
      continue;
    }

    // If we haven't seen `(` yet and we hit `;` or `}` at the end of a statement, stop searching
    if (!foundOpen && (ch === ';' || ch === '}')) {
      return -1;
    }

    i += 1;
  }

  return -1;
}

function scanStringBody(source, startIndex, quote, isTriple, interpolationStack) {
  const len = source.length;
  let i = startIndex;

  while (i < len) {
    const ch = source[i];

    // Escape sequence
    if (ch === '\\') {
      i += 2;
      continue;
    }

    // String interpolation `${ ... }`
    if (ch === '$' && source[i + 1] === '{') {
      interpolationStack.push({ quote, isTriple, braceDepth: 1 });
      return i + 2;
    }

    // End of string
    if (ch === quote) {
      if (isTriple) {
        if (source[i + 1] === quote && source[i + 2] === quote) {
          return i + 3;
        }
      } else {
        return i + 1;
      }
    }

    i += 1;
  }

  return -1;
}

// ---------------------------------------------------------------------------
// Line-Range Replacement Utility
// ---------------------------------------------------------------------------
function replaceLineRange(originalContent, startLine, endLine, newCode) {
  const { lines, eol } = splitLinesPreserveInfo(originalContent);

  if (
    !Number.isInteger(startLine) ||
    !Number.isInteger(endLine) ||
    startLine < 1 ||
    endLine < startLine ||
    endLine > lines.length
  ) {
    throw new HttpError(
      400,
      `Invalid line range: ${startLine}..${endLine} (file has ${lines.length} lines).`,
    );
  }

  // Normalize incoming line endings and split into lines
  const normalizedNewCode = String(newCode).replace(/\r\n/g, '\n');
  const replacementLines = normalizedNewCode.split('\n');

  const updatedLines = [
    ...lines.slice(0, startLine - 1),
    ...replacementLines,
    ...lines.slice(endLine),
  ];

  const newEndLine = startLine + replacementLines.length - 1;
  return {
    updatedContent: updatedLines.join(eol),
    newEndLine,
    normalizedCode: replacementLines.join('\n'),
  };
}

// ---------------------------------------------------------------------------
// Codex CLI Integration (POST /ai-edit)
// ---------------------------------------------------------------------------
function stripMarkdownCodeFence(text) {
  const trimmed = text.trim();
  const match = trimmed.match(/^```(?:dart)?\s*\n([\s\S]*?)\n```$/i);
  return match ? match[1] : trimmed;
}

async function runCodexBlockEdit({
  filePath,
  relativePath,
  fullContent,
  startLine,
  endLine,
  targetCode,
  userPrompt,
}) {
  const { lines } = splitLinesPreserveInfo(fullContent);
  const contextBeforeStart = Math.max(1, startLine - 20);
  const contextAfterEnd = Math.min(lines.length, endLine + 20);

  const beforeContext = lines
    .slice(contextBeforeStart - 1, startLine - 1)
    .map((line, idx) => `${contextBeforeStart + idx}: ${line}`)
    .join('\n');

  const afterContext = lines
    .slice(endLine, contextAfterEnd)
    .map((line, idx) => `${endLine + 1 + idx}: ${line}`)
    .join('\n');

  const tmpDir = await fsp.mkdtemp(path.join(os.tmpdir(), 'flutter-inspector-codex-'));
  const schemaPath = path.join(tmpDir, 'schema.json');
  const outputPath = path.join(tmpDir, 'last_message.json');

  const outputSchema = {
    type: 'object',
    additionalProperties: false,
    required: ['updated_code', 'summary'],
    properties: {
      updated_code: {
        type: 'string',
        description:
          'Exact replacement Dart code for lines start_line..end_line ONLY, preserving indentation and surrounding syntax (such as leading `child:` or trailing commas/semicolons). Do NOT wrap in markdown code fences.',
      },
      summary: {
        type: 'string',
        description: 'Brief 1-sentence Korean summary of the edit made.',
      },
    },
  };

  await fsp.writeFile(schemaPath, JSON.stringify(outputSchema, null, 2), 'utf8');

  const codexPrompt = [
    'You are editing ONLY a specific Dart widget block inside a Flutter file.',
    'Do NOT modify any files directly. Instead, return ONLY the JSON response matching the provided schema.',
    '',
    `File: ${relativePath} (${filePath})`,
    `Target line range: ${startLine}..${endLine} (1-based, inclusive)`,
    '',
    'User instruction:',
    userPrompt,
    '',
    'Rules:',
    '1. Return ONLY the exact replacement for the Target Code Block below.',
    '2. Preserve leading indentation, any leading property name (e.g. `child:`), and trailing comma/semicolon so the surrounding file compiles cleanly.',
    '3. Keep valid Dart/Flutter syntax compatible with the surrounding context and imports.',
    '4. Do NOT wrap `updated_code` in markdown triple backticks.',
    '',
    `--- Context Before (lines ${contextBeforeStart}..${startLine - 1}) ---`,
    beforeContext || '(start of file)',
    '',
    `--- TARGET CODE BLOCK TO REPLACE (lines ${startLine}..${endLine}) ---`,
    targetCode,
    '',
    `--- Context After (lines ${endLine + 1}..${contextAfterEnd}) ---`,
    afterContext || '(end of file)',
  ].join('\n');

  try {
    const args = [
      'exec',
      '--skip-git-repo-check',
      '--sandbox',
      'read-only',
      '--ephemeral',
      '--output-schema',
      schemaPath,
      '-o',
      outputPath,
      '-C',
      PROJECT_ROOT,
      '-',
    ];

    const { code, stderr, stdout } = await spawnWithInput(CODEX_BIN, args, codexPrompt, CODEX_TIMEOUT_MS);

    if (code !== 0) {
      throw new HttpError(
        502,
        `codex exec failed (exit ${code}): ${(stderr || stdout || 'unknown error').trim().slice(0, 600)}`,
      );
    }

    const rawOutput = fs.existsSync(outputPath)
      ? await fsp.readFile(outputPath, 'utf8')
      : stdout;

    const trimmed = rawOutput.trim();
    if (!trimmed) {
      throw new HttpError(502, 'codex exec returned an empty response.');
    }

    try {
      const parsed = JSON.parse(trimmed);
      if (typeof parsed.updated_code !== 'string' || !parsed.updated_code.trim()) {
        throw new Error('Missing updated_code field');
      }
      return {
        updatedCode: stripMarkdownCodeFence(parsed.updated_code),
        summary:
          typeof parsed.summary === 'string' && parsed.summary.trim()
            ? parsed.summary.trim()
            : 'AI가 위젯 코드를 수정했습니다.',
      };
    } catch {
      // Fallback if Codex returned raw Dart code instead of structured JSON
      return {
        updatedCode: stripMarkdownCodeFence(trimmed),
        summary: 'AI가 위젯 코드를 수정했습니다.',
      };
    }
  } finally {
    await fsp.rm(tmpDir, { recursive: true, force: true }).catch(() => {});
  }
}

function spawnWithInput(command, args, stdinText, timeoutMs) {
  return new Promise((resolve, reject) => {
    const child = spawn(command, args, {
      cwd: PROJECT_ROOT,
      env: process.env,
      stdio: ['pipe', 'pipe', 'pipe'],
    });

    let stdout = '';
    let stderr = '';
    let timedOut = false;

    const timer = setTimeout(() => {
      timedOut = true;
      child.kill('SIGTERM');
    }, timeoutMs);

    child.stdout.on('data', (chunk) => {
      stdout += chunk.toString('utf8');
    });

    child.stderr.on('data', (chunk) => {
      stderr += chunk.toString('utf8');
    });

    child.on('error', (err) => {
      clearTimeout(timer);
      if (err.code === 'ENOENT') {
        reject(
          new HttpError(
            500,
            `codex CLI not found ("${command}"). Ensure Codex CLI is installed and in PATH.`,
          ),
        );
      } else {
        reject(new HttpError(500, `Failed to start codex exec: ${err.message}`));
      }
    });

    child.on('close', (code) => {
      clearTimeout(timer);
      if (timedOut) {
        reject(new HttpError(504, `codex exec timed out after ${Math.round(timeoutMs / 1000)}s.`));
        return;
      }
      resolve({ code, stdout, stderr });
    });

    child.stdin.write(stdinText, 'utf8');
    child.stdin.end();
  });
}

// ---------------------------------------------------------------------------
// HTTP Helpers
// ---------------------------------------------------------------------------
class HttpError extends Error {
  constructor(statusCode, message) {
    super(message);
    this.statusCode = statusCode;
  }
}

function setCorsHeaders(res) {
  res.setHeader('Access-Control-Allow-Origin', '*');
  res.setHeader('Access-Control-Allow-Methods', 'GET, POST, OPTIONS');
  res.setHeader('Access-Control-Allow-Headers', 'Content-Type, Accept');
}

function sendJson(res, statusCode, payload) {
  setCorsHeaders(res);
  const body = JSON.stringify(payload);
  res.writeHead(statusCode, {
    'Content-Type': 'application/json; charset=utf-8',
    'Content-Length': Buffer.byteLength(body),
  });
  res.end(body);
}

function readJsonBody(req) {
  return new Promise((resolve, reject) => {
    const chunks = [];
    let size = 0;
    const MAX_BYTES = 5 * 1024 * 1024; // 5MB

    req.on('data', (chunk) => {
      size += chunk.length;
      if (size > MAX_BYTES) {
        reject(new HttpError(413, 'Request body too large.'));
        req.destroy();
        return;
      }
      chunks.push(chunk);
    });

    req.on('end', () => {
      if (chunks.length === 0) {
        resolve({});
        return;
      }
      try {
        const raw = Buffer.concat(chunks).toString('utf8');
        resolve(JSON.parse(raw));
      } catch {
        reject(new HttpError(400, 'Invalid JSON request body.'));
      }
    });

    req.on('error', (err) => reject(new HttpError(400, err.message)));
  });
}

// ---------------------------------------------------------------------------
// Request Handlers
// ---------------------------------------------------------------------------
async function handleExtract(body) {
  const filePath = resolveDartFilePath(body.file_path);
  const lineNumber = Number.parseInt(body.line_number, 10);
  const columnNumber =
    body.column != null ? Number.parseInt(body.column, 10) : null;

  const content = await fsp.readFile(filePath, 'utf8');
  const extracted = extractWidgetBlock(content, lineNumber, columnNumber);
  const relativePath = toDisplayRelativePath(filePath);

  const ancestors = Array.isArray(body.ancestors)
    ? body.ancestors
    : currentSelection?.file_path === filePath
      ? currentSelection.ancestors ?? []
      : [];

  currentSelection = {
    widget_name:
      typeof body.widget_name === 'string' && body.widget_name.trim()
        ? body.widget_name.trim()
        : currentSelection?.file_path === filePath &&
            currentSelection?.start_line === extracted.start_line
          ? currentSelection.widget_name
          : 'Widget',
    file_path: filePath,
    relative_path: relativePath,
    start_line: extracted.start_line,
    end_line: extracted.end_line,
    code: extracted.code,
    ancestors,
    updated_at: Date.now(),
  };
  broadcastState('extract');

  return {
    ok: true,
    file_path: filePath,
    relative_path: relativePath,
    start_line: extracted.start_line,
    end_line: extracted.end_line,
    total_lines: extracted.total_lines,
    matched_parentheses: extracted.matched_parentheses,
    code: extracted.code,
    can_undo: canUndo(),
    backup_file: lastBackup ? toDisplayRelativePath(lastBackup.file_path) : null,
    auto_reload: autoReloadEnabled,
  };
}

async function handleSave(body) {
  const filePath = resolveDartFilePath(body.file_path);
  const startLine = Number.parseInt(body.start_line, 10);
  const endLine = Number.parseInt(body.end_line, 10);

  if (typeof body.new_code !== 'string') {
    throw new HttpError(400, 'new_code must be a string.');
  }

  const originalContent = await fsp.readFile(filePath, 'utf8');
  const { updatedContent, newEndLine, normalizedCode } = replaceLineRange(
    originalContent,
    startLine,
    endLine,
    body.new_code,
  );

  // Backup BEFORE modifying disk file
  await saveBackup({
    filePath,
    originalContent,
    startLine,
    endLine,
    reason: 'save',
  });

  await fsp.writeFile(filePath, updatedContent, 'utf8');
  const hotReload = await triggerHotReload();

  const relativePath = toDisplayRelativePath(filePath);
  if (currentSelection && currentSelection.file_path === filePath) {
    currentSelection = {
      ...currentSelection,
      start_line: startLine,
      end_line: newEndLine,
      code: normalizedCode,
      updated_at: Date.now(),
    };
  }
  broadcastState('save');

  console.log(
    `[inspector] Saved ${relativePath} (${startLine}..${endLine} -> ${startLine}..${newEndLine})`,
  );

  return {
    ok: true,
    file_path: filePath,
    relative_path: relativePath,
    start_line: startLine,
    end_line: newEndLine,
    code: normalizedCode,
    can_undo: true,
    hot_reload: hotReload,
  };
}

async function handleAiEdit(body) {
  const filePath = resolveDartFilePath(body.file_path);
  const startLine = Number.parseInt(body.start_line, 10);
  const endLine = Number.parseInt(body.end_line, 10);
  const prompt = typeof body.prompt === 'string' ? body.prompt.trim() : '';

  if (!prompt) {
    throw new HttpError(400, 'prompt is required.');
  }

  const originalContent = await fsp.readFile(filePath, 'utf8');
  const { lines } = splitLinesPreserveInfo(originalContent);

  if (
    !Number.isInteger(startLine) ||
    !Number.isInteger(endLine) ||
    startLine < 1 ||
    endLine < startLine ||
    endLine > lines.length
  ) {
    throw new HttpError(400, `Invalid line range: ${startLine}..${endLine}.`);
  }

  const targetCode =
    typeof body.current_code === 'string' && body.current_code.trim().length > 0
      ? body.current_code
      : lines.slice(startLine - 1, endLine).join('\n');

  const relativePath = toDisplayRelativePath(filePath);
  console.log(
    `[inspector] AI edit requested for ${relativePath}:${startLine}-${endLine} -> "${prompt}"`,
  );

  const { updatedCode, summary } = await runCodexBlockEdit({
    filePath,
    relativePath,
    fullContent: originalContent,
    startLine,
    endLine,
    targetCode,
    userPrompt: prompt,
  });

  const { updatedContent, newEndLine, normalizedCode } = replaceLineRange(
    originalContent,
    startLine,
    endLine,
    updatedCode,
  );

  // Backup BEFORE modifying disk file
  await saveBackup({
    filePath,
    originalContent,
    startLine,
    endLine,
    reason: 'ai-edit',
  });

  await fsp.writeFile(filePath, updatedContent, 'utf8');
  const hotReload = await triggerHotReload();

  if (currentSelection && currentSelection.file_path === filePath) {
    currentSelection = {
      ...currentSelection,
      start_line: startLine,
      end_line: newEndLine,
      code: normalizedCode,
      updated_at: Date.now(),
    };
  }
  broadcastState('ai-edit');

  console.log(
    `[inspector] AI edit applied to ${relativePath} (${startLine}..${endLine} -> ${startLine}..${newEndLine})`,
  );

  return {
    ok: true,
    file_path: filePath,
    relative_path: relativePath,
    start_line: startLine,
    end_line: newEndLine,
    code: normalizedCode,
    summary,
    can_undo: true,
    hot_reload: hotReload,
  };
}

async function handleUndo(body) {
  if (!canUndo()) {
    throw new HttpError(400, '되돌릴 백업 이력이 없습니다.');
  }

  const backup = lastBackup;
  await fsp.writeFile(backup.file_path, backup.original_content, 'utf8');
  await clearBackup();

  const hotReload = await triggerHotReload();

  // Re-extract restored snippet so the overlay code editor immediately reflects restored lines
  let restoredSnippet = null;
  const targetLine =
    body && Number.isInteger(Number(body.line_number))
      ? Number(body.line_number)
      : backup.start_line;

  if (Number.isInteger(targetLine) && targetLine >= 1) {
    try {
      restoredSnippet = extractWidgetBlock(backup.original_content, targetLine);
    } catch {
      restoredSnippet = null;
    }
  }

  const relativePath = toDisplayRelativePath(backup.file_path);
  if (
    restoredSnippet &&
    currentSelection &&
    currentSelection.file_path === backup.file_path
  ) {
    currentSelection = {
      ...currentSelection,
      start_line: restoredSnippet.start_line,
      end_line: restoredSnippet.end_line,
      code: restoredSnippet.code,
      updated_at: Date.now(),
    };
  }
  broadcastState('undo');

  console.log(`[inspector] Restored backup for ${relativePath}`);

  return {
    ok: true,
    message: '직전 코드로 복원되었습니다.',
    file_path: backup.file_path,
    relative_path: relativePath,
    start_line: restoredSnippet?.start_line ?? backup.start_line,
    end_line: restoredSnippet?.end_line ?? backup.end_line,
    code: restoredSnippet?.code ?? null,
    can_undo: false,
    hot_reload: hotReload,
  };
}

// ---------------------------------------------------------------------------
// Server Bootstrap
// ---------------------------------------------------------------------------
const server = http.createServer(async (req, res) => {
  setCorsHeaders(res);

  if (req.method === 'OPTIONS') {
    res.writeHead(204);
    res.end();
    return;
  }

  const reqUrl = new URL(req.url ?? '/', `http://${req.headers.host ?? `${HOST}:${PORT}`}`);
  const pathname = reqUrl.pathname;

  try {
    if (req.method === 'GET' && (pathname === '/' || pathname === '/ui')) {
      const html = await fsp.readFile(UI_HTML_PATH, 'utf8');
      setCorsHeaders(res);
      res.writeHead(200, {
        'Content-Type': 'text/html; charset=utf-8',
        'Content-Length': Buffer.byteLength(html),
        'Cache-Control': 'no-store',
      });
      res.end(html);
      return;
    }

    if (req.method === 'GET' && pathname === '/state') {
      sendJson(res, 200, buildStateSnapshot('state'));
      return;
    }

    if (req.method === 'GET' && pathname === '/events') {
      setCorsHeaders(res);
      res.writeHead(200, {
        'Content-Type': 'text/event-stream; charset=utf-8',
        'Cache-Control': 'no-cache, no-transform',
        Connection: 'keep-alive',
      });
      sseClients.add(res);
      res.write(`data: ${JSON.stringify(buildStateSnapshot('init'))}\n\n`);
      const heartbeat = setInterval(() => {
        try {
          res.write(': ping\n\n');
        } catch {
          clearInterval(heartbeat);
          sseClients.delete(res);
        }
      }, 20_000);
      req.on('close', () => {
        clearInterval(heartbeat);
        sseClients.delete(res);
      });
      return;
    }

    if (req.method === 'POST' && pathname === '/open-ui') {
      const body = await readJsonBody(req);
      const alreadyOpen = sseClients.size > 0;
      const shouldLaunch = !alreadyOpen || body.force === true;
      const launch = shouldLaunch
        ? openStandaloneWindow()
        : { opened: false, mode: 'already_open', url: `http://${HOST}:${PORT}/ui` };
      sendJson(res, 200, {
        ok: true,
        already_open: alreadyOpen,
        connected_windows: sseClients.size,
        ...launch,
      });
      return;
    }

    if (req.method === 'GET' && pathname === '/health') {
      sendJson(res, 200, {
        ok: true,
        port: PORT,
        project_root: PROJECT_ROOT,
        auto_reload: autoReloadEnabled,
        can_reload: canReloadFlutter(),
        managed_flutter: isManagedFlutterRunning(),
        pid_file: PID_FILE,
        can_undo: canUndo(),
        backup_file: lastBackup ? toDisplayRelativePath(lastBackup.file_path) : null,
        ui_url: `http://${HOST}:${PORT}/ui`,
        connected_windows: sseClients.size,
      });
      return;
    }

    if (req.method === 'POST' && pathname === '/settings') {
      const body = await readJsonBody(req);
      if (typeof body.auto_reload === 'boolean') {
        autoReloadEnabled = body.auto_reload;
        console.log(`[inspector] Auto Reload set to ${autoReloadEnabled ? 'ON' : 'OFF'}`);
        broadcastState('settings');
      }
      sendJson(res, 200, {
        ok: true,
        auto_reload: autoReloadEnabled,
        can_reload: canReloadFlutter(),
        managed_flutter: isManagedFlutterRunning(),
      });
      return;
    }

    if (req.method === 'POST' && pathname === '/reload') {
      const body = await readJsonBody(req);
      const mode = body.mode === 'restart' ? 'restart' : 'reload';
      const result = await sendReloadSignal({ mode, force: true });
      if (!result.triggered) {
        sendJson(res, 409, { ok: false, error: result.reason, hot_reload: result });
        return;
      }
      sendJson(res, 200, {
        ok: true,
        message: mode === 'restart' ? 'Hot Restart (R) 신호를 전송했습니다.' : 'Hot Reload (r) 신호를 전송했습니다.',
        hot_reload: result,
      });
      return;
    }

    if (req.method === 'POST' && pathname === '/extract') {
      const body = await readJsonBody(req);
      const result = await handleExtract(body);
      sendJson(res, 200, result);
      return;
    }

    if (req.method === 'POST' && pathname === '/save') {
      const body = await readJsonBody(req);
      const result = await handleSave(body);
      sendJson(res, 200, result);
      return;
    }

    if (req.method === 'POST' && pathname === '/ai-edit') {
      const body = await readJsonBody(req);
      const result = await handleAiEdit(body);
      sendJson(res, 200, result);
      return;
    }

    if (req.method === 'POST' && pathname === '/undo') {
      const body = await readJsonBody(req);
      const result = await handleUndo(body);
      sendJson(res, 200, result);
      return;
    }

    sendJson(res, 404, { ok: false, error: `Route not found: ${req.method} ${pathname}` });
  } catch (err) {
    const status = err instanceof HttpError ? err.statusCode : 500;
    console.error(`[inspector] ${req.method} ${pathname} -> ${status}: ${err.message}`);
    sendJson(res, status, {
      ok: false,
      error: err.message,
      can_undo: canUndo(),
    });
  }
});

// Start HTTP listener when executed directly (allows unit testing exports cleanly)
const isDirectRun =
  process.argv[1] && path.resolve(process.argv[1]) === path.resolve(__filename);

if (isDirectRun) {
  server.listen(PORT, HOST, () => {
    console.log('==============================================================');
    console.log(`  Visual Code Inspector Bridge Server`);
    console.log(`  URL         : http://${HOST}:${PORT}`);
    console.log(`  Inspector UI: http://${HOST}:${PORT}/ui`);
    console.log(`  Project Root: ${PROJECT_ROOT}`);
    console.log(`  Auto Reload : ${autoReloadEnabled ? 'ON' : 'OFF'} (runtime toggle supported)`);
    console.log(`  Flutter Run : ${WITH_FLUTTER ? `MANAGED (${FLUTTER_DEVICE})` : 'EXTERNAL'}`);
    console.log(`  Undo Backup : ${canUndo() ? `READY (${toDisplayRelativePath(lastBackup.file_path)})` : 'EMPTY'}`);
    console.log('==============================================================');
    if (OPEN_UI_ON_START) {
      openStandaloneWindow();
    }
    if (WITH_FLUTTER) {
      startManagedFlutter();
    }
  });

  const shutdown = () => {
    if (isManagedFlutterRunning()) {
      flutterProcess.kill();
    }
    server.close(() => process.exit(0));
  };
  process.on('SIGINT', shutdown);
  process.on('SIGTERM', shutdown);
}
