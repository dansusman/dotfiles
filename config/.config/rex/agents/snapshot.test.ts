import { expect, test } from "bun:test";
import { agentState, digest, parseTranscript } from "./snapshot";

const DAY = 24 * 60 * 60 * 1000;

test("status and idle time decide the state", () => {
  expect(agentState("blocked", 2 * DAY)).toBe("needs");
  expect(agentState("working", 2 * DAY)).toBe("running");
  expect(agentState("done", 0)).toBe("turn");
  expect(agentState("idle", 2 * DAY)).toBe("stale");
});

test("the last question becomes the headline", () => {
  expect(digest("**Fixed** the race.\n\nTests pass. Shall I open a PR?\n\nBranch is local."))
    .toEqual({ headline: "Shall I open a PR?", summary: "Fixed the race." });
});

test("a transcript cut mid-line still yields the latest message", () => {
  const line = (text: string) => JSON.stringify({ type: "assistant", message: { model: "claude-opus-5-6", content: [{ type: "text", text }] } });
  const prompt = JSON.stringify({ type: "last-prompt", lastPrompt: "fix it" });
  expect(parseTranscript(`tail":1}\n${line("old")}\n${prompt}\n${line("new")}`))
    .toEqual({ message: "new", prompt: "fix it", model: "claude-opus-5-6" });
});
