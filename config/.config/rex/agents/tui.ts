import { existsSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { homedir } from "node:os";
import { sameQuestion, type Question } from "./question";
import type { Agent, State } from "./snapshot";

const demo = process.argv.includes("--demo");
const { answer, open, rename, reply, snapshot } = demo ? await import("./demo") : await import("./snapshot");

type Mode = "browse" | "answer" | "reply" | "rename" | "find";
type Item = { agent: Agent; lines: string[] };

const ORDER: State[] = ["needs", "turn", "running", "stale"];
const LABEL: Record<State, string> = { needs: "needs you", turn: "your turn", running: "running", stale: "stale" };
const COLOR: Record<State, number> = { needs: 31, turn: 33, running: 36, stale: 90 };
const FILTERS = ["all", ...ORDER] as const;
const SPINNER = "⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏";
const CARD_WIDTH = 34;
const REFRESH_MS = 1500;
const CACHE = `${homedir()}/.cache/rex-agents`;
const LAYOUT_FILE = `${CACHE}/layout`;

let agents: Agent[] = [];
let selected = "";
let filter: (typeof FILTERS)[number] = "all";
let query = "";
let board = existsSync(LAYOUT_FILE) && readFileSync(LAYOUT_FILE, "utf8") === "board";
let mode: Mode = "browse";
let input = "";
let choice = 0;
let writing = false;
let notice = "";
let noticeUntil = 0;
let scroll = 0;
let frame = 0;
let loaded = false;
const unfolded = new Set<string>();

const paint = (code: number | string, text: string) => `\x1b[${code}m${text}\x1b[0m`;
const dim = (text: string) => paint(90, text);
const bold = (text: string) => paint(1, text);
const width = Bun.stringWidth;
const plural = (count: number, noun: string) => `${count} ${noun}${count === 1 ? "" : "s"}`;

function fit(text: string, size: number): string {
  if (width(text) <= size) return text + " ".repeat(size - width(text));
  let cut = "";
  for (const { segment } of new Intl.Segmenter().segment(text)) {
    if (width(cut + segment) >= size) break;
    cut += segment;
  }
  return `${cut}…${" ".repeat(Math.max(0, size - width(cut) - 1))}`;
}

function wrap(text: string, size: number, limit: number): string[] {
  const lines: string[] = [];
  let line = "";
  for (const word of text.split(/\s+/).filter(Boolean)) {
    if (line && width(`${line} ${word}`) > size) { lines.push(line); line = word; }
    else line = line ? `${line} ${word}` : word;
  }
  if (line) lines.push(line);
  if (lines.length > limit) return [...lines.slice(0, limit - 1), `${lines[limit - 1]} …`].map((each) => fit(each, size));
  return lines.map((each) => fit(each, size));
}

function age(since: number): string {
  const seconds = Math.max(0, (Date.now() - since) / 1000);
  if (seconds < 60) return `${Math.floor(seconds)}s`;
  if (seconds < 3600) return `${Math.floor(seconds / 60)}m`;
  if (seconds < 86400) return `${Math.floor(seconds / 3600)}h`;
  return `${Math.floor(seconds / 86400)}d`;
}

function glyph(agent: Agent): string {
  if (agent.state === "running") return SPINNER[frame % SPINNER.length];
  if (agent.state === "turn") return agent.unseen ? "●" : "○";
  return agent.state === "needs" ? "!" : "◌";
}

function visible(): Agent[] {
  const needle = query.toLowerCase();
  return agents
    .filter((agent) => filter === "all" || agent.state === filter)
    .filter((agent) => [agent.name, agent.sessionLabel, agent.directory, agent.headline, agent.summary].join(" ").toLowerCase().includes(needle))
    .sort((a, b) => ORDER.indexOf(a.state) - ORDER.indexOf(b.state) || Number(b.unseen) - Number(a.unseen) || b.since - a.since);
}

const current = () => visible().find((agent) => agent.id === selected);

function details(agent: Agent, size: number): string[] {
  const inner = size - 2;
  const section = (title: string, body: string[]) => body.length ? [bold(fit(title, inner)), ...body] : [];
  const subagents = agent.subagents.slice(0, 8).map((subagent) => {
    const text = fit(`${subagent.running ? SPINNER[frame % SPINNER.length] : "✓"} ${subagent.type}: ${subagent.description}`, inner);
    return paint(subagent.running ? 36 : 32, text);
  });
  const hidden = agent.subagents.length - subagents.length;
  return [
    ...section("You asked", wrap(agent.lastPrompt, inner, 3)),
    ...section("Latest message", agent.lastMessage.split("\n").filter((line) => line.trim()).slice(-8).flatMap((line) => wrap(line, inner, 3))),
    ...section("Subagents", hidden > 0 ? [...subagents, dim(fit(`${hidden} more finished`, inner))] : subagents),
    dim(fit(`${agent.model} in ${agent.directory}, session ${agent.sessionLabel}`, inner)),
  ].map((line) => `${dim("│")} ${line}`);
}

function subagentNote(agent: Agent): string {
  const running = agent.subagents.filter((subagent) => subagent.running).length;
  return running ? `${plural(running, "subagent")} running` : "";
}

function rowsOf(question?: Question) {
  if (!question) return [];
  if (!question.customKey) return question.options;
  return [...question.options, { key: question.customKey, label: "Type your own answer", description: "" }];
}

function choices(agent: Agent, size: number): string[] {
  const answering = mode === "answer" && target?.id === agent.id;
  const highlighted = writing ? agent.question?.options.length : choice;
  return rowsOf(agent.question).flatMap((option, index) => {
    const active = answering && index === highlighted;
    const text = option.description ? `${option.label}: ${option.description}` : option.label;
    return wrap(text, size - 4, 3).map((line, row) => {
      const shown = `${active && !row ? "❯" : " "} ${row ? " " : option.key} ${line}`;
      return active ? paint(7, shown) : paint(31, shown);
    });
  });
}

function row(agent: Agent, size: number): string[] {
  const nameWidth = Math.min(30, Math.floor(size * 0.3));
  const textWidth = size - nameWidth - 12;
  const isSelected = agent.id === selected;
  const marker = isSelected ? "❯" : " ";
  const headline = wrap(agent.headline, textWidth, 2);
  const first = `${marker} ${glyph(agent)} ${fit(agent.name, nameWidth)}  ${headline[0] ?? fit("", textWidth)} ${age(agent.since).padStart(4)} `;
  const indent = " ".repeat(nameWidth + 6);
  const note = subagentNote(agent);
  const lines = [
    isSelected ? paint(7, fit(first, size)) : paint(COLOR[agent.state], first.slice(0, 4)) + paint(`1;${COLOR[agent.state]}`, first.slice(4, 4 + fit(agent.name, nameWidth).length)) + first.slice(4 + fit(agent.name, nameWidth).length),
    ...headline.slice(1).map((line) => indent + line),
    ...choices(agent, textWidth).map((line) => indent + line),
    ...(agent.summary && agent.summary !== agent.headline ? wrap(agent.summary, textWidth, 2).map((line) => indent + dim(line)) : []),
    ...(note ? [indent + paint(36, note)] : []),
    ...(unfolded.has(agent.id) ? details(agent, size - 6).map((line) => `    ${line}`) : []),
  ];
  return [...lines, ""];
}

function card(agent: Agent, size: number): string[] {
  const inner = size - 4;
  const edge = (text: string) => agent.id === selected ? bold(text) : dim(text);
  const time = age(agent.since);
  const note = subagentNote(agent);
  const content = [
    paint(`1;${COLOR[agent.state]}`, `${glyph(agent)} ${fit(agent.name, inner - time.length - 3)}`) + ` ${dim(time)}`,
    ...wrap(agent.headline, inner, 3),
    ...choices(agent, inner),
    ...(agent.summary && agent.summary !== agent.headline ? wrap(agent.summary, inner, 2).map(dim) : []),
    ...(note ? [paint(36, fit(note, inner))] : []),
    ...(unfolded.has(agent.id) ? details(agent, inner) : []),
  ];
  const [tl, tr, bl, br, h, v] = agent.id === selected ? "┏┓┗┛━┃" : "┌┐└┘─│";
  return [edge(tl + h.repeat(size - 2) + tr), ...content.map((line) => `${edge(v)} ${line} ${edge(v)}`), edge(bl + h.repeat(size - 2) + br)];
}

function columns(size: number): { groups: Agent[][]; width: number } {
  const list = visible();
  const count = filter === "all"
    ? ORDER.filter((state) => list.some((agent) => agent.state === state)).length
    : Math.min(list.length, Math.max(1, Math.floor(size / CARD_WIDTH)));
  const groups = filter === "all"
    ? ORDER.map((state) => list.filter((agent) => agent.state === state)).filter((group) => group.length)
    : Array.from({ length: count }, (_, column) => list.filter((_, index) => index % count === column));
  return { groups, width: Math.floor((size - Math.max(0, count - 1)) / Math.max(1, count)) };
}

const usesColumns = (size: number) => board && columns(size).width >= 24;

function body(size: number): { lines: string[]; top: number; bottom: number } {
  let top = 0, bottom = 0;
  const stack = (items: Item[], offset: number) => items.flatMap(({ agent, lines }, index) => {
    if (agent.id === selected) {
      top = offset + items.slice(0, index).reduce((sum, item) => sum + item.lines.length, 0);
      bottom = top + lines.length;
    }
    return lines;
  });
  if (!usesColumns(size)) {
    const lines = stack(visible().map((agent) => ({ agent, lines: board ? card(agent, size) : row(agent, size) })), 0);
    return { lines, top, bottom };
  }
  const layout = columns(size);
  const stacks = layout.groups.map((group) => {
    const heading = filter === "all" ? [paint(`1;${COLOR[group[0].state]}`, fit(`${LABEL[group[0].state]} ${group.length}`, layout.width))] : [];
    return [...heading, ...stack(group.map((agent) => ({ agent, lines: card(agent, layout.width) })), heading.length)];
  });
  const height = Math.max(0, ...stacks.map((lines) => lines.length));
  const lines = Array.from({ length: height }, (_, index) => stacks.map((each) => each[index] ?? " ".repeat(layout.width)).join(" "));
  return { lines, top, bottom };
}

function footer(size: number): string {
  if (mode === "answer" && !writing) {
    const typing = choice === target?.question?.options.length;
    const custom = target?.question?.customKey ? "type to answer differently · " : "";
    return bold(fit(typing ? "enter or just type to write your answer · j/k change · esc back" : `enter confirm · j/k change · ${custom}esc back`, size));
  }
  if (mode !== "browse") {
    const title = mode === "find" ? " Find " : ` ${{ answer: "Answer", reply: "Reply to", rename: "Rename" }[mode]} ${current()?.name ?? ""} `;
    const label = fit(title, Math.min(width(title), Math.floor(size / 2)));
    const room = size - width(label) - 3;
    let shown = input;
    while (width(shown) > room) shown = shown.slice(1);
    return `${paint(7, label)} ${shown}${paint(7, " ")}`;
  }
  if (Date.now() < noticeUntil) return paint(32, fit(notice, size));
  const keys = [...(current()?.question?.multiSelect === false ? [["enter", "answer"], ["o", "open"]] : [["enter", "open"]]), ["space", "details"], ["r", "reply"], ["e", "rename"], ["n", "next"], ["/", "find"], ["tab", "filter"], ["v", "layout"], ["q", "close"]];
  let used = 0;
  return keys.filter(([key, action]) => (used += key.length + action.length + 3) <= size)
    .map(([key, action]) => `${bold(key)} ${dim(action)}`).join("  ");
}

function draw() {
  const size = Math.max(40, (process.stdout.columns ?? 100) - 2);
  const rows = process.stdout.rows ?? 30;
  const list = visible();
  if (!list.some((agent) => agent.id === selected)) selected = list[0]?.id ?? "";

  const running = agents.reduce((sum, agent) => sum + agent.subagents.filter((subagent) => subagent.running).length, 0);
  const chips = FILTERS.map((name) => {
    const count = name === "all" ? agents.length : agents.filter((agent) => agent.state === name).length;
    const text = ` ${name === "all" ? "All" : LABEL[name]} ${count} `;
    return filter === name ? paint(7, text) : name === "all" ? text : paint(COLOR[name], text);
  }).join("");
  const header = [`${bold(demo ? "Agents (demo)" : "Agents")}  ${dim(plural(running, "subagent") + " running")}${query ? `  ${dim(`find: ${query}`)}` : ""}`, chips, ""];

  const room = rows - header.length - 2;
  const { lines, top, bottom } = body(size);
  if (bottom > scroll + room) scroll = bottom - room;
  if (top < scroll) scroll = top;
  scroll = Math.max(0, Math.min(scroll, lines.length - room));
  if (top <= 1 && bottom <= room) scroll = 0;
  const empty = !loaded ? "Loading" : agents.length ? "Nothing matches. Press esc to clear." : "No Claude agents are open in Rex.";
  const shown = lines.length ? lines.slice(scroll, scroll + room) : [dim(empty)];
  const screen = [...header, ...shown, ...Array(Math.max(0, room - shown.length)).fill(""), dim("─".repeat(size)), footer(size)];
  process.stdout.write(`\x1b[?2026h\x1b[H${screen.map((line) => ` ${line}\x1b[K`).join("\r\n")}\x1b[J\x1b[?2026l`);
}

function say(text: string) {
  notice = text;
  noticeUntil = Date.now() + 4000;
}

function move(dx: number, dy: number) {
  const size = Math.max(40, (process.stdout.columns ?? 100) - 2);
  const list = visible();
  if (!usesColumns(size)) {
    const index = list.findIndex((agent) => agent.id === selected);
    if (dy) selected = list[Math.max(0, Math.min(list.length - 1, index + dy))]?.id ?? "";
    if (dx > 0 && selected) unfolded.add(selected);
    if (dx < 0) unfolded.delete(selected);
    return;
  }
  const { groups } = columns(size);
  const column = groups.findIndex((group) => group.some((agent) => agent.id === selected));
  if (column < 0) return;
  const target = groups[Math.max(0, Math.min(groups.length - 1, column + dx))];
  const index = groups[column].findIndex((agent) => agent.id === selected);
  selected = target[Math.max(0, Math.min(target.length - 1, index + dy))].id;
}

function toggleLayout() {
  board = !board;
  mkdirSync(CACHE, { recursive: true });
  writeFileSync(LAYOUT_FILE, board ? "board" : "list");
}

function quit(): never {
  process.stdout.write("\x1b[?2004l\x1b[?25h\x1b[?1049l");
  process.exit(0);
}

let target: Agent | undefined;

async function submit() {
  const agent = target;
  const text = input.trim();
  if (mode === "answer" && !text && (writing || choice === agent?.question?.options.length)) {
    writing = true;
    return;
  }
  const action = mode;
  mode = "browse";
  input = "";
  if (action === "answer" && agent?.question) {
    const option = agent.question.options[choice];
    await answer(agent, text ? agent.question.customKey! : option.key, text || undefined);
    say(`Answered ${agent.name}: ${text || option.label}`);
    return refresh();
  }
  if (action === "find" || !agent || !text) return;
  if (action === "reply") {
    await reply(agent, text);
    say(`Sent to ${agent.name}`);
  } else {
    await rename(agent, text);
    say(`Renamed to ${text}`);
  }
  await refresh();
}

function edit(key: string) {
  if (key === "\x1b") { if (mode === "find") query = ""; mode = "browse"; input = ""; return; }
  if (key === "\x7f") input = Array.from(input).slice(0, -1).join("");
  else if (key === "\x15") input = "";
  else input += key.replace(/\x1b\[20[01]~/g, "").replace(/[\r\n\t]+/g, " ").replace(/\x1b\[[0-9;]*[A-Za-z]/g, "").replace(/[\x00-\x1f\x7f]/g, "");
  if (mode === "find") query = input;
}

function chooseOrType(key: string) {
  const { options, customKey } = target!.question!;
  if (!writing) {
    const rows = rowsOf(target!.question);
    if (key === "\x1b[A" || key === "\x1bOA" || key === "k") { choice = Math.max(0, choice - 1); return; }
    if (key === "\x1b[B" || key === "\x1bOB" || key === "j") { choice = Math.min(rows.length - 1, choice + 1); return; }
    if (key === " ") { unfolded.delete(target!.id); mode = "browse"; return; }
    const picked = rows.findIndex((option) => option.key === key);
    if (picked >= 0) { choice = picked; return; }
    if (key !== "\x1b") {
      if (!customKey) return;
      writing = true;
    }
  }
  edit(key);
}

function begin(next: Mode) {
  target = current();
  if (next === "reply" && target?.question?.multiSelect === false) next = "answer";
  choice = 0;
  writing = false;
  if (next !== "find" && !target) return;
  if (next === "reply" && target?.state !== "turn" && target?.state !== "stale") {
    say(target?.state === "needs" ? "This one needs an answer in its own tab. Press enter to open it" : "Still working. Press enter to open it");
    return;
  }
  mode = next;
  input = next === "rename" ? target?.name ?? "" : next === "find" ? query : "";
}

async function press(key: string) {
  if (key === "\x03") quit();
  if (mode !== "browse") return key === "\r" ? submit() : mode === "answer" ? chooseOrType(key) : edit(key);
  const agent = current();
  switch (key) {
    case "\x1b[A": case "\x1bOA": case "k": return move(0, -1);
    case "\x1b[B": case "\x1bOB": case "j": return move(0, 1);
    case "\x1b[C": case "\x1bOC": case "l": return move(1, 0);
    case "\x1b[D": case "\x1bOD": case "h": return move(-1, 0);
    case " ":
      if (agent?.question?.multiSelect === false) { unfolded.add(agent.id); return begin("answer"); }
      if (agent && !unfolded.delete(agent.id)) unfolded.add(agent.id); return;
    case "\r": if (agent?.question?.multiSelect === false) return begin("answer");
    case "o": if (agent) { await open(agent); quit(); } return;
    case "r": return begin("reply");
    case "e": return begin("rename");
    case "/": return begin("find");
    case "n": {
      const waiting = visible().filter((each) => each.state === "needs" || each.state === "turn");
      if (waiting.length) selected = waiting[(waiting.findIndex((each) => each.id === selected) + 1) % waiting.length].id;
      return;
    }
    case "\t": filter = FILTERS[(FILTERS.indexOf(filter) + 1) % FILTERS.length]; return;
    case "\x1b[Z": filter = FILTERS[(FILTERS.indexOf(filter) + FILTERS.length - 1) % FILTERS.length]; return;
    case "v": return toggleLayout();
    case "\x1b": if (query || filter !== "all") { query = ""; filter = "all"; return; } return quit();
    case "q": return quit();
  }
}

let refreshing = false;
async function refresh() {
  if (refreshing) return;
  refreshing = true;
  try {
    agents = await snapshot();
    loaded = true;
    if (mode === "answer" && !sameQuestion(agents.find((agent) => agent.id === target?.id)?.question, target?.question)) {
      mode = "browse";
      input = "";
      say("That question changed or was already answered");
    }
  }
  catch (error) { say(`Could not read Rex: ${(error as Error).message}`); }
  finally { refreshing = false; }
}

if (!process.stdin.isTTY) throw new Error("rex-agents needs a terminal");
process.stdin.setRawMode(true);
process.stdin.setEncoding("utf8");
process.stdout.write("\x1b[?1049h\x1b[?25l\x1b[?2004h");
process.on("SIGTERM", quit);
process.on("SIGHUP", quit);
process.stdout.on("resize", draw);

let pending = Promise.resolve();
process.stdin.on("data", (data: string) => {
  const keys = mode !== "browse" && data.length > 1 && !data.endsWith("\r") ? [data] : data.match(/\x1b\[[0-9;]*[A-Za-z~]|\x1bO[A-Z]|[\s\S]/gu) ?? [];
  for (const key of keys) {
    pending = pending.then(() => press(key)).catch((error) => say(error.message)).then(draw);
  }
});

draw();
await refresh();
draw();
setInterval(() => refresh().then(draw), REFRESH_MS);
setInterval(() => { frame += 1; if (agents.some((agent) => agent.state === "running")) draw(); }, 120);
