import { readdir, stat } from "node:fs/promises";
import { homedir } from "node:os";
import { parseQuestion, sameQuestion, type Question } from "./question";

export type State = "needs" | "turn" | "running" | "stale";
export type Subagent = { type: string; description: string; running: boolean; updatedAt: number };
export type Agent = {
  id: string;
  sessionId: string;
  sessionLabel: string;
  windowId: string;
  name: string;
  directory: string;
  model: string;
  state: State;
  unseen: boolean;
  headline: string;
  summary: string;
  lastMessage: string;
  lastPrompt: string;
  since: number;
  subagents: Subagent[];
  question?: Question;
};

type StatusRecord = { state: string; kind?: string; effective_app: string; msg?: string; updated_at: string; owner?: { pid: number } };
type ClaudeProcess = { sessionId: string; cwd: string; name?: string; statusUpdatedAt?: number };
type Layer = { blocks?: { block_id: string; creator_name: string }[] };
type Window = { window_id: string; label: string; layers: Layer[] };

const CLAUDE = `${homedir()}/.claude`;
const TERMINAL = "com.superlogical.terminal";
const STALE_AFTER = 24 * 60 * 60 * 1000;
const SUBAGENT_SILENT_AFTER = 10 * 60 * 1000;
const TRANSCRIPT_TAIL = 512 * 1024;

export async function run(argv: string[]): Promise<string> {
  const child = Bun.spawn(argv, { stdout: "pipe", stderr: "pipe" });
  const [out, err, code] = await Promise.all([
    new Response(child.stdout).text(),
    new Response(child.stderr).text(),
    child.exited,
  ]);
  if (code !== 0) throw new Error(err.trim() || `${argv[0]} exited with ${code}`);
  return out;
}

const api = async (method: string, args: object = {}) =>
  JSON.parse(await run(["rex", "api", "call", method, JSON.stringify(args)]));

const blockCall = async (blockId: string, method: string, args: object = {}) =>
  JSON.parse((await run(["rex", "block", "call", "-s", blockId, "-b", blockId, method, JSON.stringify(args)])) || "null");

async function claudeStatus(blockId: string): Promise<StatusRecord | undefined> {
  const status = await blockCall(blockId, "program_status");
  return status?.records?.find((record: StatusRecord) => record.effective_app === "claude-code");
}

async function questionIn(blockId: string): Promise<Question | undefined> {
  return parseQuestion(await run(["rex", "capture", "-s", blockId, "-b", blockId, "--trim"]));
}

async function transcriptPath(process: ClaudeProcess): Promise<string | undefined> {
  const expected = `${CLAUDE}/projects/${process.cwd.replace(/[^a-zA-Z0-9]/g, "-")}/${process.sessionId}.jsonl`;
  if (await Bun.file(expected).exists()) return expected;
  for await (const path of new Bun.Glob(`*/${process.sessionId}.jsonl`).scan({ cwd: `${CLAUDE}/projects`, absolute: true })) {
    return path;
  }
}

export function parseTranscript(tail: string) {
  let message = "", prompt = "", model = "";
  for (const line of tail.split("\n")) {
    let entry: any;
    try { entry = JSON.parse(line); } catch { continue; }
    if (entry.type === "last-prompt") prompt = entry.lastPrompt ?? prompt;
    if (entry.type !== "assistant" || entry.isSidechain) continue;
    if (entry.message.model !== "<synthetic>") model = entry.message.model ?? model;
    const text = entry.message.content.filter((part: any) => part.type === "text").map((part: any) => part.text).join("\n");
    if (text.trim()) message = text;
  }
  return { message, prompt, model };
}

const plain = (markdown: string) => markdown
  .replace(/```[\s\S]*?```/g, "")
  .replace(/\[([^\]]+)\]\([^)]+\)/g, "$1")
  .replace(/^\s*(#+|[-*]|\d+\.)\s+/gm, "")
  .replace(/^\|.*$/gm, "")
  .replace(/\*\*|`/g, "")
  .replace(/[\x00-\x08\x0b-\x1f\x7f-\x9f]/g, "");

export function digest(markdown: string) {
  const paragraphs = plain(markdown).split(/\n\s*\n|\n/).map((text) => text.trim()).filter(Boolean);
  const questions = paragraphs.flatMap((text) => text.split(/(?<=[.?!])\s+/)).filter((text) => text.endsWith("?"));
  return { headline: questions.at(-1) ?? paragraphs.at(-1) ?? "", summary: paragraphs[0] ?? "" };
}

export function agentState(status: string, idleFor: number): State {
  if (status === "blocked" || status === "error") return "needs";
  if (status === "working") return "running";
  return idleFor > STALE_AFTER ? "stale" : "turn";
}

async function subagentsOf(transcript: string): Promise<Subagent[]> {
  const directory = `${transcript.replace(/\.jsonl$/, "")}/subagents`;
  const files = await readdir(directory).catch(() => [] as string[]);
  const subagents = await Promise.all(files.filter((file) => file.endsWith(".meta.json")).map(async (file) => {
    const meta = await Bun.file(`${directory}/${file}`).json().catch(() => undefined);
    const activity = await stat(`${directory}/${file.replace(".meta.json", ".jsonl")}`).catch(() => undefined);
    if (!meta || !activity) return undefined;
    return {
      type: plain(meta.agentType ?? "agent"),
      description: plain(meta.description ?? ""),
      running: !meta.finished && Date.now() - activity.mtimeMs < SUBAGENT_SILENT_AFTER,
      updatedAt: activity.mtimeMs,
    };
  }));
  return subagents.filter((subagent) => subagent !== undefined)
    .sort((a, b) => Number(b.running) - Number(a.running) || b.updatedAt - a.updatedAt);
}

const modelName = (id: string) => {
  const match = id.match(/^claude-([a-z]+)-(\d+)(?:-(\d{1,2}))?(?:-|$)/);
  return match ? `${match[1][0].toUpperCase()}${match[1].slice(1)} ${match[2]}${match[3] ? `.${match[3]}` : ""}` : id;
};

async function agentIn(session: { session_id: string; label: string }, window: Window, blockId: string): Promise<Agent | undefined> {
  const status = await claudeStatus(blockId);
  if (!status?.owner) return undefined;
  const process: ClaudeProcess | undefined = await Bun.file(`${CLAUDE}/sessions/${status.owner.pid}.json`).json().catch(() => undefined);
  if (!process) return undefined;

  const path = await transcriptPath(process);
  const file = path ? Bun.file(path) : undefined;
  const tail = file ? await file.slice(Math.max(0, file.size - TRANSCRIPT_TAIL)).text() : "";
  const { message, prompt, model } = parseTranscript(tail);
  const { headline, summary } = digest(message);
  const since = process.statusUpdatedAt ?? Date.parse(status.updated_at);
  const state = agentState(status.state, Date.now() - since);
  const question = status.state === "blocked" && status.kind === "question" ? await questionIn(blockId) : undefined;
  const hasLabel = !/^Window [0-9a-f]{8}$/.test(window.label);

  return {
    id: blockId,
    sessionId: session.session_id,
    sessionLabel: session.label,
    windowId: window.window_id,
    name: plain(hasLabel ? window.label : process.name ?? "New conversation"),
    directory: process.cwd.split("/").at(-1) ?? process.cwd,
    model: modelName(model),
    state,
    unseen: status.state === "done",
    headline: question ? plain(question.text) : state === "needs" || state === "running" ? plain(status.msg || headline) : headline || "Waiting for your first prompt",
    summary,
    lastMessage: plain(message).trim(),
    lastPrompt: plain(prompt).trim(),
    since,
    subagents: path ? await subagentsOf(path) : [],
    question,
  };
}

export async function snapshot(): Promise<Agent[]> {
  const { sessions } = await api("session.list");
  const agents = await Promise.all((sessions ?? []).map(async (session: { session_id: string; label: string }) => {
    const view: { windows: Window[] | null } = await api("session.view", { session_id: session.session_id });
    return Promise.all((view.windows ?? []).flatMap((window) =>
      window.layers.flatMap((layer) => layer.blocks ?? [])
        .filter((block) => block.creator_name === TERMINAL)
        .map((block) => agentIn(session, window, block.block_id).catch(() => undefined))));
  }));
  return agents.flat().filter((agent) => agent !== undefined);
}

export async function reply(agent: Agent, text: string) {
  const status = await claudeStatus(agent.id);
  if (status?.state !== "done" && status?.state !== "idle") {
    throw new Error(`${agent.name} is not waiting for a message. Press enter to open it`);
  }
  await sendText(agent.id, text);
}

async function sendText(blockId: string, text: string) {
  await blockCall(blockId, "write", { data: `\x1b[200~${text}\x1b[201~` });
  await Bun.sleep(150);
  await blockCall(blockId, "write", { data: "\r" });
}

export async function answer(agent: Agent, key: string, custom?: string) {
  if (!sameQuestion(await questionIn(agent.id), agent.question)) throw new Error("The question changed, so nothing was sent");
  await blockCall(agent.id, "write", { data: key });
  await Bun.sleep(400);
  if (custom === undefined) return;
  await sendText(agent.id, custom);
  await Bun.sleep(400);
}

export const rename = (agent: Agent, label: string) =>
  api("session.set_window_label", { session_id: agent.sessionId, window_id: agent.windowId, label });

export async function open(agent: Agent) {
  const client = process.env.AGENTS_CLIENT;
  await api("session.focus_block", { session_id: agent.sessionId, block_id: agent.id });
  await run(["rex", ...(client ? ["-C", client] : []), "do", "session.select", `session_id=${agent.sessionId}`, `window_id=${agent.windowId}`]);
}

if (import.meta.main) console.log(JSON.stringify(await snapshot(), null, 2));
