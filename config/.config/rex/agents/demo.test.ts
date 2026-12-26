import { expect, test } from "bun:test";
import { agentsAt, LOOP_SECONDS } from "./demo";

test("one loop shows every state, with subagents running and finished together", () => {
  const moments = Array.from({ length: LOOP_SECONDS }, (_, second) => agentsAt(second));
  expect(new Set(moments.flat().map((agent) => agent.state))).toEqual(new Set(["needs", "turn", "running", "stale"]));
  expect(moments.flat().some((agent) => agent.subagents.some((each) => each.running) && agent.subagents.some((each) => !each.running))).toBe(true);
  expect(agentsAt(LOOP_SECONDS - 1).flatMap((agent) => agent.subagents).every((each) => !each.running)).toBe(true);
});
