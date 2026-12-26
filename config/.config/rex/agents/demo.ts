import type { Question } from "./question";
import type { Agent, State, Subagent } from "./snapshot";

type Phase = { at: number; state: State; headline: string; summary?: string; message?: string; name?: string; unseen?: boolean; question?: Question };
type Script = {
  id: string;
  name: string;
  session: string;
  directory: string;
  prompt: string;
  phases: Phase[];
  subagents?: { type: string; description: string; from: number; to: number }[];
};

export const LOOP_SECONDS = 60;
const DAY = 24 * 60 * 60;
const started = Date.now();
const names = new Map<string, string>();
const replies = new Map<string, { text: string; at: number }>();

const SCRIPTS: Script[] = [
  {
    id: "crash", name: "window-resize-crash", session: "window-resize-crash", directory: "resize-crash",
    prompt: "Find out why resizing a window crashes, then fix it",
    phases: [
      { at: 0, state: "running", headline: "Splitting the investigation across subagents" },
      { at: 14, state: "running", headline: "Writing the fix while reviewers start", summary: "Crash comes from resizing a window while it is closing." },
      { at: 34, state: "running", headline: "Applying review findings", summary: "Crash comes from resizing a window while it is closing." },
      { at: 44, state: "turn", unseen: true, headline: "Shall I open a draft PR?", summary: "Fixed. The reproduction no longer crashes in 200 runs.", message: "Fixed. The reproduction no longer crashes in 200 runs.\nBoth reviewers came back clean.\nShall I open a draft PR?" },
    ],
    subagents: [
      { type: "Explore", description: "Find every close path", from: 2, to: 11 },
      { type: "Explore", description: "Trace resize callbacks", from: 3, to: 16 },
      { type: "general-purpose", description: "Reproduce the crash", from: 5, to: 24 },
      { type: "code-reviewer", description: "Review the fix", from: 20, to: 33 },
      { type: "concurrency-reviewer", description: "Check for data races", from: 21, to: 40 },
    ],
  },
  {
    id: "retry", name: "upload-retries", session: "upload-retries", directory: "upload-retries",
    prompt: "Retry failed uploads up to three times",
    phases: [
      { at: 0, state: "running", headline: "Writing tests for the retry schedule", summary: "Retry logic is in place." },
      { at: 9, state: "needs", headline: "Wants to run: npm run migrate -- --env test", summary: "Code and tests are ready." },
      { at: 27, state: "running", headline: "Running the migration", summary: "Code and tests are ready." },
      { at: 38, state: "turn", unseen: true, headline: "Migration finished. Want me to clean up the old column?", summary: "Uploads now retry three times." },
    ],
  },
  {
    id: "margins", name: "New conversation", session: "scratch", directory: "example-app",
    prompt: "PDF export cuts off the right margin",
    phases: [
      { at: 0, state: "turn", headline: "Waiting for your first prompt" },
      { at: 7, state: "running", name: "pdf-export-margins", headline: "Checking every paper size at once" },
      { at: 48, state: "turn", name: "pdf-export-margins", unseen: true, headline: "Should A4 become the default outside the US?", summary: "Letter width was used for every page size." },
    ],
    subagents: ["A3", "A4", "A5", "B5", "Letter", "Legal", "Tabloid", "Square", "Slides", "Custom"].map((paper, index) => ({
      type: "general-purpose", description: `Export and measure ${paper}`, from: 10 + index * 1.5, to: 20 + index * 2.7,
    })),
  },
  {
    id: "latency", name: "slow-search-query", session: "scratch", directory: "example-app",
    prompt: "Why is this example query slow?",
    phases: [
      { at: 0, state: "running", headline: "Comparing two query plans" },
      { at: 30, state: "needs", headline: "API error: overloaded. Try again?", summary: "The query scans the whole table." },
      { at: 52, state: "running", headline: "Trying the query again", summary: "The query scans the whole table." },
    ],
  },
  {
    id: "labels", name: "toolbar-copy", session: "scratch", directory: "example-app",
    prompt: "Shorten the tooltip labels",
    phases: [{
      at: -1260, state: "needs", headline: "How short should the labels be?", summary: "Eight labels are too long for one line.",
      question: {
        text: "How short should the labels be?",
        options: [
          { key: "1", label: "One line (Recommended)", description: "Fits every language we ship" },
          { key: "2", label: "Two words", description: "Shortest, but less clear" },
          { key: "3", label: "Leave them", description: "Allow wrapping instead" },
        ],
        customKey: "4", multiSelect: false,
      },
    }],
  },
  {
    id: "shell", name: "shell-startup", session: "scratch", directory: "dotfiles",
    prompt: "Why is my shell slow to start?",
    phases: [{ at: -4 * DAY, state: "stale", headline: "Which plugins should I drop?", summary: "Three plugins cause most of the 900 ms startup." }],
  },
];

export function agentsAt(elapsed: number): Agent[] {
  const second = elapsed % LOOP_SECONDS;
  const origin = started + (elapsed - second) * 1000;
  return SCRIPTS.map((script) => {
    const phase = script.phases.findLast((each) => each.at <= second)!;
    const subagents: Subagent[] = (script.subagents ?? [])
      .filter((subagent) => subagent.from <= second)
      .map(({ type, description, from, to }) => ({ type, description, running: second < to, updatedAt: origin + Math.min(second, to) * 1000 - from }))
      .sort((a, b) => Number(b.running) - Number(a.running) || b.updatedAt - a.updatedAt);
    const agent: Agent = {
      id: script.id, sessionId: script.session, sessionLabel: script.session, windowId: script.id,
      name: names.get(script.id) ?? phase.name ?? script.name,
      directory: script.directory, model: "Opus 5.6",
      state: phase.state, unseen: phase.unseen ?? false,
      headline: phase.headline, summary: phase.summary ?? "",
      lastMessage: phase.message ?? [phase.summary, phase.headline].filter(Boolean).join("\n"),
      lastPrompt: phase.headline === "Waiting for your first prompt" ? "" : script.prompt,
      since: origin + phase.at * 1000,
      subagents,
      question: phase.question,
    };
    const sent = replies.get(script.id);
    if (!sent) return agent;
    const working = elapsed - sent.at < 8;
    return {
      ...agent,
      question: undefined,
      state: working ? "running" : "turn",
      unseen: !working,
      headline: working ? "Working on your reply" : "Done. Anything else?",
      lastMessage: working ? "Working on your reply" : "Done. Anything else?",
      lastPrompt: sent.text,
      since: started + (working ? sent.at : sent.at + 8) * 1000,
    };
  });
}

const elapsed = () => (Date.now() - started) / 1000;

export async function snapshot(): Promise<Agent[]> {
  return agentsAt(elapsed());
}

export async function reply(agent: Agent, text: string) {
  replies.set(agent.id, { text, at: elapsed() });
}

export async function answer(agent: Agent, key: string, custom?: string) {
  await reply(agent, custom ?? agent.question?.options.find((option) => option.key === key)?.label ?? key);
}

export async function rename(agent: Agent, label: string) {
  names.set(agent.id, label);
}

export async function open(agent: Agent) {
  throw new Error(`Demo: enter would open ${agent.name}`);
}
